-- PPL Season 2 feature upgrade
-- Apply ONCE in Supabase SQL Editor after the existing schema has been installed.
-- This is an incremental migration; do NOT rerun supabase/schema.sql.

begin;

-- A single host profile is permitted. Public signup remains captain-only through
-- the existing handle_new_user() trigger.
create unique index if not exists profiles_single_host_only
  on public.profiles ((role)) where role = 'host';

-- Do not let browser clients edit profile roles or team assignments.
revoke update on public.profiles from authenticated;

-- Preserve complete prior auction state when the host restarts.
create table if not exists public.auction_archives (
  id uuid primary key default gen_random_uuid(),
  archived_at timestamptz not null default now(),
  archived_by uuid references auth.users(id),
  snapshot jsonb not null
);
alter table public.auction_archives enable row level security;
drop policy if exists "host reads auction archives" on public.auction_archives;
create policy "host reads auction archives" on public.auction_archives
  for select to authenticated using (public.is_host());

-- Bidding: only the three allowed increments, and a team cannot bid twice
-- consecutively. Another team must bid in between.
create or replace function public.place_bid(p_team_id uuid,p_amount bigint)
returns void language plpgsql security definer set search_path=public as $$
declare
  a public.auction_state%rowtype;
  t public.teams%rowtype;
  v_count int;
  v_increment bigint;
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  if not exists(select 1 from public.profiles
                where id=auth.uid() and role='captain' and team_id=p_team_id) then
    raise exception 'You can only bid for your own team';
  end if;

  select * into a from public.auction_state where id=1 for update;
  if a.status <> 'live' or a.current_player_id is null then
    raise exception 'Bidding is not open';
  end if;

  if a.highest_bidder_team_id = p_team_id then
    raise exception 'Wait until another team places a bid before bidding again';
  end if;

  v_increment := p_amount - a.current_bid;
  if v_increment not in (1000,2000,5000) then
    raise exception 'Choose an allowed increase: ₹1,000, ₹2,000 or ₹5,000';
  end if;

  select * into t from public.teams where id=p_team_id for update;
  select count(*) into v_count from public.players where sold_to_team_id=p_team_id;
  if v_count >= 9 then raise exception 'Your squad already has 9 players'; end if;
  if p_amount > t.purse then raise exception 'Bid exceeds your remaining purse'; end if;

  insert into public.bids(player_id,team_id,amount,bidder_id)
  values(a.current_player_id,p_team_id,p_amount,auth.uid());

  update public.auction_state
  set current_bid=p_amount,highest_bidder_team_id=p_team_id,updated_at=now()
  where id=1;
end;
$$;

-- Host starts/resumes. A random player is drawn server-side; the host cannot pick.
create or replace function public.start_auction()
returns void language plpgsql security definer set search_path=public as $$
declare
  a public.auction_state%rowtype;
  v_teams int;
  v_players int;
  v_sold int;
  v_next public.players%rowtype;
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  select * into a from public.auction_state where id=1 for update;
  select count(*) into v_teams from public.teams;
  select count(*) into v_players from public.players;
  select count(*) into v_sold from public.players where status='sold';

  if v_teams <> 5 then raise exception 'Create exactly 5 teams before starting'; end if;
  if v_players <> 45 then raise exception 'Register exactly 45 players before starting'; end if;
  if v_sold = 45 then
    update public.auction_state set status='completed',current_player_id=null,
      current_bid=0,highest_bidder_team_id=null,updated_at=now() where id=1;
    return;
  end if;

  if a.current_player_id is not null then
    update public.auction_state set status='live',updated_at=now() where id=1;
    return;
  end if;

  -- If the first pass is exhausted, recycle all unsold players.
  if not exists(select 1 from public.players where status='available') then
    update public.players set status='available'
      where status='unsold' and sold_to_team_id is null;
  end if;

  select * into v_next from public.players
    where status='available' order by random() limit 1;
  if not found then
    update public.auction_state set status='completed',updated_at=now() where id=1;
    return;
  end if;

  update public.players set status='live' where id=v_next.id;
  update public.auction_state set status='live',current_player_id=v_next.id,
    current_bid=v_next.base_price,highest_bidder_team_id=null,updated_at=now()
    where id=1;
end;
$$;

-- Close current lot, record the result, and automatically draw the next player.
-- Unsold players are recycled after the other available players have been offered.
create or replace function public.close_lot(p_sold boolean default true)
returns void language plpgsql security definer set search_path=public as $$
declare
  a public.auction_state%rowtype;
  v_count int;
  v_sold int;
  v_next public.players%rowtype;
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  select * into a from public.auction_state where id=1 for update;
  if a.current_player_id is null then raise exception 'No player on the block'; end if;

  if p_sold and a.highest_bidder_team_id is not null then
    select count(*) into v_count from public.players
      where sold_to_team_id=a.highest_bidder_team_id;
    if v_count >= 9 then raise exception 'Winning team already has 9 players'; end if;

    update public.teams set purse=purse-a.current_bid
      where id=a.highest_bidder_team_id and purse>=a.current_bid;
    if not found then raise exception 'Winning team purse is insufficient'; end if;

    update public.players set status='sold',sold_to_team_id=a.highest_bidder_team_id,
      sold_price=a.current_bid where id=a.current_player_id;
    insert into public.auction_sales(player_id,team_id,amount)
      values(a.current_player_id,a.highest_bidder_team_id,a.current_bid);
  else
    update public.players set status='unsold',sold_to_team_id=null,sold_price=null
      where id=a.current_player_id;
  end if;

  select count(*) into v_sold from public.players where status='sold';
  if v_sold >= 45 then
    update public.auction_state set status='completed',current_player_id=null,
      current_bid=0,highest_bidder_team_id=null,updated_at=now() where id=1;
    return;
  end if;

  -- First offer all not-yet-auctioned available players. Only when that pool
  -- is empty do unsold players return for another random pass.
  if not exists(select 1 from public.players where status='available') then
    update public.players set status='available'
      where status='unsold' and sold_to_team_id is null;
  end if;

  select * into v_next from public.players
    where status='available' order by random() limit 1;
  if found then
    update public.players set status='live' where id=v_next.id;
    update public.auction_state set status='live',current_player_id=v_next.id,
      current_bid=v_next.base_price,highest_bidder_team_id=null,updated_at=now()
      where id=1;
  else
    update public.auction_state set status='completed',current_player_id=null,
      current_bid=0,highest_bidder_team_id=null,updated_at=now() where id=1;
  end if;
end;
$$;

-- Delete only an unsold, non-current player with no bid history.
create or replace function public.delete_auction_player(p_player_id uuid)
returns void language plpgsql security definer set search_path=public as $$
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  if exists(select 1 from public.auction_state where id=1 and current_player_id=p_player_id) then
    raise exception 'Cannot delete the player currently on the block';
  end if;
  if exists(select 1 from public.players where id=p_player_id and status='sold') then
    raise exception 'Sold players cannot be deleted';
  end if;
  if exists(select 1 from public.bids where player_id=p_player_id) then
    raise exception 'This player has bid history and cannot be deleted';
  end if;
  if exists(select 1 from public.auction_sales where player_id=p_player_id) then
    raise exception 'This player has sale history and cannot be deleted';
  end if;
  delete from public.players where id=p_player_id and status in ('available','unsold');
  if not found then raise exception 'Player not found or cannot be deleted'; end if;
end;
$$;

-- Restart with an immutable JSON snapshot of the previous run.
create or replace function public.restart_auction()
returns void language plpgsql security definer set search_path=public as $$
declare
  v_snapshot jsonb;
begin
  if not public.is_host() then raise exception 'Host only'; end if;

  select jsonb_build_object(
    'archived_at',now(),
    'teams',(select coalesce(jsonb_agg(to_jsonb(t)),'[]'::jsonb) from public.teams t),
    'players',(select coalesce(jsonb_agg(to_jsonb(p)),'[]'::jsonb) from public.players p),
    'bids',(select coalesce(jsonb_agg(to_jsonb(b)),'[]'::jsonb) from public.bids b),
    'sales',(select coalesce(jsonb_agg(to_jsonb(s)),'[]'::jsonb) from public.auction_sales s),
    'auction_state',(select to_jsonb(a) from public.auction_state a where id=1)
  ) into v_snapshot;

  insert into public.auction_archives(archived_by,snapshot)
    values(auth.uid(),v_snapshot);

  -- Keep old sales rows for audit, but mark them reversed so undo cannot
  -- accidentally reach into a previous auction run.
  update public.auction_sales set reversed_at=coalesce(reversed_at,now())
    where reversed_at is null;
  delete from public.bids;

  update public.players set status='available',sold_to_team_id=null,sold_price=null;
  update public.teams set purse=initial_purse;

  update public.auction_state set status='setup',current_player_id=null,
    current_bid=0,highest_bidder_team_id=null,updated_at=now() where id=1;
end;
$$;

revoke all on function public.place_bid(uuid,bigint) from public, anon;
revoke all on function public.start_auction() from public, anon;
revoke all on function public.close_lot(boolean) from public, anon;
revoke all on function public.delete_auction_player(uuid) from public, anon;
revoke all on function public.restart_auction() from public, anon;
grant execute on function public.place_bid(uuid,bigint) to authenticated;
grant execute on function public.start_auction() to authenticated;
grant execute on function public.close_lot(boolean) to authenticated;
grant execute on function public.delete_auction_player(uuid) to authenticated;
grant execute on function public.restart_auction() to authenticated;

commit;
