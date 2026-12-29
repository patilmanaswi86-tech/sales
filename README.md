# Order Desk on Supabase
1. Supabase > SQL Editor: paste all of schema.sql and Run (once, on a project without these table names).
2. Authentication > Users > Add user: your email, a strong password, tick Auto Confirm.
3. SQL Editor (use your email):
   update profiles set role='admin',active=true where id=(select id from auth.users where email='you@example.com');
4. Authentication > Sign In / Providers: turn off "Allow new users to sign up".
5. Upload index.html and config.js to any static host (Netlify, Vercel, GitHub Pages).
   Local test: `python -m http.server 3000`, then open http://localhost:3000
6. Salesmen: add them as in step 2, then activate them in the app's Salesmen tab.

Not included: returns, credit notes, discounts, partial delivery, PDF invoices, offline mode, editing orders.
Screens show the latest 200 orders and 100 payments. Outstanding = opening + delivered orders - payments.
