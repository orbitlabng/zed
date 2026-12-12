# ZED upgrade 2: payments

1. Supabase > SQL Editor > New query. Paste all of `supabase/upgrade-payments.sql` > Run. (It also creates a private "proofs" storage bucket.)
2. Netlify > your site > Deploys > drag the new unzipped folder onto the deploy box.
3. Admin > Settings: fill in
   - Bank account details (bank, account number, account name) and your crypto wallet + network.
   - Dollar to Naira rate (the Naira price shown to customers = price x rate, rounded). Update it when the rate changes.
   - Auto-activate: leave OFF at first.
4. Test: with a second account, open the account page. You see "$X or N" and your details. Pay form: pick currency, upload a screenshot, submit.
5. Admin > Payments: click View to open the screenshot, then Approve (choose days) or Reject.

Auto-activate (Settings): when ON, a payment activates immediately if the amount equals the exact price, a screenshot is attached, the reference was never used before, and the customer is not already active for more than 3 days. Underpayments and overpayments always wait for your approval. Auto-activated payments are marked "(auto)" and counted separately in Overview.
