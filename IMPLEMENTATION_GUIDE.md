# Society Auction Manager — implementation and deployment

## What this package changes

- Host can delete any player status. Deleting a sold player refunds the active sale amount to the team and stores a before-delete audit snapshot.
- Host can edit/delete teams. A deleted team's captain profile is unassigned; players bought by that team return to the pool.
- Host can add/edit players and add/edit/delete teams from the website.
- Auction configuration is stored in Supabase and is editable in the host dashboard: season label, required team count, max player registrations, squad size, default purse, bid increments and unsold-player re-auction rounds (0–5).
- Auction start requires the configured team count and at least one player. The maximum player count is not a start requirement.
- Restart archives the run and clears current bids/sales while retaining the roster. New Season archives and removes the old player roster while retaining teams and captain accounts.
- Archive snapshots and destructive host operations are recorded for review.
- The old duplicate upgrade SQL paths are removed. `annual_auction_upgrade.sql` is the single upgrade path for this app version.

## Existing deployment

1. Back up the current repository and Supabase data.
2. Keep the already-applied `supabase/annual_auction_upgrade.sql`; do not rerun it for this guest-view update.
3. Run `supabase/guest_viewer_access.sql` once in the existing Supabase project's SQL Editor.
4. Replace the source files in the current GitHub repository with this package.
5. Preserve the existing Vercel project and `VITE_SUPABASE_URL` / `VITE_SUPABASE_ANON_KEY` environment variables.
6. Push the changes and confirm the Vercel build passes.
7. Test with dummy data before running the real auction.

Do not rerun `schema.sql` on an existing database.

## Fresh deployment

Run `supabase/schema.sql` once, then run `supabase/annual_auction_upgrade.sql` once, followed by `supabase/guest_viewer_access.sql` once. Continue with the host-account instructions in `README.md`.

## Important action semantics

| Action | What it changes | What it preserves |
|---|---|---|
| Delete player | Removes player, bids and sales; refunds active sale amount if sold | Before-delete audit snapshot |
| Delete team | Removes team-specific bids/sales; releases its purchased players; unassigns captain profile | Before-delete audit snapshot |
| Restart same auction | Clears bids/sales; resets players to available and restores team purses | Teams, captain accounts, player registrations, archived run |
| Start new season | Clears players, bids and sales; restores team purses; changes season name | Teams, captain accounts, archived season |

## Verification checklist

- [ ] Host can register a single player and start an auction with the configured number of teams.
- [ ] Auction start does not require the maximum player count.
- [ ] A captain can bid only for their own team.
- [ ] The database enforces bid increments, purse and squad limits.
- [ ] Host can delete available, unsold, live and sold players.
- [ ] Deleting a sold player restores the active sale amount to the purchasing team's purse.
- [ ] Host can edit a team's name, captain and starting purse.
- [ ] Host can delete a team when no lot is currently on the block.
- [ ] Restart same auction clears the current bid feed and sales, resets player statuses and restores purses.
- [ ] Start new season archives the old season, retains teams/captain accounts and clears the previous player pool.
- [ ] Host can inspect and download archives.
- [ ] Vercel is connected to the same Supabase project where the migration was run.

The SQL migration is intended to be run once per Supabase database for this application version. Normal year-to-year configuration is done from the website.


## Optional public guest viewer

To enable no-login, read-only guest access on the sign-in page, deploy the frontend containing the guest viewer update and run `supabase/guest_viewer_access.sql` once in Supabase SQL Editor. This must be applied after the annual auction upgrade. It grants anonymous SELECT access only to the public teams, player pool, recent bid fields (excluding bidder IDs), auction state, and public season settings. It does not grant anonymous write access or access to profiles, archived snapshots, admin audit records, or sale ledger rows. The signed-in app retains its SELECT grants, with RLS continuing to enforce the existing host/captain visibility rules.
