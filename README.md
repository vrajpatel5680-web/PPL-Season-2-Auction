# Society Auction Manager

A responsive React + Supabase auction application designed to be reused for future society auctions. Team count, player limit, squad size, starting purse, season name, bid increments and unsold-player re-auction rounds are configurable from the host dashboard.

## Existing Vercel deployment: upgrade safely

This is the path to use when your current website is already connected to Supabase and Vercel.

1. **Back up first.** Download a Supabase database backup and make a copy of the current GitHub repository.
2. The annual upgrade `supabase/annual_auction_upgrade.sql` should already be applied to the existing Supabase project. Do not rerun it just for guest viewing.
3. To enable public read-only access, run `supabase/guest_viewer_access.sql` once in Supabase SQL Editor.
4. Replace the source files in your existing GitHub repository with the files in this package. Keep the same repository and Vercel project.
5. Keep the existing Vercel environment variables `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY`. Never place a Supabase `service_role` or secret key in frontend variables.
6. Commit and push. Confirm the Vercel deployment completes successfully.
7. Sign in as the host, open **Manage Auction**, verify the season settings and test with a few dummy players before using real data.

**Do not run `supabase/schema.sql` against an existing database.** The original base schema is only for a brand-new, empty Supabase project.

## Brand-new Supabase project

1. Create a Supabase project and enable Email authentication.
2. Run `supabase/schema.sql` once.
3. Run `supabase/annual_auction_upgrade.sql` once.
4. Run `supabase/guest_viewer_access.sql` once to enable public read-only viewing.
5. Before host signup, insert the initial default teams in SQL Editor (the signup trigger requires a team to be selected). Example for the defaults:

```sql
insert into public.teams(name, captain_name, purse, initial_purse) values
  ('Team 1', 'Captain 1', 50000, 50000),
  ('Team 2', 'Captain 2', 50000, 50000),
  ('Team 3', 'Captain 3', 50000, 50000),
  ('Team 4', 'Captain 4', 50000, 50000),
  ('Team 5', 'Captain 5', 50000, 50000);
```

6. Set `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY` in `.env` for local development and in Vercel project settings for deployment.
7. Add the local/deployed website URLs under Supabase Authentication URL Configuration.
8. Create a normal account using Team 1, sign in once, then promote that profile to host as described below. The host can then edit the seed teams and create future teams from the website.

## Create the host account

The signup trigger creates captain profiles only. It does not trust browser-supplied role metadata. The one-time bootstrap procedure is to register using one of the seed teams, then promote that profile.

1. Open the website, create a normal account using Team 1, and confirm the account if email confirmation is enabled.
2. Sign in once so the profile is created.
3. In Supabase SQL Editor, promote that user (replace the email):

```sql
update public.profiles
set role = 'host', team_id = null
where id = (select id from auth.users where email = 'HOST_EMAIL');
```

4. Sign out and sign in again. Host controls will appear. Team 1 becomes available for its actual captain.

Keep the host account private. Do not set `role = 'host'` in client-side sign-up metadata.

## Auction behaviour

- A host can configure the required team count, player registration limit, squad size, default team purse, season label and allowed bid increments from the website.
- The auction can start as soon as the configured number of teams exists and **at least one player** is registered. The player limit is a maximum, not a minimum; 45 players are not required.
- Player nomination is random and happens in the database. Captains can bid only for their own team. The database validates the configured bid increments, turn-taking, remaining purse and squad limit.
- Closing a lot records the sale or marks the player unsold, then randomly nominates the next eligible player. Unsold players are recycled for the configured number of additional rounds (default one; set zero to disable re-auction), then the auction completes if no players remain eligible.
- A host can edit and delete teams. Deleting a team unassigns its captain profile, returns players bought by that team to the available pool, and removes that team's current-run bids and sales. The action is recorded in the host audit log. Team deletion and editing are disabled while a lot is active.
- A host can edit player details and delete any player, including a sold player. Deleting a sold player refunds the active sale amount to the purchasing team and removes that player's current-run bid/sale rows. A before-delete snapshot is kept in the host audit log.
- **Restart same auction** archives the current run, clears bids and sales, returns all registered players to the pool and restores team purses. Team registrations and player registrations remain.
- **Start a new season** archives the current season, removes its player list and auction activity, restores team purses and retains teams/captain accounts. Register the new season's players afterward.
- The host can download archived JSON snapshots and current results CSV.

## Annual operation: no code edits required

For the next season, the host can:

1. Open **Manage Auction** and adjust the season name, team count, player limit, squad size, purse and bid increments.
2. Use **Start a new season** to archive and clear the previous season's player roster and sale/bid activity while retaining the teams and captain accounts.
3. Edit, add or delete teams, then register the new players.
4. Start the auction once the configured number of teams and at least one player are ready.

The SQL migration is a one-time setup for this version. Normal annual changes are made from the website.

## Security and operational notes

- Use only the Supabase publishable/anon key in Vite frontend settings. Never expose the `service_role` key.
- Destructive operations run through `SECURITY DEFINER` database functions that check the signed-in user's host profile. Browser clients have read-only access to core auction tables; mutations must use the checked RPC functions. Captain registration uses a limited public view containing only team IDs and names. Browser clients cannot directly edit profile roles or auction settings.
- Before a live event, test player deletion, sold-player refunds, team deletion, restart and new-season creation using dummy data.
- Keep the host login private and retain regular database backups. The audit log is useful for review, but it is not a substitute for a database backup.
- If the site displays a database error after migration, inspect the failing Network request's Request URL and Response; confirm the Vercel app and SQL migration point to the same Supabase project.

## Local development

```bash
cp .env.example .env
npm install
npm run dev
```

Build verification:

```bash
npm run build
```


## Public guest viewer (read-only)

The sign-in page includes **Continue as Guest · View Only**. Guests can view the live auction, teams, player pool, current-season sales, and recent bids without creating an account. They cannot place bids, edit records, manage teams, restart the auction, or access profiles, archives, or host audit logs. The public bid feed excludes bidder account IDs, and the database grants the anonymous role SELECT-only access to the specific public columns needed by the viewer.

For an existing Supabase project, run `supabase/guest_viewer_access.sql` once after `supabase/annual_auction_upgrade.sql`. This migration grants the `anon` role read access only to the public auction columns and explicitly withholds bidder user IDs and private tables. Do not expose the Supabase service-role key in Vercel or the browser.
