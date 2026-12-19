# Society Auction Manager

A responsive React + Supabase auction website with host/captain accounts, public read-only guest viewing, configurable seasons, team purses, player pools, auction history, and an unsold-player lottery.

## Upgrade an existing website (recommended for your current Vercel project)

Use this path when the website is already connected to your existing Supabase project and guest viewing currently works.

1. **Back up first.** Make a copy of the GitHub repository and take a Supabase database backup.
2. In Supabase → **SQL Editor**, open and execute **only** `supabase/final_auction_bugfix_upgrade.sql` from this release. It replaces the player registration and auction/lottery RPCs, removes legacy base-price constraints that reject zero, installs the safe history cleanup functions, and adds the host's early-start lottery RPC. It does not reset or delete the current teams, players, bids, sales, purses, archives, or profiles.
3. Wait for the SQL Editor to report success. If it reports an error, stop and share the exact error text; do not run the older migrations to try to fix it.
4. Replace the existing GitHub project files with this package. Keep your existing Vercel project and the same `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY` environment variables.
5. Commit and push. Check that Vercel completes deployment successfully.
6. Sign in as host, refresh the website, and test with a few dummy players/teams before the real auction.

**Do not execute these older files for this upgrade:** `schema.sql`, `auction_features_upgrade.sql`, `allow_zero_player_base_price.sql`, or `history_cleanup_upgrade.sql`. The consolidated migration supersedes them. The legacy `auction_features_upgrade.sql` and the standalone helper files are retained only for reference and are marked deprecated. Because guest view already works, do not rerun `guest_viewer_access.sql` unless you intentionally need to restore guest permissions after changing database grants.

## Brand-new Supabase project

1. Create a Supabase project and enable Email authentication.
2. Run `supabase/schema.sql` once.
3. Run `supabase/annual_auction_upgrade.sql` once. This file includes the current zero-price, lottery, and history-cleanup fixes at its end.
4. Run `supabase/guest_viewer_access.sql` once to enable read-only guest viewing.
5. Seed the teams before creating the host account, because the captain signup trigger requires a team. Example for the default five teams:

```sql
insert into public.teams(name, captain_name, purse, initial_purse) values
  ('Team 1', 'Captain 1', 50000, 50000),
  ('Team 2', 'Captain 2', 50000, 50000),
  ('Team 3', 'Captain 3', 50000, 50000),
  ('Team 4', 'Captain 4', 50000, 50000),
  ('Team 5', 'Captain 5', 50000, 50000);
```

6. Set `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY` in `.env` for local development and in Vercel project settings. Never expose the Supabase `service_role` key in the browser.
7. Add the local/deployed website URLs under Supabase Authentication URL Configuration.
8. Register a normal account, sign in once, and promote its profile to host (replace the email):

```sql
update public.profiles
set role = 'host', team_id = null
where id = (select id from auth.users where email = 'HOST_EMAIL');
```

9. Sign out and sign in again. Host controls will appear.

## Auction behaviour

- The host can configure the season name, team count, player registration limit, squad size, default purse, and bid increments.
- The auction can start when the configured team count exists and at least one player is registered. The player limit is a maximum, not a minimum.
- Player prices are whole rupee amounts. **₹0 is valid** for registration and editing; negative values, blank values, and decimals are rejected. The database removes legacy `base_price > 0` checks and enforces `base_price >= 0`.
- Player Pool displays **Price**: sold players show the actual sold price; unsold/available players show base price. The list is sorted from highest to lowest price.
- Recent bids are shown only for the player currently on the block; the panel clears visually when the next player is nominated.
- Unsold players receive exactly two re-auction passes. Once the second pass is exhausted, the database automatically activates the lottery.
- The host can also choose **Start Lottery Now** before the two passes finish. This deliberately skips remaining re-auction passes and moves all non-sold players into the lottery pool. When used during a live lot, the current player is marked unsold, the active lot is closed, and its bids are retained only as historical records (they are not treated as a sale). A paused lottery can be resumed by the host, and an active lottery can be stopped by the host.
- Lottery player selection is random. Team selection is random and weighted by the number of free squad slots. **A team is considered only when it has an open squad slot and its remaining purse is at least the selected player's base price.** A ₹0 player can be assigned to a team with ₹0 remaining; a positive-price player cannot. The player's base price is deducted from the selected team's purse and recorded as a sale.
- If unassigned unsold players remain but no team can afford any of them while also having an open squad slot, the lottery pauses and reports why. The host can increase a team's purse or squad capacity and resume. The system never assigns a player to an unaffordable team or beyond its squad limit.
- The signed-in host browser runs the automatic draw loop. If the host closes the page during an active lottery, the state stays active; the host dashboard resumes the draw loop when reopened.
- **Restart same auction** archives the run, clears its bids/sales, returns registered players to the pool, and restores team purses. Teams and player registrations remain.
- **Start a new season** archives the current season, removes its player list and auction activity, restores team purses, and retains teams/captain accounts.
- Auction History allows individual archive/audit deletion or a confirmed **Clear all old history** action. Every deletion query has an explicit `WHERE` clause. Cleanup affects only `auction_archives` and `auction_admin_audit`; active auction data is untouched.
- The site footer credits Patel's development team through 2027.

## Guest viewer (read-only)

The sign-in page includes **Continue as Guest · View Only**. Guests can view public team standings, player pool, current auction state, public bid activity (without bidder account IDs), and public season settings. Guests cannot bid, edit data, manage teams, or access profiles, archives, sales ledger rows, or host audit records.

For a new database, run `supabase/guest_viewer_access.sql` after the annual upgrade. For an existing deployment where guest mode already works, do not rerun it unnecessarily.

## Security and operational notes

- Use only the Supabase publishable/anon key in Vite frontend settings. Never expose the `service_role` key.
- All sensitive mutations run through `SECURITY DEFINER` RPCs that verify `public.is_host()` or the captain's own team. Browser clients do not receive direct write permissions to core auction tables.
- Keep the host login private and retain regular database backups. The audit log is useful for review, but it is not a substitute for a database backup.
- Test with dummy data before a live event, especially a zero-price player, an unaffordable lottery candidate, a team with zero purse, the manual lottery button, and history cleanup.

## Local development

```bash
cp .env.example .env
npm install
npm run dev
```

Production build:

```bash
npm run build
```
