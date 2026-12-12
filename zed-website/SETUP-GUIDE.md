# ZED website: setup guide (Supabase + Netlify)

## 1. Create the database tables
1. Open your Supabase project > **SQL Editor** > **New query**.
2. Open `supabase/setup.sql` from this folder, copy everything, paste it, click **Run**. It should say "Success".

## 2. Make sign-up work
1. Supabase > **Authentication** > **Providers** > **Email**.
2. Turn **Confirm email** OFF. (If it is on, Supabase's free email sender allows only a few emails an hour and sign-ups will fail.)
3. Click Save.

## 3. Paste your URL and key
1. Supabase > **Project Settings** > **API**.
2. Copy **Project URL** and the **anon public** key. Never use the `service_role` key.
3. Open `js/site-config.js` and replace `https://YOUR-PROJECT.supabase.co` and `PASTE-YOUR-ANON-KEY-HERE`. Save.

## 4. Host on Netlify
Go to app.netlify.com/drop and drag this whole folder in. Your site is live. Copy its address (for example `https://zed-site.netlify.app`).

## 5. Tell Supabase your site address
Supabase > **Authentication** > **URL Configuration**: set **Site URL** to your Netlify address and add the same address under **Redirect URLs**. Save. (Needed for password-reset emails.)

## 6. Create your own account
Open your site > **Get ZED** > sign up with the email you want as owner.

## 7. Make that account the owner
Supabase > **SQL Editor** > New query. Replace the email and Run:

    insert into public.admins(user_id) select id from auth.users where email = 'YOU@EXAMPLE.COM';

## 8. Open the admin panel
Go to `your-site-address/admin`. Sign in with the same email and password.

## 9. First settings (Admin > Settings)
- Founder email, standard price, and the **installer download link**.
  Upload your ZED installer (the .zip or .exe) to GitHub Releases, Google Drive or Dropbox and paste the **direct** download link.
- Restricted plan description (what restricted friends can use).
- Keep **Subscription enforcement** on.

## Giving friends free or restricted use
Admin > Customers > search the friend > Manage > **Free access** (permanent, some days, or until a date) or **Restricted plan**. Or Admin > Codes: create a free-access code and send it to them. They redeem it on their account page and are activated automatically.

## Activating a paying customer
The customer pays you directly, emails proof, and submits a request on their account page. You check the money yourself, then Admin > **Payments** > Approve. Or Customers > Manage > Activate 30 days.

## If you lose your laptop
Sign in on any device and use **Forgot password**. If you lose access to your email too, in Supabase > SQL Editor you can add a new owner with step 7 using another account's email. Keep a regular backup from Admin > Backup.

## What this does and does not do
- Done: sign-up, login, account page with ZED ID, download gate, manual payment approval, token/code redemption with automatic activation, prices (global and per person), enforcement and maintenance switches, referrals, announcements on the account page, release records with roll-back, audit log, backup file.
- Not included: sending email (copy the group's addresses into your mail app), automatic bank/crypto payment detection (needs a payment provider), digitally signing update files (record the SHA-256 instead), and the desktop ZED app itself reading the plan: the app must be updated to check the customer's plan and status from Supabase before the restricted or enforcement rules apply inside the app.
