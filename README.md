# Trust Circle

Trust Circle is a community-scoped sharing app for rides, food orders and grocery orders. The frontend is HTML/CSS/JavaScript; Supabase provides Google/passwordless email authentication, PostgreSQL persistence, database-enforced access policies and realtime refreshes.

## What works

- Google OAuth and passwordless email sign-in
- Persistent user profiles and community membership
- Explore communities and join open or request-approval communities
- Community admins approve or decline membership requests
- Organisers can edit and cancel rides and group orders
- Create, search, join/request, withdraw from and manage rides and group orders
- Organizer approval/decline of participation requests
- Database-side capacity checks and participant counts
- In-app notifications for requests, decisions, listing edits/cancellations, confirmations and ratings
- Mutual activity confirmation and one private 1–5 star rating per person/activity pair
- Community-visible average star summaries based on confirmed shared activities
- Listing reports with a restricted platform-admin review screen
- Optional Circle Her self-attestation preference, enforced for restricted listings
- Responsive dashboard, rides, orders, activity and privacy screens

The RVCE community is publicly discoverable and open to signed-in users; ride and order details remain visible only to active community members. New communities can choose open or admin-approved membership. Co-admin promotion is not enabled. Payments, chat, live GPS, identity verification, invitation workflows, appeals, audit trails and account suspension are not implemented. Platform admins can review and resolve reports. Circle Her is an opt-in preference, not verified eligibility and not a safety guarantee. Ratings are peer feedback, not identity verification or a safety guarantee. Do not collect sensitive documents for Circle Her.

## Set up Supabase

1. Create a project at [supabase.com](https://supabase.com) and wait for its database to finish provisioning.
2. In the Supabase project, open **SQL Editor > New query**.
3. Paste all of [`supabase/schema.sql`](./supabase/schema.sql) and run it once. It creates the base tables, functions, RLS policies and the open `RV Community` seed.
4. Open a second SQL Editor query, paste [`supabase/community_trust_upgrade.sql`](./supabase/community_trust_upgrade.sql), and run it once. It makes RVCE discoverable/open, adds community creation/join choices, listing edits and peer-confirmed ratings. For an existing project that already ran `schema.sql`, run this upgrade script only; it preserves existing listings and accounts.
5. Open **Project Settings > API**. Copy the Project URL and the **anon/public** key (never put a `service_role` key in browser code).
6. Edit [`config.js`](./config.js):

   ```js
   window.TRUST_CIRCLE_CONFIG = {
     supabaseUrl: "https://YOUR_PROJECT_ID.supabase.co",
     supabaseAnonKey: "YOUR_SUPABASE_PUBLIC_ANON_KEY"
   };
   ```

7. In Supabase, open **Authentication > URL Configuration**:
   - Add your local app URL to **Redirect URLs**, for example `http://127.0.0.1:5500/**`.
   - Set the **Site URL** to the local URL for development.
8. For Google sign-in, enable the Google provider under **Authentication > Providers > Google**. Configure OAuth client credentials in Google Cloud, and add the Supabase callback URL shown by the provider setup to the Google OAuth client's authorized redirect URIs.
9. For email sign-in, configure an email provider under **Authentication > SMTP Settings** for reliable delivery. The built-in test email service may only deliver to project-authorized addresses.
10. After signing in once with the account you want to use as platform admin, run this in the SQL Editor (replace the email):

   ```sql
   insert into public.platform_admins(user_id)
   select id from auth.users where email = 'admin@example.com'
   on conflict (user_id) do nothing;
   ```

   This is the only supported way to assign the platform-admin role. The app does not expose role assignment to users.

## Run locally

1. Open this folder in VS Code.
2. Install the **Live Server** extension if needed.
3. Right-click `index.html` and choose **Open with Live Server**.
4. Sign in with Google or request an email sign-in link.
5. Choose **Explore communities** and join the open `RVCE`/`RV Community`, or create a community with open membership or admin approval.

The app requires an internet connection for Supabase and the Supabase JS CDN. Do not use `file://`; use a local HTTP server.

## Deploy

This is a static frontend and can be deployed to GitHub Pages, Netlify, Vercel or another static host.

1. Deploy the repository's static files.
2. Update the Supabase **Site URL** and add the deployed domain/path under **Redirect URLs**.
3. Configure the Google OAuth client with the deployed Supabase callback URL.
4. Put the Supabase Project URL and public anon key in `config.js`.
5. Test sign-in, community discovery, editing, joining, mutual completion confirmation and ratings with two separate accounts. Notifications are in-app only: click the bell in the top bar. The unread count appears on the bell; clicking a notification marks it read. Email/push notifications are not configured.

The public anon key is intended for browser use; security depends on the RLS policies and database functions in the schema. Never expose a Supabase `service_role` key.

## Resetting development data

Use the Supabase SQL Editor to remove test rows, or create a fresh Supabase project. Clearing browser `localStorage` does not delete database records.
