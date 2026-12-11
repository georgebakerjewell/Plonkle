# Plonkle

Falling-letter word game for phones. Live at https://plonkle.app

- `index.html`: the game, deployed by Netlify as-is.
- `src/plonkle.src.html`: source. Edit this, then run `python3 build.py` to rebuild `index.html` (inlines `src/words.json`).
- `supabase/setup.sql`: database setup for accounts, groups and leaderboards.
- `docs/SETUP.md`: Supabase setup steps.
