# Authoring AstroCross tracks

Everything here is generated from `WARBLECore/TrackGeometry.swift` and
`WARBLECore/TrackCatalog.swift`. If those disagree with this file, they win.

## Where a track lives

| | |
|---|---|
| Built-in (ships with the app) | `TrackCatalog.builtInBlueprints` in `WARBLECore/TrackCatalog.swift` |
| Player-made | `CustomTrackStore` → `UserDefaults` key `AstroCross.CustomTracks`, per device |

Built-in ids are **reserved**. A custom track that tries to take one gets forked
onto a fresh id on save, so never reuse `oval`, `iansmaze`, etc.

## The shape of a blueprint

```swift
TrackBlueprint(
    id: "hairpin_alley",          // unique, lowercase, no spaces
    name: "Hairpin Alley",        // shown in the carousel
    blurb: "One line for the garage screen.",
    pieces: [ ... ]
)
```

A track is a **turtle walk**: each piece continues from where the last one
ended. You never write coordinates.

## The four piece constructors

```swift
.straight(_ length: Double, _ halfWidth: Double, to endHalfWidth: Double? = nil, _ warble: Warble? = nil)
.left    (_ radius: Double, _ degrees: Double, _ halfWidth: Double, to endHalfWidth: Double? = nil, _ warble: Warble? = nil)
.right   (_ radius: Double, _ degrees: Double, _ halfWidth: Double, to endHalfWidth: Double? = nil, _ warble: Warble? = nil)
.flex    (_ halfWidth: Double, to endHalfWidth: Double? = nil, _ warble: Warble? = nil)
```

- `halfWidth` is **half** the lane. `to:` tapers smoothly to a different width
  by the end of the piece.
- `.flex` is a straight whose **length is solved for you** so the loop closes.
- `.left`/`.right` name the direction you turn. `degrees` is always positive.
- `.bridge` on any piece raises it: `.straight(2.6, wide).bridge`. A run of
  raised pieces ramps up at its start and down at its end and may cross over
  road on the ground — that's how `crossover` and `lasso` work.
- **Bridge tiers stack themselves.** Where three stretches cross at one spot,
  or two bridges cross each other, `TrackGeometry.stackTiers` gives every
  stretch through it its own level: 0 ground, 1 bridge, 2 bridge over a bridge
  (`tierLimit` = 3). Authored levels win (a `.bridge` stays over the ground);
  among equals the stretch with the most free road either side climbs, then
  the later one in the lap. A lifted stretch ramps `rampLength` per tier, so
  it is no steeper than any other bridge. Ships, rails, blocks and bots only
  meet on the same tier (`sameLevel`, `tier`). A spot that can't be parted —
  more than three stretches, or ramps with no room — lands in
  `unsafeCrossings` and the builder shows a red ring and warning. Two-way
  crossings that already differ (every built-in) are left exactly as authored.

## The five rules a blueprint must satisfy

A blueprint that breaks any of these **crashes the app at launch** once it's in
`builtInBlueprints` (`TrackGeometry.init` uses `precondition`). Check first —
see *Prototyping safely* below.

1. At least 3 pieces.
2. **Exactly two `.flex` pieces.** Not one, not three.
3. The turns must add up to whole laps: ±360°, ±720°, … A plain circuit is one
   lap; a figure eight turns zero; a loop-back turns two.
4. The two flex straights must not be close to parallel — they're the two
   unknowns being solved for, and parallel has no solution.
5. Both solved flex lengths must come out positive (> 0.05). If a layout
   "can't close," this is usually what failed.

A track that turns more than one lap **must** have bridges, or it crosses
itself on the ground and the test suite rejects it.

## Widths, in ship radii

`shipRadius` is `0.048`. So `halfWidth: 0.45` ≈ 9 ships across.

| | value |
|---|---|
| Hard floor the geometry clamps banking to | `0.06` |
| Test minimum (`narrowestHalfWidth`) | `0.048` — *passes, but unflyable* |
| Practical floor | **≈ 0.25** (`iansmaze` runs 0.2532 and races fine) |
| Test maximum | `0.576` half-width at any one sample |

Warbles only ever move rails **inward**, so every warble you add makes the
track narrower. Check `narrowestHalfWidth` after adding furniture.

## Warbles: the rail furniture

**One warble per piece.** This is the constraint that surprises people: a piece
carrying a berm cannot also carry teeth. Berms and bunkers are mutually
exclusive on the same piece — "Berms Everywhere" in the Track Builder wipes
every bunker, and "Inside Bunkers" wipes every berm.

```swift
.berm(side: RailSide, depth: Double)                      // continuous bank
.teeth(side: RailSide, spacing: Double, depth: Double)     // sawtooth bunkers
.alternating(wavelength: Double, depth: Double)            // kickers, L-R-L rhythm
.whoops(wavelength: Double, depth: Double)                 // both rails pinch together
```

The values the catalog uses:

```swift
.berm(side: .left, depth: 0.08)                            // or .right
.teeth(side: .left, spacing: 0.35, depth: 0.06)            // or .right
.alternating(wavelength: 0.9, depth: 0.04)
.whoops(wavelength: 0.8, depth: 0.05)
```

### The convention the whole catalog follows

- **Berms go on corners, on the OUTSIDE wall.** A `.left` turn berms the
  **right** rail; a `.right` turn berms the **left** rail. The bank absorbs the
  rebound and carries you along the corner.
- **Bunkers (`teeth`) go on straights.** That's how a track gets both — a
  bermed corner has no room for teeth, so the teeth live on the connecting
  straights instead.
- **Kickers and whoops go on the long straights.** `spacing`/`wavelength` need
  room: a `0.36`-long straight fits about one tooth at `spacing: 0.35`.
- `RailSide.left` is the side the centreline's normal points to — walking the
  track forwards, left is your left.

Berms measurably *help* the racing: adding them across the catalog cut bot rail
strikes and lap times on every track.

## Prototyping safely

Never paste an untested blueprint straight into `builtInBlueprints` — a bad one
takes the app down on launch. Check it first:

```swift
if let problem = TrackGeometry.validate(blueprint: myTrack) {
    print(problem)          // e.g. "Loop cannot close with positive lengths (flex A: -1.20, B: 0.44)"
} else {
    let track = TrackGeometry(blueprint: myTrack)
    print(track.narrowestHalfWidth, track.widestHalfWidth)
}
```

`validate` returns `nil` when the blueprint is good, or a human-readable reason
when it isn't. `TrackGeometry.canSolve(blueprint:)` is the `Bool` version.

The quickest loop is a throwaway test in `WARBLECoreTests/` and
`xcrun swift test --filter <YourSuite>` — no simulator, about a second.

## Paste-ready template

```swift
TrackBlueprint(
    id: "my_track",
    name: "My Track",
    blurb: "What makes this one worth racing.",
    pieces: [
        .flex(0.45, kickers),                                  // flex #1
        .left(1.2, 90, 0.45, .berm(side: .right, depth: 0.08)),
        .straight(2.0, 0.45, .teeth(side: .left, spacing: 0.35, depth: 0.06)),
        .left(1.2, 90, 0.45, .berm(side: .right, depth: 0.08)),
        .flex(0.45),                                           // flex #2
        .left(1.2, 90, 0.45, .berm(side: .right, depth: 0.08)),
        .straight(0.4, 0.45),
        .left(1.2, 90, 0.45, .berm(side: .right, depth: 0.08)),
    ]
)
```

Four 90° left turns = 360° = one lap. Two flexes. Eight pieces. It closes.

## After adding a track

```bash
xcrun swift test
```

The suite runs every track in the catalog through: it closes with no kink, its
rails never fold, no stretch comes within reach of another, it stays between 2
and 24 ships wide, the grid fits behind the line, and a full field of bots gets
round it and takes the flag. If a new track breaks the game, this is what says
so — before the simulator ever boots.

Two tests pin specific geometry and will fail if you change it:
`oval` **piece 0** must keep its bare `kickers` (the rhythm-section test reads
its rail dips), and `oval` **piece 4** must stay a dead-flat, warble-free
`.flex` (nine physics tests measure from the middle of it).

## Itzakadoozie

`WARBLECore/Tracks/itzakadoozie.json` is Ian’s 42-piece Desktop export, shipped as a built-in for every player. Its geometry and features are unchanged; only its custom ID was changed to the stable built-in ID `itzakadoozie`.
