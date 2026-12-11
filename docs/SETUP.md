# Plonkle: going live with accounts and groups

You need two files: `index.html` (the game) and `plonkle-supabase-setup.sql` (the database). Until you finish step 5, the game runs in demo mode with sample friends, and data stays on the phone.

## 1. Create a Supabase project
Sign up at supabase.com and create a new project. Pick the London region if offered. The free plan is enough to start.

## 2. Set up the database
Go to **SQL Editor**, paste in all of `plonkle-supabase-setup.sql`, and press **Run**. It's safe to run again later.

## 3. Email sign-in codes
1. Go to **Authentication > Sign In / Providers** and check that Email is on.
2. Go to **Authentication > Emails > Templates**. In both **Magic Link** and **Confirm signup**, add this line so people get a 6-digit code:
   `<h2>Your Plonkle code: {{ .Token }}</h2>`
   The game asks for the code. That works better than links on phones, especially when Plonkle is saved to the home screen.

## 4. Your website address
In **Authentication > URL Configuration**, set **Site URL** to `https://plonkle.app`. Under **Redirect URLs**, add `https://plonkle.app` and `https://www.plonkle.app`.

## 5. Connect the game
In **Project Settings > API**, copy the **Project URL** and the **anon** (or **publishable**) key. Open `index.html` in a text editor and paste them into the `CONFIG` block near the bottom:

```js
SUPABASE_URL:'https://xxxx.supabase.co',
SUPABASE_ANON_KEY:'your-key',
```

The anon key is meant to be public. The database only lets people do what the functions allow.

Upload `index.html` to the root of plonkle.app. It must be served over **https**.

## 6. Before you invite lots of people
Supabase's built-in email only sends a few messages an hour. Under **Authentication > Emails > SMTP Settings**, connect an email service (e.g. Resend or Postmark, both have free tiers) so sign-in codes always arrive.

## 7. Sign in with Apple (optional)
This needs an Apple Developer Program membership (£79/year).
1. In Apple's developer site, create a **Services ID** and a **Sign in with Apple key**.
2. In Supabase, go to **Authentication > Sign In / Providers > Apple** and enter them. Supabase's Apple guide walks through each field.
3. In `index.html`, set `APPLE_SIGN_IN:true`. The "Continue with Apple" button then appears.

## How it works
- **Daily game:** 3 tries a day, with fresh random letters each try. Starting a try uses it up, even if you quit. The day resets at midnight UK time.
- **Group boards:** **Today** shows each player's best of 3 tries. **All time** shows each player's best score in any game.
- **Joining groups:** any member can invite people by username. The invited person sees the invite under Groups and taps Join. The **Share invite link** button lets anyone with the link join, including friends who haven't signed up yet. They sign up first, then land in the group.
- **Group owners:** can remove players or delete the group. If the owner leaves, the longest-standing member takes over.
- **Limits:** up to 50 players per group, and each player can be in up to 20 groups.
- **Scores:** the phone reports each score. That's fine for friends, but someone technical could fake one.
