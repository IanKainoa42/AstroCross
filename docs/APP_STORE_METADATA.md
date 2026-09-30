# AstroCross — App Store Metadata

Copy-paste ready for App Store Connect.

---

## App Name (30 chars max)
```
AstroCross
```

## Subtitle (30 chars max)
```
Zero-G arcade racer
```

## Promotional Text (170 chars)
```
No gravity. No grip. Fly short fat circuits, beat best-lap times, and race friends on Game Center.
```

## Description (4000 chars max)

```
Zero gravity. No grip. Pure line and pass.

AstroCross is an arcade racer where your ship is a velocity vector — thrust and torque only. Drift, bank, and slingshot around short, fat circuits built for racing, not sightseeing.

RACE THE FIELD
Solo against bots or jump into Game Center Quick Match and invites. Warm up while you wait, then take the grid.

CHASE BEST LAPS
Every track has a best-lap leaderboard (elapsed time to the hundredth). Race Wins tracks how many you’ve taken all time.

TRACKS
Ian’s Maze, Omega, Crossover, Led Tasso, Serpent, Oval, Wedge E, and The Claw — eight circuits, each a different rhythm of hairpins, straights, and warbles.

BUILT FOR THUMBS
Landscape-only with side pads (Large Controls and Left-Handed options). Keyboard works when you’ve got one.

NO ACCOUNT IN-APP
Sign in is Game Center only, and only if you want online play or leaderboards.
```

## Keywords (100 chars max, comma-separated)
```
racing,arcade,space,zero gravity,game center,multiplayer,laps,leaderboard,ship,track
```

## What’s New (1.0)
```
Initial release — zero-G arcade racing with solo bots, Game Center multiplayer, and best-lap + wins leaderboards.
```

## Categories
- **Primary:** Games › Racing (subcategory two: Action)
- **Secondary:** none

## Age Rating notes
Cartoon/Fantasy Violence may apply for ship-to-rail contact; confirm in ASC questionnaire.

## Copyright
```
© 2026 Ian Richardson
```

## Support URL
```
https://iankainoa42.github.io/AstroCross-support/support.html
```

## Privacy Policy URL
```
https://iankainoa42.github.io/AstroCross-support/privacy-policy.html
```

## Marketing URL (optional)
```
https://iankainoa42.github.io/AstroCross-support/
```

## App Store Connect — Privacy Nutrition Label
**Data Not Collected** (developer). Online features use Apple Game Center.

## App Review notes
No in-app account. Demo: open garage → pick track → race. Online optional via Game Center. Landscape only.

---

# Submission readiness — 1.0 (checked 2026-09-19)

App `6811454751` · version `1.0` is in **PREPARE_FOR_SUBMISSION**. Nothing has
been submitted for review; `reviewSubmissions` is empty and creating one is a
separate, deliberate step.

## Done, verified against the API

| Item | State |
|---|---|
| Build attached to 1.0 | **27** (`VALID`) — was stuck on build 9 |
| Primary category | Games › **Racing**, subcategory two **Action** (was unset, and Games requires one) |
| Name / subtitle / description / keywords / promo text | set |
| Support + privacy policy URLs | set, both return 200 |
| Age rating | 4+ (Brazil L, Korea ALL) |
| App Review contact + notes | set, no demo account needed |
| Price schedule | exists |
| Game Center leaderboards | **9/9** — one best-lap board per track plus `astrocross.wins` |
| iPhone 6.5" screenshots | 3, all `COMPLETE` (2778×1284) |

`whatsNew` cannot be set on a first-ever 1.0 — the API returns `409 STATE_ERROR`.
That is expected, not a gap.

## Open

1. **iPad screenshots.** The only screenshot set is `APP_IPHONE_65`, but
   `TARGETED_DEVICE_FAMILY` is `"1,2"`, so the app ships to iPad and ASC will
   demand 13" iPad shots. Either capture them, or drop iPad
   (`TARGETED_DEVICE_FAMILY: "1"` in `project.yml`, regenerate, new build).
   Worth weighing on feel as much as assets: the pads are placed by
   `TrackView.playInsets` and the `padOffsets` defaults, which were laid out for
   a phone thumb.
2. **App Privacy nutrition label — UNVERIFIED.** Every privacy relationship
   (`appDataUsages`, `appDataUsagePublishState`, `appPrivacyDetails`) returns
   404 for this API key, so the questionnaire's state cannot be read
   programmatically. Check **App Privacy** in the ASC web UI by hand. The
   intended answer is **Data Not Collected**; online play is Apple's Game Center.
   A 404 on a relationship name is not evidence the questionnaire is blank.
3. **Nobody has flown build 27.** It carries a wholesale re-tune (new terminal
   speed, turn rate, friction, drift, ship size, rut/berm/kicker values) that
   came from slider screenshots, not from a race. Metadata being ready is not a
   reason to submit before Ian plays it on TestFlight.

## Deliberately deferred to 1.1

Berms finishing flush, the orbital/gravitational pull away from the wall, and a
3× wider track. None of these block review.
