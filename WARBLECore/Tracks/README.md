# Built-in tracks, as reshaped

A built-in reshaped in the Track Builder (rail handles, painted berms) and
exported with **Export** lands here as `<id>.json`. `TrackCatalog` loads it in
place of the track laid out in `TrackCatalog.sourceBlueprints` — same id, so
it is what races solo and online.

1. On the Mac (Catalyst), open the built-in in the builder, reshape it, Save.
2. Export, and save the file into this folder as `<built-in id>.json`.
3. `xcrun swift test` — the catalog tests fail on a file that doesn't decode,
   doesn't solve, isn't a built-in's id, or folds a rail.
4. Every peer races the geometry in its own build. Bump
   `WireEnvelope.currentVersion` in the release that ships a reshape, so an
   older build can't meet it on the grid.

Delete a file to go back to the track as laid out in code.

Export keeps the name you gave the track. Still named for its built-in (or
"<name> (Custom)"), it exports as that built-in; any other name exports as a
new track, id made from the name ("Floopfinity" → `floopfinity.json`).

A file whose id isn't one of `sourceBlueprints` is a **new** built-in: it
races online after the stock tracks. Its file must be named `<id>.json` and
the id must not start with `custom_`. Give it a Game Center leaderboard
`astrocross.bestlap.<id>` in App Store Connect, or its best laps go nowhere.
