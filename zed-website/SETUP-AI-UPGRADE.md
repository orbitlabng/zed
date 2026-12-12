# ZED upgrade: AI keys, daily credits, custom ZED requests, reviews

1. SQL: Supabase > SQL Editor > New query. Paste all of `supabase/upgrade-ai-credits.sql` > Run.
2. Edge Function: Supabase > Edge Functions > Deploy a new function > "Via Editor".
   Name it exactly `zed-ai`. Delete the sample code, paste all of `supabase/zed-ai-edge-function.ts`.
   Turn OFF "Verify JWT" (the code checks the customer itself). Click Deploy.
3. Website: Netlify > your site > Deploys > drag the new unzipped folder onto the deploy box (same site, same address).
4. Admin > AI keys: paste your Gemini keys (one per line). Basic pool is for Basic customers, Pro pool for Pro and above.
5. Admin > Settings: set daily credits per tier and the allowed Gemini model names. Defaults: basic 100, pro 400, plus 1000, pro_plus 3000.
6. Test: sign in on the website. On your account page use "Try ZED AI". It should answer and show credits left.
7. Give a customer a tier: Admin > Customers > Manage > Change plan tier.
8. Custom ZED: customers send requests; see them in Admin > Requests, paste the https:// download link, set status Delivered. They see it on their account page.
9. Reviews: Admin > Reviews > Show on website. Only those you switch on appear on the home page.

The desktop ZED app must send its AI calls to `https://YOUR-PROJECT.supabase.co/functions/v1/zed-ai` with the customer's login token. That app change is not part of this upgrade.
