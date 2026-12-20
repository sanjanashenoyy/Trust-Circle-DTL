# Trust Circle

Trust Circle is a community-scoped sharing app for rides, food orders and grocery orders. The frontend is HTML/CSS/JavaScript; Supabase provides passwordless email authentication, PostgreSQL persistence, database-enforced access policies and realtime refreshes.

## What works

- Passwordless email sign-in
- Persistent user profiles and community membership
- Explore communities and join open or request-approval communities
- Community admins approve or decline membership requests
- Organisers can edit and cancel rides and group orders
- Create, search, join/request, withdraw from and manage rides and group orders
- Organizer approval/decline of participation requests
- Database-side capacity checks and participant counts
- In-app notifications for requests, decisions, listing edits/cancellations, confirmations and ratings
- One-to-one chat between an organiser and each approved ride/order participant
- Optional phone-number exchange in chat, revealed only after both people consent
- Mutual activity confirmation and one private 1–5 star rating per person/activity pair
- Community-visible average star summaries based on confirmed shared activities
- Public app reviews with first-name display only after an explicit publish choice
- Listing reports with a restricted platform-admin review screen
- Optional Circle Her self-attestation preference, enforced for restricted listings
- Responsive dashboard, rides, orders, activity and privacy screens

The RVCE community is publicly discoverable and open to signed-in users; ride and order details remain visible only to active community members. New communities can choose open or admin-approved membership. Co-admin promotion is not enabled. Payments, live GPS, identity verification, invitation workflows, appeals, audit trails and account suspension are not implemented. Chat is limited to the organiser and an approved participant for a specific activity; contact numbers stay private unless both agree to exchange them. Public app reviews are separate from private peer ratings and require explicit consent to display the review and first name. Platform admins can review and resolve reports. Circle Her is an opt-in preference, not verified eligibility and not a safety guarantee. Ratings are peer feedback, not identity verification or a safety guarantee. Do not collect sensitive documents for Circle Her.

## Set up Supabase

1. Create a project at [supabase.com](https://supabase.com) and wait for its database to finish provisioning.
2. In the Supabase project, open **SQL Editor > New query**.
3. Paste all of [`supabase/schema.sql`](./supabase/schema.sql) and run it once. It creates the base tables, functions, RLS policies and the open `RV Community` seed.
4. Open another SQL Editor query, paste [`supabase/community_trust_upgrade.sql`](./supabase/community_trust_upgrade.sql), and run it once. It makes RVCE discoverable/open, adds community creation/join choices, listing edits and peer-confirmed ratings.
5. Run [`supabase/chat_and_public_feedback.sql`](./supabase/chat_and_public_feedback.sql) as a third query. It adds approved-participant chat, mutual phone sharing, and public app feedback. If your project already ran the earlier schema and community upgrade, run this new migration only; it preserves existing listings and accounts.
6. Open **Project Settings > API**. Copy the Project URL and the **anon/public** key (never put a `service_role` key in browser code).
7. Edit [`config.js`](./config.js):

   ```js
   window.TRUST_CIRCLE_CONFIG = {
     supabaseUrl: "https://YOUR_PROJECT_ID.supabase.co",
     supabaseAnonKey: "YOUR_SUPABASE_PUBLIC_ANON_KEY"
   };
   ```

8. In Supabase, open **Authentication > URL Configuration**:
   - Add your local app URL to **Redirect URLs**, for example `http://127.0.0.1:5500/**`.
   - Set the **Site URL** to the local URL for development.
9. Configure a custom email provider under **Authentication > SMTP Settings** for reliable sign-in links. Supabase's built-in email service has restrictive sending limits and may only deliver to project-authorized addresses. If you see **Email rate limit exceeded**, wait for the cooldown and configure SMTP under your provider's sending limits before retrying; repeatedly requesting links can extend the wait.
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
4. Request an email sign-in link.
5. Choose **Explore communities** and join the open `RVCE`/`RV Community`, or create a community with open membership or admin approval.
6. An organiser's approval unlocks a private one-to-one activity chat. Phone numbers are shared only after both people save a number and consent. To leave an app review, use **Review Trust Circle** on the overview page; the review stays private unless you opt in to publishing it with your first name.

The app requires an internet connection for Supabase and the Supabase JS CDN. Do not use `file://`; use a local HTTP server.

## Deploy

This is a static frontend and can be deployed to GitHub Pages, Netlify, Vercel or another static host.

1. Deploy the repository's static files.
2. Update the Supabase **Site URL** and add the deployed domain/path under **Redirect URLs**.
3. Configure SMTP for sign-in email delivery and add the deployed URL to the Supabase redirect allowlist.
4. Put the Supabase Project URL and public anon key in `config.js`.
5. Test email sign-in, community discovery, editing, joining, approved-activity chat, mutual contact exchange and completion confirmation with two separate accounts. Submit an app review and verify the public display consent. Notifications are in-app only: click the bell in the top bar. The unread count appears on the bell; clicking a notification marks it read. Email/push notifications are not configured.

The public anon key is intended for browser use; security depends on the RLS policies and database functions in the schema. Never expose a Supabase `service_role` key.

## Resetting development data

Use the Supabase SQL Editor to remove test rows, or create a fresh Supabase project. Clearing browser `localStorage` does not delete database records.
