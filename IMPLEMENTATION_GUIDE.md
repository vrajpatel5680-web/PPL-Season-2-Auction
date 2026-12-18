# PPL Season 2 — upgrade implementation

## What changed
- Fixed captain bid increments: +₹1,000, +₹2,000, +₹5,000 only.
- A team cannot bid twice consecutively; another team must bid between its bids.
- Host starts/resumes the auction, but cannot pick a player. Supabase randomly selects.
- Every closed lot automatically advances to a random next player.
- Unsold players are recycled when the current available pool is exhausted.
- Auction requires exactly 5 teams and 45 players to start, and completes after 45 sales.
- Host can delete only a non-sold, non-current player with no bid/sale history.
- Restart archives the run, resets player sale statuses and team purses, and preserves teams/accounts/logos.
- A unique database index allows only one host profile; public registration continues to create captain profiles only.

## Apply to an existing deployment
1. Back up your Supabase project and current GitHub repository.
2. In the existing Supabase project, run `supabase/ppl_season2_feature_upgrade.sql` once.
3. Replace the code in your existing GitHub repository with this package's files.
4. Commit and push. The same Vercel project should deploy automatically.
5. Keep the current Vercel environment variables `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY`.
6. Test with dummy users before the live auction.

Do not rerun `supabase/schema.sql` against an existing database. For a brand-new Supabase project only, run `schema.sql` first and then the upgrade migration.

## Important safeguards
- The database, not browser code, enforces bid increments, turn-taking, random nomination, host-only actions and the one-host limit.
- Deletion is deliberately blocked for sold players, the current lot, and players with bid/sale history so historical records are not broken.
- Restart archives the previous run as JSON in `public.auction_archives`; it does not delete accounts, teams, player registrations or logos.
