-- Society Auction Manager: annual, website-configurable auction upgrade
-- Apply ONCE to the existing Supabase project after the original schema.
-- This replaces the older feature-upgrade and delete/restart fix SQL files.
-- It preserves existing teams, users, players, and team logos.

begin;

-- ---------------------------------------------------------------------------
-- 1. Website-managed settings and auditable archives
-- ---------------------------------------------------------------------------
create table if not exists public.auction_settings (
  id smallint primary key default 1 check (id = 1),
  season_name text not null default 'Society Auction',
  required_team_count integer not null default 5 check (required_team_count between 2 and 30),
  max_players integer not null default 45 check (max_players between 1 and 500),
  squad_size integer not null default 9 check (squad_size between 1 and 100),
  max_reauction_rounds integer not null default 1 check (max_reauction_rounds between 0 and 5),
  default_purse bigint not null default 50000 check (default_purse > 0),
  bid_increments bigint[] not null default array[1000,2000,5000]::bigint[],
  updated_at timestamptz not null default now()
);

alter table public.auction_settings add column if not exists max_reauction_rounds integer not null default 1 check (max_reauction_rounds between 0 and 5);
insert into public.auction_settings(id, season_name, required_team_count, max_players, squad_size, max_reauction_rounds, default_purse)
values (1, 'Society Auction', 5, 45, 9, 1, 50000)
on conflict (id) do nothing;

-- Preserve the old season/run snapshot before a restart or new season.
create table if not exists public.auction_archives (
  id uuid primary key default gen_random_uuid(),
  archived_at timestamptz not null default now(),
  archived_by uuid references auth.users(id),
  snapshot jsonb not null
);

-- Audit destructive host actions so a mistaken deletion can at least be reviewed.
create table if not exists public.auction_admin_audit (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  actor_id uuid references auth.users(id),
  action text not null,
  entity_type text not null,
  entity_id uuid,
  snapshot jsonb not null default '{}'::jsonb
);

alter table public.auction_settings enable row level security;
alter table public.auction_archives enable row level security;
alter table public.auction_admin_audit enable row level security;

drop policy if exists "authenticated read auction settings" on public.auction_settings;
create policy "authenticated read auction settings" on public.auction_settings
  for select to authenticated using (true);

drop policy if exists "host reads auction archives" on public.auction_archives;
create policy "host reads auction archives" on public.auction_archives
  for select to authenticated using (public.is_host());

drop policy if exists "host reads admin audit" on public.auction_admin_audit;
create policy "host reads admin audit" on public.auction_admin_audit
  for select to authenticated using (public.is_host());

grant select on public.auction_settings, public.auction_archives, public.auction_admin_audit to authenticated;
revoke insert, update, delete on public.auction_settings, public.auction_archives, public.auction_admin_audit from anon, authenticated;

-- Anonymous visitors only need team ids/names for the captain registration selector.
create or replace view public.team_registration_list as
select id, name from public.teams;
grant select on public.team_registration_list to anon, authenticated;
revoke select on public.teams from public, anon;
grant select on public.teams to authenticated;
drop policy if exists "public team list for captain registration" on public.teams;

alter table public.teams add column if not exists logo_url text;
alter table public.players add column if not exists reauction_count integer not null default 0;
create index if not exists bids_player_created_idx on public.bids(player_id, created_at desc);
create index if not exists bids_team_created_idx on public.bids(team_id, created_at desc);
create index if not exists sales_active_team_idx on public.auction_sales(team_id) where reversed_at is null;

-- Profile role/team assignment must never be editable by a browser client.
revoke update on public.profiles from anon, authenticated;
-- Captains can read only their own profile; the host can read profiles to assign accounts.
drop policy if exists "read profiles" on public.profiles;
drop policy if exists "users read own profile and host reads profiles" on public.profiles;
create policy "users read own profile and host reads profiles" on public.profiles
  for select to authenticated using (id = auth.uid() or public.is_host());

-- Keep the existing team-logo feature working on both existing and fresh projects.
insert into storage.buckets(id, name, public, file_size_limit, allowed_mime_types)
values ('team-logos', 'team-logos', true, 3145728, array['image/png','image/jpeg','image/webp'])
on conflict (id) do update set public = true, file_size_limit = 3145728,
  allowed_mime_types = array['image/png','image/jpeg','image/webp'];

drop policy if exists "public can view team logos" on storage.objects;
create policy "public can view team logos" on storage.objects
  for select using (bucket_id = 'team-logos');
drop policy if exists "team members can upload their team logo" on storage.objects;
create policy "team members can upload their team logo" on storage.objects
  for insert to authenticated with check (
    bucket_id = 'team-logos' and (
      public.is_host() or (storage.foldername(name))[1] = (
        select team_id::text from public.profiles where id = auth.uid() and role = 'captain'
      )
    )
  );
drop policy if exists "team members can update their team logo" on storage.objects;
create policy "team members can update their team logo" on storage.objects
  for update to authenticated using (
    bucket_id = 'team-logos' and (
      public.is_host() or (storage.foldername(name))[1] = (
        select team_id::text from public.profiles where id = auth.uid() and role = 'captain'
      )
    )
  ) with check (
    bucket_id = 'team-logos' and (
      public.is_host() or (storage.foldername(name))[1] = (
        select team_id::text from public.profiles where id = auth.uid() and role = 'captain'
      )
    )
  );
drop policy if exists "host can delete team logos" on storage.objects;
create policy "host can delete team logos" on storage.objects
  for delete to authenticated using (bucket_id = 'team-logos' and public.is_host());

-- ---------------------------------------------------------------------------
-- 2. Host-only configuration and CRUD functions
-- ---------------------------------------------------------------------------
drop function if exists public.update_auction_settings(text,integer,integer,integer,bigint,bigint[]);
drop function if exists public.update_auction_settings(text,integer,integer,integer,integer,bigint,bigint[]);
create or replace function public.update_auction_settings(
  p_season_name text,
  p_required_team_count integer,
  p_max_players integer,
  p_squad_size integer,
  p_max_reauction_rounds integer,
  p_default_purse bigint,
  p_bid_increments bigint[]
) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_team_count integer;
  v_player_count integer;
  v_max_squad integer;
  v_step bigint;
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  perform 1 from public.auction_state where id = 1 for update;
  if nullif(trim(p_season_name), '') is null then raise exception 'Season name is required'; end if;
  if p_required_team_count not between 2 and 30 then raise exception 'Team count must be between 2 and 30'; end if;
  if p_max_players not between 1 and 500 then raise exception 'Maximum players must be between 1 and 500'; end if;
  if p_squad_size not between 1 and 100 or p_squad_size > p_max_players then raise exception 'Invalid squad size'; end if;
  if p_max_reauction_rounds not between 0 and 5 then raise exception 'Unsold re-auction rounds must be between 0 and 5'; end if;
  if p_default_purse <= 0 then raise exception 'Default purse must be greater than zero'; end if;
  if coalesce(cardinality(p_bid_increments), 0) < 1 or cardinality(p_bid_increments) > 8 then
    raise exception 'Enter between 1 and 8 bid increments';
  end if;
  foreach v_step in array p_bid_increments loop
    if v_step <= 0 then raise exception 'Bid increments must be positive'; end if;
  end loop;
  if (select count(distinct step) from unnest(p_bid_increments) as t(step)) <> cardinality(p_bid_increments) then
    raise exception 'Bid increments must be unique';
  end if;

  select count(*) into v_team_count from public.teams;
  select count(*) into v_player_count from public.players;
  if p_required_team_count < v_team_count then
    raise exception 'Delete extra teams before reducing the required team count';
  end if;
  if p_max_players < v_player_count then
    raise exception 'Delete extra players before reducing the maximum player count';
  end if;
  select coalesce(max(c), 0) into v_max_squad
  from (select count(*) as c from public.players where status = 'sold' group by sold_to_team_id) s;
  if p_squad_size < v_max_squad then
    raise exception 'Squad size cannot be lower than a team squad already purchased';
  end if;
  if exists (select 1 from public.auction_state where id = 1 and current_player_id is not null) then
    raise exception 'Close or clear the current player before changing auction settings';
  end if;

  update public.auction_settings
  set season_name = trim(p_season_name),
      required_team_count = p_required_team_count,
      max_players = p_max_players,
      squad_size = p_squad_size,
      max_reauction_rounds = p_max_reauction_rounds,
      default_purse = p_default_purse,
      bid_increments = p_bid_increments,
      updated_at = now()
  where id = 1;
end;
$$;

create or replace function public.add_auction_team(
  p_name text, p_captain_name text, p_initial_purse bigint default null
) returns uuid
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_settings public.auction_settings%rowtype;
  v_id uuid;
  v_count integer;
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  perform 1 from public.auction_state where id = 1 for update;
  select * into v_settings from public.auction_settings where id = 1;
  if exists (select 1 from public.auction_state where id = 1 and current_player_id is not null) then
    raise exception 'Close the current lot before adding teams';
  end if;
  select count(*) into v_count from public.teams;
  if v_count >= v_settings.required_team_count then raise exception 'Configured team limit reached'; end if;
  if nullif(trim(p_name), '') is null or nullif(trim(p_captain_name), '') is null then
    raise exception 'Team and captain names are required';
  end if;
  if coalesce(p_initial_purse, v_settings.default_purse) <= 0 then raise exception 'Purse must be greater than zero'; end if;
  insert into public.teams(name, captain_name, purse, initial_purse)
  values(trim(p_name), trim(p_captain_name), coalesce(p_initial_purse, v_settings.default_purse),
         coalesce(p_initial_purse, v_settings.default_purse))
  returning id into v_id;
  return v_id;
end;
$$;

create or replace function public.update_auction_team(
  p_team_id uuid, p_name text, p_captain_name text, p_initial_purse bigint
) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_spent bigint;
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  perform 1 from public.auction_state where id = 1 for update;
  if exists (select 1 from public.auction_state where id = 1 and current_player_id is not null) then
    raise exception 'Close the active lot before editing team details';
  end if;
  if nullif(trim(p_name), '') is null or nullif(trim(p_captain_name), '') is null then
    raise exception 'Team and captain names are required';
  end if;
  if p_initial_purse <= 0 then raise exception 'Purse must be greater than zero'; end if;
  select coalesce(sum(amount), 0) into v_spent
  from public.auction_sales where team_id = p_team_id and reversed_at is null;
  if not exists (select 1 from public.teams where id = p_team_id) then raise exception 'Team not found'; end if;
  if p_initial_purse < v_spent then raise exception 'Starting purse cannot be lower than this team''s active purchases'; end if;

  update public.teams
  set name = trim(p_name), captain_name = trim(p_captain_name),
      initial_purse = p_initial_purse, purse = p_initial_purse - v_spent
  where id = p_team_id;
end;
$$;

create or replace function public.assign_team_captain(p_team_id uuid, p_profile_id uuid)
returns void
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  perform 1 from public.auction_state where id = 1 for update;
  if exists (select 1 from public.auction_state where id = 1 and current_player_id is not null) then
    raise exception 'Close the active lot before changing captain assignment';
  end if;
  if not exists (select 1 from public.teams where id = p_team_id) then raise exception 'Team not found'; end if;
  if p_profile_id is not null then
    if not exists (
      select 1 from public.profiles
      where id = p_profile_id and role = 'captain' and (team_id is null or team_id = p_team_id)
    ) then
      raise exception 'Choose an unassigned captain account or the current team captain';
    end if;
  end if;
  update public.profiles set team_id = null where team_id = p_team_id and id is distinct from p_profile_id;
  if p_profile_id is not null then
    update public.profiles set team_id = p_team_id where id = p_profile_id and role = 'captain';
  end if;
end;
$$;

create or replace function public.delete_auction_team(p_team_id uuid)
returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_team jsonb;
  v_profiles jsonb;
  v_players jsonb;
  v_sales jsonb;
  v_bids jsonb;
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  perform 1 from public.auction_state where id = 1 for update;
  if exists (select 1 from public.auction_state where id = 1 and current_player_id is not null) then
    raise exception 'Close or clear the active lot before deleting a team';
  end if;
  select to_jsonb(t) into v_team from public.teams t where t.id = p_team_id for update;
  if v_team is null then raise exception 'Team not found'; end if;
  select coalesce(jsonb_agg(to_jsonb(p)), '[]'::jsonb) into v_profiles
    from public.profiles p where p.team_id = p_team_id;
  select coalesce(jsonb_agg(to_jsonb(p)), '[]'::jsonb) into v_players
    from public.players p where p.sold_to_team_id = p_team_id;
  select coalesce(jsonb_agg(to_jsonb(s)), '[]'::jsonb) into v_sales
    from public.auction_sales s where s.team_id = p_team_id
      or s.player_id in (select id from public.players where sold_to_team_id = p_team_id);
  select coalesce(jsonb_agg(to_jsonb(b)), '[]'::jsonb) into v_bids
    from public.bids b where b.team_id = p_team_id
      or b.player_id in (select id from public.players where sold_to_team_id = p_team_id);
  insert into public.auction_admin_audit(actor_id, action, entity_type, entity_id, snapshot)
  values (auth.uid(), 'delete', 'team', p_team_id,
          jsonb_build_object('team', v_team, 'profiles', v_profiles, 'players', v_players, 'sales', v_sales, 'bids', v_bids));

  -- Remove bids for players being released as well as bids submitted by the deleted team.
  delete from public.bids b
  using public.players p
  where b.player_id = p.id and p.sold_to_team_id = p_team_id;
  delete from public.auction_sales s
  using public.players p
  where s.player_id = p.id and p.sold_to_team_id = p_team_id;
  update public.players
  set status = 'available', sold_to_team_id = null, sold_price = null
  where sold_to_team_id = p_team_id;
  update public.profiles set team_id = null where team_id = p_team_id;
  delete from public.bids where team_id = p_team_id;
  delete from public.auction_sales where team_id = p_team_id;
  delete from public.teams where id = p_team_id;
end;
$$;

create or replace function public.add_auction_player(
  p_name text, p_category text, p_base_price bigint
) returns uuid
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_max_players integer;
  v_count integer;
  v_id uuid;
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  perform 1 from public.auction_state where id = 1 for update;
  select max_players into v_max_players from public.auction_settings where id = 1;
  select count(*) into v_count from public.players;
  if v_count >= v_max_players then raise exception 'Configured player limit reached'; end if;
  if nullif(trim(p_name), '') is null then raise exception 'Player name is required'; end if;
  if p_base_price <= 0 then raise exception 'Base price must be greater than zero'; end if;
  if exists (select 1 from public.auction_state where id = 1 and current_player_id is not null) then
    raise exception 'Close the current lot before adding players';
  end if;
  insert into public.players(name, category, base_price, status)
  values(trim(p_name), coalesce(nullif(trim(p_category), ''), 'Player'), p_base_price, 'available')
  returning id into v_id;
  return v_id;
end;
$$;

create or replace function public.update_auction_player(
  p_player_id uuid, p_name text, p_category text, p_base_price bigint
) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  perform 1 from public.auction_state where id = 1 for update;
  if nullif(trim(p_name), '') is null or p_base_price <= 0 then raise exception 'Valid player name and base price are required'; end if;
  if exists (select 1 from public.players where id = p_player_id and status = 'sold') then
    raise exception 'Sold player details are locked; delete and re-register if required';
  end if;
  if exists (select 1 from public.auction_state where id = 1 and current_player_id = p_player_id) then
    raise exception 'Close or clear the current lot before editing this player';
  end if;
  update public.players
  set name = trim(p_name), category = coalesce(nullif(trim(p_category), ''), 'Player'), base_price = p_base_price
  where id = p_player_id;
  if not found then raise exception 'Player not found'; end if;
end;
$$;

-- A sold player can be removed. Any active sale is refunded before the player,
-- bids, and sale rows are removed; the complete pre-delete snapshot is audited.
create or replace function public.delete_auction_player(p_player_id uuid)
returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_player jsonb;
  v_bids jsonb;
  v_sales jsonb;
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  perform 1 from public.auction_state where id = 1 for update;
  select to_jsonb(p) into v_player from public.players p where p.id = p_player_id for update;
  if v_player is null then raise exception 'Player not found'; end if;
  select coalesce(jsonb_agg(to_jsonb(b)), '[]'::jsonb) into v_bids
    from public.bids b where b.player_id = p_player_id;
  select coalesce(jsonb_agg(to_jsonb(s)), '[]'::jsonb) into v_sales
    from public.auction_sales s where s.player_id = p_player_id;
  insert into public.auction_admin_audit(actor_id, action, entity_type, entity_id, snapshot)
  values (auth.uid(), 'delete', 'player', p_player_id,
          jsonb_build_object('player', v_player, 'bids', v_bids, 'sales', v_sales));

  -- Refund this player's active sale amount to the purchasing team(s).
  update public.teams t
  set purse = least(t.initial_purse, t.purse + refunds.total_amount)
  from (
    select team_id, sum(amount)::bigint as total_amount
    from public.auction_sales
    where player_id = p_player_id and reversed_at is null
    group by team_id
  ) refunds
  where t.id = refunds.team_id;

  update public.auction_state
  set status = case when status in ('live', 'completed') then 'paused' else status end,
      current_player_id = null, current_bid = 0, highest_bidder_team_id = null, updated_at = now()
  where id = 1 and (current_player_id = p_player_id or status = 'completed');

  delete from public.bids where player_id = p_player_id;
  delete from public.auction_sales where player_id = p_player_id;
  delete from public.players where id = p_player_id;
  if not found then raise exception 'Player could not be deleted'; end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- 3. Auction runtime: configurable team/player/squad limits and bid increments
-- ---------------------------------------------------------------------------
create or replace function public.place_bid(p_team_id uuid, p_amount bigint)
returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  a public.auction_state%rowtype;
  t public.teams%rowtype;
  v_count integer;
  v_settings public.auction_settings%rowtype;
  v_increment bigint;
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  if not exists (select 1 from public.profiles where id = auth.uid() and role = 'captain' and team_id = p_team_id) then
    raise exception 'You can only bid for your own team';
  end if;
  select * into a from public.auction_state where id = 1 for update;
  select * into v_settings from public.auction_settings where id = 1;
  if a.status <> 'live' or a.current_player_id is null then raise exception 'Bidding is not open'; end if;
  if a.highest_bidder_team_id = p_team_id then raise exception 'Another team must bid before your next bid'; end if;
  v_increment := p_amount - a.current_bid;
  if not (v_increment = any(v_settings.bid_increments)) then
    raise exception 'Choose one of the configured bid increments';
  end if;
  select * into t from public.teams where id = p_team_id for update;
  if not found then raise exception 'Team not found'; end if;
  select count(*) into v_count from public.players where sold_to_team_id = p_team_id;
  if v_count >= v_settings.squad_size then raise exception 'Your squad has reached its configured size'; end if;
  if p_amount > t.purse then raise exception 'Bid exceeds your remaining purse'; end if;
  insert into public.bids(player_id, team_id, amount, bidder_id)
  values (a.current_player_id, p_team_id, p_amount, auth.uid());
  update public.auction_state set current_bid = p_amount, highest_bidder_team_id = p_team_id, updated_at = now()
  where id = 1;
end;
$$;

create or replace function public.start_auction()
returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  a public.auction_state%rowtype;
  v_settings public.auction_settings%rowtype;
  v_teams integer;
  v_players integer;
  v_sold integer;
  v_next public.players%rowtype;
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  select * into a from public.auction_state where id = 1 for update;
  select * into v_settings from public.auction_settings where id = 1;
  select count(*) into v_teams from public.teams;
  select count(*) into v_players from public.players;
  select count(*) into v_sold from public.players where status = 'sold';
  if v_teams <> v_settings.required_team_count then
    raise exception 'Create exactly % teams before starting', v_settings.required_team_count;
  end if;
  if v_players < 1 then raise exception 'Register at least one player before starting'; end if;
  if v_players > v_settings.max_players then raise exception 'Configured player limit exceeded'; end if;
  if v_sold >= v_players then
    update public.auction_state set status = 'completed', current_player_id = null,
      current_bid = 0, highest_bidder_team_id = null, updated_at = now() where id = 1;
    return;
  end if;
  if a.current_player_id is not null then
    update public.auction_state set status = 'live', updated_at = now() where id = 1;
    return;
  end if;
  if not exists (select 1 from public.players where status = 'available') then
    update public.players set status = 'available', reauction_count = reauction_count + 1
    where status = 'unsold' and sold_to_team_id is null and reauction_count < v_settings.max_reauction_rounds;
  end if;
  select * into v_next from public.players where status = 'available' order by random() limit 1;
  if not found then
    update public.auction_state set status = 'completed', current_player_id = null,
      current_bid = 0, highest_bidder_team_id = null, updated_at = now() where id = 1;
    return;
  end if;
  update public.players set status = 'live' where id = v_next.id;
  update public.auction_state set status = 'live', current_player_id = v_next.id,
    current_bid = v_next.base_price, highest_bidder_team_id = null, updated_at = now() where id = 1;
end;
$$;

create or replace function public.close_lot(p_sold boolean default true)
returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  a public.auction_state%rowtype;
  v_settings public.auction_settings%rowtype;
  v_count integer;
  v_sold integer;
  v_total_players integer;
  v_next public.players%rowtype;
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  select * into a from public.auction_state where id = 1 for update;
  select * into v_settings from public.auction_settings where id = 1;
  if a.current_player_id is null then raise exception 'No player on the block'; end if;
  if p_sold and a.highest_bidder_team_id is null then
    raise exception 'No bid recorded; mark this player unsold instead';
  end if;
  if p_sold and a.highest_bidder_team_id is not null then
    select count(*) into v_count from public.players where sold_to_team_id = a.highest_bidder_team_id;
    if v_count >= v_settings.squad_size then raise exception 'Winning team already has its configured squad size'; end if;
    update public.teams set purse = purse - a.current_bid
    where id = a.highest_bidder_team_id and purse >= a.current_bid;
    if not found then raise exception 'Winning team purse is insufficient'; end if;
    update public.players set status = 'sold', sold_to_team_id = a.highest_bidder_team_id,
      sold_price = a.current_bid where id = a.current_player_id;
    insert into public.auction_sales(player_id, team_id, amount)
    values (a.current_player_id, a.highest_bidder_team_id, a.current_bid);
  else
    update public.players set status = 'unsold', sold_to_team_id = null, sold_price = null
    where id = a.current_player_id;
  end if;

  select count(*) into v_sold from public.players where status = 'sold';
  select count(*) into v_total_players from public.players;
  if v_total_players = 0 or v_sold >= v_total_players then
    update public.auction_state set status = 'completed', current_player_id = null,
      current_bid = 0, highest_bidder_team_id = null, updated_at = now() where id = 1;
    return;
  end if;

  if not exists (select 1 from public.players where status = 'available') then
    update public.players set status = 'available', reauction_count = reauction_count + 1
    where status = 'unsold' and sold_to_team_id is null and reauction_count < v_settings.max_reauction_rounds;
  end if;
  select * into v_next from public.players where status = 'available' order by random() limit 1;
  if found then
    update public.players set status = 'live' where id = v_next.id;
    update public.auction_state set status = 'live', current_player_id = v_next.id,
      current_bid = v_next.base_price, highest_bidder_team_id = null, updated_at = now() where id = 1;
  else
    update public.auction_state set status = 'completed', current_player_id = null,
      current_bid = 0, highest_bidder_team_id = null, updated_at = now() where id = 1;
  end if;
end;
$$;

create or replace function public.undo_last_sale()
returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  s public.auction_sales%rowtype;
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  perform 1 from public.auction_state where id = 1 for update;
  select * into s from public.auction_sales
  where reversed_at is null order by sold_at desc limit 1 for update;
  if not found then raise exception 'No sale to undo'; end if;
  update public.teams set purse = purse + s.amount where id = s.team_id;
  update public.players set status = 'available', sold_to_team_id = null, sold_price = null
  where id = s.player_id;
  update public.auction_sales set reversed_at = now() where id = s.id;
end;
$$;

create or replace function public.pause_auction()
returns void
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  perform 1 from public.auction_state where id = 1 for update;
  if not exists (select 1 from public.auction_state where id = 1 and status = 'live') then
    raise exception 'Auction is not currently live';
  end if;
  update public.auction_state set status = 'paused', updated_at = now() where id = 1;
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. Restart current auction or create a fresh season from the website
-- ---------------------------------------------------------------------------
create or replace function public.restart_auction()
returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_snapshot jsonb;
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  perform 1 from public.auction_state where id = 1 for update;
  select jsonb_build_object(
    'archive_type', 'auction_restart', 'season_name', (select season_name from public.auction_settings where id = 1),
    'archived_at', now(),
    'settings', (select to_jsonb(s) from public.auction_settings s where id = 1),
    'teams', (select coalesce(jsonb_agg(to_jsonb(t)), '[]'::jsonb) from public.teams t),
    'players', (select coalesce(jsonb_agg(to_jsonb(p)), '[]'::jsonb) from public.players p),
    'bids', (select coalesce(jsonb_agg(to_jsonb(b)), '[]'::jsonb) from public.bids b),
    'sales', (select coalesce(jsonb_agg(to_jsonb(s)), '[]'::jsonb) from public.auction_sales s),
    'auction_state', (select to_jsonb(a) from public.auction_state a where id = 1)
  ) into v_snapshot;
  insert into public.auction_archives(archived_by, snapshot) values (auth.uid(), v_snapshot);

  update public.auction_state set status = 'setup', current_player_id = null,
    current_bid = 0, highest_bidder_team_id = null, updated_at = now() where id = 1;
  delete from public.bids where id is not null;
  delete from public.auction_sales where id is not null;
  update public.players set status = 'available', sold_to_team_id = null, sold_price = null,
    reauction_count = 0 where id is not null;
  update public.teams set purse = initial_purse where id is not null;
end;
$$;

create or replace function public.start_new_auction_season(p_season_name text)
returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_snapshot jsonb;
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  if nullif(trim(p_season_name), '') is null then raise exception 'Enter the new season name'; end if;
  perform 1 from public.auction_state where id = 1 for update;
  select jsonb_build_object(
    'archive_type', 'new_season', 'season_name', (select season_name from public.auction_settings where id = 1),
    'archived_at', now(),
    'settings', (select to_jsonb(s) from public.auction_settings s where id = 1),
    'teams', (select coalesce(jsonb_agg(to_jsonb(t)), '[]'::jsonb) from public.teams t),
    'players', (select coalesce(jsonb_agg(to_jsonb(p)), '[]'::jsonb) from public.players p),
    'bids', (select coalesce(jsonb_agg(to_jsonb(b)), '[]'::jsonb) from public.bids b),
    'sales', (select coalesce(jsonb_agg(to_jsonb(s)), '[]'::jsonb) from public.auction_sales s),
    'auction_state', (select to_jsonb(a) from public.auction_state a where id = 1)
  ) into v_snapshot;
  insert into public.auction_archives(archived_by, snapshot) values (auth.uid(), v_snapshot);

  update public.auction_state set status = 'setup', current_player_id = null,
    current_bid = 0, highest_bidder_team_id = null, updated_at = now() where id = 1;
  delete from public.bids where id is not null;
  delete from public.auction_sales where id is not null;
  delete from public.players where id is not null;
  update public.teams set purse = initial_purse where id is not null;
  update public.auction_settings set season_name = trim(p_season_name), updated_at = now() where id = 1;
end;
$$;

-- Existing logo-upload RPC, retained for compatibility with the current frontend.
create or replace function public.set_team_logo(p_team_id uuid, p_logo_url text)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if not (public.is_host() or exists (
    select 1 from public.profiles where id = auth.uid() and role = 'captain' and team_id = p_team_id
  )) then
    raise exception 'You can only update your own team logo';
  end if;
  if p_logo_url not like '%/storage/v1/object/public/team-logos/%' then raise exception 'Invalid team logo URL'; end if;
  update public.teams set logo_url = p_logo_url where id = p_team_id;
  if not found then raise exception 'Team not found'; end if;
end;
$$;

-- Add host-visible configuration and archive tables to Realtime when available.
do $$
declare
  tbl text;
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    foreach tbl in array array['teams','players','bids','auction_state','auction_sales','auction_settings','auction_archives','auction_admin_audit'] loop
      if not exists (
        select 1 from pg_publication_tables
        where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = tbl
      ) then
        execute format('alter publication supabase_realtime add table public.%I', tbl);
      end if;
    end loop;
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 5. Lock down table writes and RPC execution.
-- Browser clients read the tables; all auction mutations go through host-checked
-- SECURITY DEFINER functions. Captain registration writes profiles via the
-- trusted auth trigger, not a browser table insert.
-- ---------------------------------------------------------------------------
drop policy if exists "host manages teams" on public.teams;
drop policy if exists "host manages players" on public.players;
drop policy if exists "captain profile insert" on public.profiles;
drop policy if exists "host updates profiles" on public.profiles;
drop policy if exists "captain bid insert via rpc only" on public.bids;
drop policy if exists "host controls auction" on public.auction_state;
revoke insert, update, delete, truncate on public.teams, public.profiles, public.players,
  public.bids, public.auction_state, public.auction_sales from public, anon, authenticated;

revoke all on function public.update_auction_settings(text,integer,integer,integer,integer,bigint,bigint[]) from public, anon;
revoke all on function public.add_auction_team(text,text,bigint) from public, anon;
revoke all on function public.update_auction_team(uuid,text,text,bigint) from public, anon;
revoke all on function public.assign_team_captain(uuid,uuid) from public, anon;
revoke all on function public.delete_auction_team(uuid) from public, anon;
revoke all on function public.add_auction_player(text,text,bigint) from public, anon;
revoke all on function public.update_auction_player(uuid,text,text,bigint) from public, anon;
revoke all on function public.delete_auction_player(uuid) from public, anon;
revoke all on function public.place_bid(uuid,bigint) from public, anon;
revoke all on function public.start_auction() from public, anon;
revoke all on function public.close_lot(boolean) from public, anon;
revoke all on function public.undo_last_sale() from public, anon;
revoke all on function public.pause_auction() from public, anon;
revoke all on function public.restart_auction() from public, anon;
revoke all on function public.start_new_auction_season(text) from public, anon;
revoke all on function public.set_team_logo(uuid,text) from public, anon;

grant execute on function public.update_auction_settings(text,integer,integer,integer,integer,bigint,bigint[]) to authenticated;
grant execute on function public.add_auction_team(text,text,bigint) to authenticated;
grant execute on function public.update_auction_team(uuid,text,text,bigint) to authenticated;
grant execute on function public.assign_team_captain(uuid,uuid) to authenticated;
grant execute on function public.delete_auction_team(uuid) to authenticated;
grant execute on function public.add_auction_player(text,text,bigint) to authenticated;
grant execute on function public.update_auction_player(uuid,text,text,bigint) to authenticated;
grant execute on function public.delete_auction_player(uuid) to authenticated;
grant execute on function public.place_bid(uuid,bigint) to authenticated;
grant execute on function public.start_auction() to authenticated;
grant execute on function public.close_lot(boolean) to authenticated;
grant execute on function public.undo_last_sale() to authenticated;
grant execute on function public.pause_auction() to authenticated;
grant execute on function public.restart_auction() to authenticated;
grant execute on function public.start_new_auction_season(text) to authenticated;
grant execute on function public.set_team_logo(uuid,text) to authenticated;

notify pgrst, 'reload schema';

commit;
