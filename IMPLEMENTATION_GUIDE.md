# Society Auction Manager — release implementation guide

## Changes in this release

- Zero-price registration/editing works in the frontend and database; legacy constraints that require a positive base price are removed and replaced with `base_price >= 0`.
- The automatic unsold lottery begins after exactly two re-auction passes.
- The host has a **Start Lottery Now** button to skip remaining re-auction passes at any time, plus Stop and Resume controls. If a lot is active, it is closed as unsold and its bids remain historical only.
- Lottery assignment requires both an open squad place and sufficient remaining purse for the specific player's base price. Teams with more eligible open slots receive proportionally higher random selection weight.
- Lottery assignments charge and record the player's base price. Zero-price players can be assigned to a team with zero remaining purse; positive-price players cannot be assigned to a team that cannot afford them.
- If no unsold player can be afforded by an eligible team, lottery state is paused and the player remains unsold. The app does not silently overdraw a purse or exceed squad size.
- Individual and bulk Auction History cleanup functions now have explicit `WHERE` clauses on every `DELETE` statement. Bulk cleanup only removes archive snapshots and host audit entries.
- Existing Player Pool price display/order, current-player recent bid filtering, sale history, archive downloads, guest read-only viewing, and Patel's 2027 footer remain in place.

## Existing deployment (current Vercel/Supabase site)

1. Back up Supabase and GitHub.
2. Run **only** `supabase/final_auction_bugfix_upgrade.sql` in Supabase SQL Editor. This migration includes the zero-price constraint repair, replacement player/auction/lottery RPCs, manual lottery start RPC, and corrected history cleanup functions.
3. Replace the GitHub repository contents with this project and push to the existing Vercel project.
4. Keep existing `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY` settings unchanged.
5. Since guest viewing is already working, do not rerun the guest-access script unless its permissions were separately changed.

Do not run `schema.sql`, `auction_features_upgrade.sql`, `allow_zero_player_base_price.sql`, or the standalone `history_cleanup_upgrade.sql` as part of this update. They are older setup/helper files; the consolidated migration supersedes them.

## Fresh deployment

Run `supabase/schema.sql` once, then `supabase/annual_auction_upgrade.sql`, then `supabase/guest_viewer_access.sql`. The annual upgrade file includes the consolidated fixes at its end, so a separate final bug-fix migration is not required on a fresh database.

## Lottery state and safeguards

| Situation | Expected result |
|---|---|
| All players in a pass have been processed, unsold players remain, and fewer than two re-auction passes have run | Remaining unsold players are made available for the next re-auction pass. |
| The second re-auction pass is exhausted | Database changes the auction state to `lottery` and sets `lottery_active = true`. |
| Host starts lottery early, including during an active lot | The active player is marked unsold, remaining non-sold players enter the lottery pool, and the re-auction passes are skipped. Existing bids remain historical only. |
| Team has an open slot and purse >= selected player's base price | Team is eligible for the weighted random draw. |
| Team has zero purse and selected player's base price is positive | Team is not eligible. |
| Team has zero purse and selected player's base price is zero | Team is eligible if it has an open slot. |
| No remaining team can afford an unsold player and has an open slot | Lottery pauses; player remains unsold. Host can adjust purse/squad capacity and resume. |
| Host stops an active lottery | `lottery_active` becomes false; host can resume with the lottery button. |

Manual start is available even while a player is on the block. The host must confirm; the active lot is closed as unsold, current bids remain in the bid history but do not count as a sale, and every remaining non-sold player enters the lottery pool.

## Verification checklist

- [ ] Host can register a player priced at ₹0.
- [ ] Host can edit an unsold player's price to ₹0.
- [ ] Negative and decimal base prices are rejected.
- [ ] A positive-price lottery player is never allocated to a team with insufficient remaining purse.
- [ ] A ₹0 lottery player may be allocated to a team with ₹0 remaining, if it has an open squad slot.
- [ ] A team at its squad limit is never eligible.
- [ ] Teams with more eligible vacant places have higher random lottery weight.
- [ ] Lottery starts automatically after two unsold re-auction passes.
- [ ] Host can manually start the lottery early, including during an active lot; the active player is closed as unsold and its bids remain historical only.
- [ ] Host can stop and resume the lottery.
- [ ] If no team can afford a remaining unsold player, lottery pauses without making an invalid sale.
- [ ] Bulk history cleanup deletes archives and audit records with explicit `WHERE` predicates only.
- [ ] Individual archive and audit deletion still work.
- [ ] Active players, teams, bids, sales, purses and captain accounts remain unchanged by history cleanup.
- [ ] Vercel uses the same Supabase project where the migration was run.

## Build and local test

```bash
cp .env.example .env
npm install
npm run dev
npm run build
```

A successful frontend build does not verify a live Supabase deployment. Test the migration in the intended Supabase project and run the checklist with temporary test data before the real auction.
