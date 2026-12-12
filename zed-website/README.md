# ZED Website

Official website for **ZED**, a personal AI assistant that works on your Windows computer.

This repository contains the static website (HTML, CSS, JavaScript) and the Supabase backend (database setup, upgrade scripts and Edge Functions) that powers accounts, plans, the free "Try ZED" chat, partner deals and downloads.

## What is in here

| Path | What it is |
| --- | --- |
| `*.html` | Website pages (home, features, pricing, try, help, partners, admin, and more) |
| `assets/` | Images, CSS, favicon and the ZED user guide PDF |
| `js/site-config.js` | The only file you edit to connect your own Supabase project |
| `supabase/` | SQL setup and upgrade scripts, plus the `zed-ai` and `zed-try` Edge Functions |
| `netlify.toml` | Netlify settings (admin pages are hidden from search engines) |
| `SETUP-GUIDE.md` | Step-by-step setup |
| `UPDATE-V12.txt` | What changed in v12 and how to deploy it |

## Quick start

1. Read `SETUP-GUIDE.md` and follow steps 1 to 9.
2. Put your Supabase **Project URL** and **anon public** key in `js/site-config.js`.
3. Run the SQL files in `supabase/` in the Supabase SQL Editor, in the order listed in the guide.
4. Deploy the Edge Functions in `supabase/functions/`.
5. Deploy the site with Netlify (drag the folder to app.netlify.com/drop, or connect this repository).

## Security

- Never put the Supabase `service_role` key in this repository. Only the **anon public** key belongs in `js/site-config.js`.
- AI provider keys are added inside the admin panel and stored in Supabase, not in the code.
- Do not commit `.env` files or any file containing a real key.

## Downloads

The Windows installer is not stored in this repository. Upload it to GitHub Releases (or another direct-link host), then paste the direct link in **Admin > Settings > download_url**.

## License

All rights reserved by the ZED project. Add a license file before accepting outside contributions.
