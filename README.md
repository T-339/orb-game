# Orb

A family phone game in the spirit of The Game: you're winning while you forget it exists.

- **Your pot** fills with gold while you're away. Opening the app is safe.
- **Cash in** banks your pot and blows everyone else's away ("You lost the game").
- If a ball was waiting for you, you're **caught**: half your pot goes, you play the ball puzzle, and the family hears "[you] has lost the game".
- Solve the ball, load your barrel with a modifier, and drop it through the board to pick the next victim.

Play it at **https://t-339.github.io/orb-game/** and add it to your home screen.

## How it's built

- `web/` is the app: a single-page game plus a service worker for notifications. It runs as an offline practice prototype when `config.js` is empty.
- `supabase/01_schema.sql` holds the game rules on the server: scores, hidden nominations, the secret lock, stuck balls, wild orbs, the mercy rule and the hidden catch-up rules.
- `supabase/02_platform.sql` sets up photo storage, live events and the once-a-minute timers.
- `supabase/functions/push` sends the push notifications, holding them during quiet hours.
- `.github/workflows/deploy.yml` runs on every push to `main`. It sets up the Supabase project (using the `SUPABASE_ACCESS_TOKEN` repository secret), deploys the push function and publishes `web/` to GitHub Pages.
