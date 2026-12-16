# Spamly Wars: handover note

Read this first in any new chat about the orb game. It describes how things are now. Last updated 16 Dec 2026 (Play Store prep).

## 1. What this is

Spamly Wars (the repo is still called `orb-game`) is Terry's family phone game, played in the spirit of The Game. Your pot of gold fills while you're away. Cashing in wipes everyone else's pot. A ball dropped through a Peggle-style board picks the next victim. The README has the rules.

- The family all use Android phones. They already have the APK installed, and a day-long family test ended on 30 Nov 2026.
- **Goal:** publish on the Google Play Store. For that release, Terry wants preset avatars made from playing cards to replace selfies. This repo now has that card art.
- Terry uses the **free Gemini plan** for images and won't pay for subscriptions. When he says "the art director", he means his Gemini prompt passes.
- Claude can drive Terry's Nothing phone through Phone Bridge (repo T-339/phone-bridge). That includes running Gemini on it.

## 2. Where everything lives

| What | Where |
|---|---|
| The game (one page plus service worker) | `web/index.html`, `web/sw.js` |
| Game sprites (128 px) | `web/sprites/` (`icon_*`, `neon_*`, `fx_*`, `coin*`) |
| Backend rules | `supabase/` (see README) |
| Android app (a Trusted Web Activity around the live site) | `android/` |
| Live game | https://t-339.github.io/orb-game/ |
| Android download | https://github.com/T-339/orb-game/releases/download/apk/SpamlyWars.apk |
| Google Play app bundle (upload this in Play Console) | https://github.com/T-339/orb-game/releases/download/apk/SpamlyWars.aab |
| Privacy policy (for the Play listing) | https://t-339.github.io/orb-game/privacy.html (`web/privacy.html`) |
| **Card deck, avatars, Joker, hi-res icons** | **`art/cards/`** (see below) |

Secrets: only the repository secret `SUPABASE_ACCESS_TOKEN`. It is used by `deploy.yml`, and its value is never written down here.

### `art/cards/` in detail

- `deck.py`: builds the whole deck, the avatars and the previews into `out/`. Git ignores `out/`.
- `extract_icons.py`: cuts the Gemini icon sheets in `hires_src/` into the transparent icons in `hires/`.
- `king_master_half_full.png`, `queen_…`, `jack_…`: the three court-figure masters, each the top half of a card.
- `hires_src/`: the original Gemini icon sheets (`sheet1.jpg`, `sheet2.jpg`, `shield.jpg`, `sword.jpg`).
- `hires/`: the 18 full-size icons (about 210–900 px), including the new `icon_sword.png`. They are much sharper than the 128 px sprites the game uses now.
- `sources/`: the untouched Gemini full cards for King, Queen and Jack, plus two more:
  - `jack_full_fixed.png`, the Jack with a stray staff painted out (his master half comes from this)
  - `joker_gemini.jpg`
- `joker/`:
  - `joker_badge_256.png` and `joker_badge_128.png`: round, transparent badges
  - `joker_face_128.jpg`: a square 128 px JPEG in the same format the game stores face photos in
  - `avatar_joker.png`: a 512 px avatar tile
  - `joker_full.jpg`: the full picture
- `avatars_128/`: all 72 card avatars plus the Joker at 128 px, ready for the game. The names are `avatar_<rank>_<suit>.png`, for example `avatar_Q_sword.png`.
- `previews/`: sheets to look at.
  - `deck_kings.jpg`, `deck_queens.jpg`, `deck_jacks.jpg`, `deck_aces.jpg`
  - `avatars_lobby_96px.png`
  - `joker_drop_zone.png`, showing the Joker at the real 60 px size in the coral backfire ring
  - `upright_pips.png`
- `fonts/`: the Bitter font for the Ace letters, under the Open Font Licence (`fonts/OFL.txt`).

Terry also has the full built set as "Spamly Wars cards.zip" (86 MB). It was sent in the Moneyme chat on 4 Dec. The full-size cards aren't committed because `deck.py` rebuilds them identically.

## 3. How to build, deploy and install

**The game**
- Every push to `main` runs `deploy.yml`. It sets up Supabase and republishes `web/` to GitHub Pages. That is the live game the family plays, so only push when Terry asks.
- The Android app loads the live site, so game changes never need a new APK. `apk.yml` only runs when something under `android/` changes.

**The cards**
```
cd art/cards
pip install pillow numpy scipy     # scipy is only needed for extract_icons.py
python3 deck.py                    # all 18 suits, about 30 seconds, into out/
python3 deck.py sword heart        # just some suits
python3 extract_icons.py           # only after changing hires_src/
```
Output in `out/`:
- `K_`, `Q_`, `J_` and `A_<suit>.png`: cards at 664×1020
- `avatar_<rank>_<suit>.png`: avatars at 512 px
- `preview_*`: the card on plum with its neon glow

**Adding a new court figure in Gemini**
1. Start a new Gemini chat and attach the King card as a style reference.
2. Ask for a full, traditional double-ended card in the same layout.
3. Make any edits in that same chat.
4. Gemini returns 848×1264. Cut the top half with `crop((92,122,756,632))`, save it as `<name>_master_half_full.png`, and add it to `COURT` in `deck.py`.
5. Pips, colours and the rank letter are all done in code, so don't worry about the ones Gemini draws.

**Adding a new suit icon**
1. Get Gemini to draw the icon on pure black, referencing the existing icons (the sword was referenced from the shield).
2. Save it to `hires_src/` and add it to `SHEETS` in `extract_icons.py`.
3. If solid parts come out see-through, lower its `SOLID` threshold. The sword needed 0.12.
4. Run the script, then add a line to `SUITS` in `deck.py`:
   - `upright=True` if the symbol has a clear "up"
   - `pipscale` if it's thin and looks small (the sword uses 1.3)
   - colours: `hue`, `sat`, `val`, `ink` and `bright`

**Gemini on the phone (lessons learned)**
- Tap "Send". Enter only adds a new line.
- An image is finished when "Share image" appears in the viewer.
- Phone Bridge can't pull files off the phone, so Terry downloads the image and attaches it in the chat.
- Attaching a photo: Add attachments → Photos → tap it by its description → Done.
- The free plan sometimes hangs on "Creating your image" or says "Gemini isn't available". Stop and try later; don't keep retrying.
- If Gemini won't come to the front, Terry's Essential Key chat button may be active.
- Small fixes, such as painting something out, are often quicker in code than asking Gemini again.

## 4. What works

**Deck:** 18 suits × King, Queen, Jack and Ace = 72 cards in one consistent style. The style is cream cards, a plum and gold frame, and light neon linework.
- Suits: heart, clover, cherry, seven, grapes, lemon, orange, melon, coin, crown, diamond, BAR, blue BAR, bell, horseshoe, shield, **sword** (new: gunmetal silver, so it doesn't clash with the bluer shield) and star.
- Every pip is one of the game's own icons, in that suit's colour. Terry asked for this as a mark of consideration.
- Each court figure comes from one Gemini master. Code swaps the hot-pink parts to the suit colour, inks the rank letter and mirrors the top half to make the bottom.
- Aces are drawn entirely in code: a sunburst, gold rings and a big icon.
- **Upright pips:** symbols with a clear "up" stay upright in the bottom half: seven, BAR, blue BAR, horseshoe, crown, bell, cherry, grapes, shield and sword. The others turn upside down like a real deck.

**Avatars:** close-up rounded squares (head, crown and big pip, or the Ace's icon) with the suit's neon edge. They were checked at lobby size (96 px).

**Joker:** one design, a jolly laughing jester head on plum. It's for the **backfire** lane of the Peggle board, the slot where you land on yourself. Terry chose this first version over a more sinister retry. It reads clearly at the game's 60 px face size.

**How the game draws faces today** (useful when wiring the art in):
- `drawFace(i, x, y, r, wince)` in `web/index.html` draws faces in a circle clip, with `r = min(B.lw/2 - 10, 30)`, so 60 px at most.
- Photos are 128 px JPEG data URLs in `localStorage` under `orbPhotos`.
- The backfire lane is `who === 0`, labelled "YOU (BACKFIRE)", with the coral `#ff6b57` ring.
- The avatars are rounded squares, so a circle clip will cut off their neon corners. Either draw them without the clip or accept that.

## 5. Known limitations and open issues

- **In the game since 4 Dec:** card avatars (picked in the lobby, unique per game, `web/avatars/`), the Joker in the backfire lane and inside the title-screen orb (`web/sprites/joker.png`), and the sword icon (`web/sprites/icon_sword.png`).
- The game still uses the 128 px `web/sprites/icon_*`. The sharper `hires/` versions haven't been swapped in, and there's no sword sprite in the game.
- Small art nits Terry has seen and accepted for now:
  - BAR corner pips are a little small.
  - The 7 has a dark red rim.
  - The sword is glossy steel rather than a neon tube, with a fairly short blade and a tiny dark sparkle speck by the crossguard.
  - Up close there's a faint pink tint where the Jack's staff was painted out.
  - The Joker is three-quarter view rather than strict profile.
- Before the Play Store release, check that Gemini's terms allow commercial use of the images. They were made on the free plan.

## 6. Plans and reminders

- **Google Play (16 Dec 2026):** the app now targets Android 16 (API 36, AGP 8.10.1, Gradle 8.11.1) and `apk.yml` also builds `SpamlyWars.aab`, signed with the same key as the family APK (it acts as the Play upload key). After Play App Signing is set up, add Google's app-signing SHA-256 to https://t-339.github.io/.well-known/assetlinks.json (repo T-339/T-339.github.io), or the Play version shows a browser bar. Play installs and sideloaded installs have different signatures, so the family uninstalls the APK and installs from Play. Keep `web/privacy.html` accurate if data collection changes.
- **No selfies (decided 16 Dec 2026):** the photo option, cropper and photo storage are gone; faces are card avatars (or an initial). `deploy.yml` empties and deletes the old `photos` bucket (a no-op once it's gone) and `02_platform.sql` clears `players.photo_path`. The test lab (`?lab`) already has bot players, a useful start for the planned 5-minute practice round. Release plan and earning: project note `claude/spamly-wars-knowledge.md` in the Moneyme project.

- **Sword mechanic (built 4 Dec):** tap three of your own avatar's suit in a row to earn a sword (one at a time). If you're caught while holding it, it parries: half the pot is still lost, the other half is banked, there's no ball game, and you go straight to a backfire Peggle board (your own Joker lane on it). Players can share a suit but not a card. Tuning is left until it's been played.
- **Sword choice:** he was offered a neon-tube version or a longer, slimmer blade and hasn't chosen.
- Wire the art in when he says so:
  - the Joker in the backfire slot
  - card avatars in the lobby in place of selfies
  - the sharper icons in `web/sprites`
- Play Store decisions so far:
  - Weighing dropping selfies for preset card avatars.
  - Prizes, if kept, must be typed by the players themselves. No canned prizes.

**Decisions (dated)**
- Before Dec 2026: Terry rejected a cartoon King. The avatars must look like real cards, following the traditional suit and court rules, but in the app's style.
- 4 Dec 2026:
  - One Gemini master per court figure, with suits and colours done in code for consistency.
  - Suits expanded to every game icon, breaking from tradition on purpose.
  - Symbols with a clear "up" stay upright.
  - Joker: one design only, the jolly one.
  - The sword suit is gunmetal and was referenced from the shield.

## 7. Rules

- Ask Terry before any decision that could affect his life. On the phone, ask before sending messages, buying anything, deleting data or changing security settings. Never type passwords.
- Commit or push only when Terry asks. Pushing to `main` redeploys the live game.
- Put files in place yourself. Terry loses track of where things are, so don't hand him steps to do.
- Free tools only: Gemini's free plan, no paid subscriptions.
- Use British English and plain wording, and be honest about effort. He runs this alongside a full-time job.
