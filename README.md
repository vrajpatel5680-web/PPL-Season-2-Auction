# Peak Premier League (PPL) — Season 2

Responsive React + Supabase auction website for 5 teams, 45 players and a maximum squad size of 9.

## Backend setup (fresh Supabase project)

1. Create a Supabase project.
2. In Authentication > Providers, enable Email.
3. Open SQL Editor > New query, paste the entire `supabase/schema.sql`, and run it ONCE on a fresh project.
4. In Authentication > URL Configuration, set your local Site URL to `http://localhost:5173` while testing. Add your deployed Vercel URL later. Configure email confirmation to suit your private event.
5. In Project Settings > API, copy Project URL and the Publishable key (or legacy anon key). Never use the secret/service_role key in a browser.
6. Copy `.env.example` to `.env` and fill:
   ```
   VITE_SUPABASE_URL=https://YOUR_PROJECT.supabase.co
   VITE_SUPABASE_ANON_KEY=YOUR_PUBLISHABLE_OR_ANON_KEY
   ```
7. Run `npm install` then `npm run dev`.

## Create teams and the host account

The secure signup trigger creates captain profiles only. To bootstrap the host:

1. Before any captain signup, create five teams in SQL Editor. Example (change names, captains and purse):
   ```
   insert into public.teams(name,captain_name,purse,initial_purse) values
   ('Team 1','Captain 1',50000,50000),
   ('Team 2','Captain 2',50000,50000),
   ('Team 3','Captain 3',50000,50000),
   ('Team 4','Captain 4',50000,50000),
   ('Team 5','Captain 5',50000,50000);
   ```
2. Open the website and use Create an account. Temporarily select Team 1, and register the host's own email/name/password. Confirm the email if required, then sign in once so the account is established.
3. In Supabase SQL Editor, promote that account (replace email):
   ```
   update public.profiles
   set role='host', team_id=null
   where id=(select id from auth.users where email='HOST_EMAIL');
   ```
4. Sign out and sign back in as host. Team 1 is now free for its actual captain. The host can manage all five teams from the website.

Do not set `app_role=host` in client metadata. Public signup is captain-only; the database trigger intentionally ignores role metadata.

## Captain accounts

Create teams first. Each captain opens the site, chooses their team, enters their name/email/password, and registers. One captain per team is enforced by the unique `profiles.team_id` constraint. If email confirmation is enabled, they must confirm before signing in.

## RealtIme and logos

The SQL enables the Realtime publication for teams, players, bids, auction state and sales. Team-logo bucket and policies are also created by the SQL. Host or the captain assigned to a team can upload that team's logo.

## Auction rules

- Captains can bid only for their own team.
- Database RPC validates auction status, increasing bids, remaining purse and 9-player squad cap.
- Host closes a lot; sale and purse deduction happen in one database transaction.
- Host can mark a player unsold and undo the latest sale.

## Deploy

Push the project to GitHub, import it into Vercel, set the same two `VITE_SUPABASE_*` environment variables in Vercel, then deploy. Add the Vercel domain to Supabase Authentication > URL Configuration (Site URL / Redirect URLs).

## Important

- This ZIP is source code, not a hosted site. Supabase setup and deployment are required.
- The SQL is intended for a new, empty Supabase project and should be run once. If you already ran an older schema, do not rerun blindly; apply a reviewed migration.
- Test with dummy accounts and players before the real event. Keep the host login private.


## Season 2 feature upgrade (existing deployment)

For an existing Supabase database, do **not** rerun `supabase/schema.sql`.
Run `supabase/ppl_season2_feature_upgrade.sql` once in Supabase Dashboard → SQL Editor.
This migration adds the secure auction rules, one-host constraint, automatic random
nomination/recycling, player deletion, and archived restart. It preserves existing
teams, players, profiles, and logo storage.

For a brand-new Supabase project, first run `supabase/schema.sql`, then run the
feature-upgrade migration above.

### Updated auction behaviour

- Exactly 5 teams and 45 registered players are required to start.
- The database randomly chooses each player. The host has no manual player picker.
- After a lot closes, the next player is drawn automatically. Unsold players are
  recycled after the currently available pool is exhausted; the auction continues
  until all 45 players are sold.
- Captain bid buttons offer +₹1,000, +₹2,000, and +₹5,000 over the current bid.
  The database rejects other increments and prevents the same team bidding twice
  in a row.
- A host can delete only an available/unsold player with no bid or sale history.
- Restart archives a JSON snapshot of the current run, resets all players and
  team purses, and starts a fresh run. Teams, player registrations, accounts and
  logos are retained.
- Captain self-registration always creates a captain profile. A unique database
  index permits only one host profile; host promotion remains an administrator
  action in Supabase SQL Editor.


### Deploy this upgrade to your current Vercel site

1. Download/keep a backup of the current GitHub repository and Supabase database.
2. In the **existing Supabase project**, open SQL Editor and run
   `supabase/ppl_season2_feature_upgrade.sql` once. Do not run the original schema
   again on a database that already contains your auction data.
3. Replace the source files in the **same GitHub repository** with the contents of
   this updated package. Keep the repository's existing Vercel project connected.
4. Commit and push the changes. Vercel should automatically build and deploy the
   updated site. If auto-deploy is disabled, use Deployments → Redeploy in the
   existing Vercel project.
5. Keep the existing `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY` environment
   variables unchanged. No new Vercel environment variables are required.
6. Test with a spare/dummy auction run before the real event.

The SQL migration must be applied before the new frontend is deployed, because the
new frontend calls the new database RPC functions. The migration does not create a
new Supabase project or change the existing login credentials.
