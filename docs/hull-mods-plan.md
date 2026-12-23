# AstroCross hull mods — design plan (review only)

**Status:** Proposal for Ian Richardson — no implementation on this branch.  
**Grounded in:** `main` as of build **178**, wire format **96**, simulation **117**.

---

## 1. Ian’s goal (paraphrased)

Pilots should be able to **buy and equip mods** on their hull that change how the ship **flies, reacts to the track, interacts with other ships, and uses weapons** — including **online**, where loadouts can confer a real edge. Parts are typed (wings, jets; armor later), individually balanced, but **aftermarket combinations** can stack into stronger builds. **Snowboard-style carve** (`carveEdgeBuild` / `carveScrub` in Race Tuning) stays **base handling for everyone** — not a mod slot.

---

## 2. How the game works today (constraints)

| Area | Today | Implication for mods |
|------|--------|----------------------|
| **Hulls** | Eight silhouettes; collision is one circle (`shipRadius` from Race Tuning ship size, not hull). Documented as cosmetic in `WARBLECore/Hulls.swift` and Hangar copy. | Mods must change **`TrackConfiguration` (or per-car overlays)**, not hitbox shape. Visual attachment points can follow hull art. |
| **Physics** | One shared `TrackConfiguration` per race from `TrackTuningSnapshot` → `TrackEngine.configuration`. | **Per-car loadouts** need a new layer: e.g. `ShipLoadout` merged into effective config when stepping car `i`. Guests must use the **same merge** in `stepShip` (GuestParityTests). |
| **Carve** | Per-race sliders `carveEdgeBuild`, `carveScrub` on `TrackConfiguration`; state in `CarState.carveEdge`. Separate from berm “drop soak” (`bermBowlCarve`). | Mod catalog **must not** expose carve sliders. Ian’s “carve is the base” = keep **snowboard carve** at race/slider defaults only. |
| **Weapons** | Recoil-limited; shared `refireSeconds` (~0.58 s). **5 bolts + 5 lasso casts** per race (`CarState.raceAmmo`); wire packs 0–7 per type in snapshot nibble (format 93+). Bolt/tumble tuned in sim 117 (`boltTumbleSeconds`, `boltHitSpinScale`, etc.). | Weapon parts should adjust **configuration** (recoil, beam reach, zap stall, ammo economy if ever allowed), not wire ammo packing without a **format bump**. |
| **Online** | Host steps engine; guests predict. Hulls sync via `.profile(seat:hull:)` (reliable). | Extend profile (or new payload) with **compact loadout IDs**; bump **wire 97+** and **sim** when merge affects guest prediction. |
| **Monetization** | StoreKit 2 non-consumables for four hulls @ **$0.99** (`com.ianrichardson.ASTRORACER.hull.*`). | Add consumable currency + mod SKUs; keep hull IAPs as cosmetics unless Ian wants hull-gated slots later. |
| **Fairness copy** | Hangar: *“Hulls and paint are cosmetic. Every ship flies…”* | Must be replaced; App Review will expect accurate descriptions for gameplay parts. |

---

## 3. System overview

### 3.1 Core concepts

- **Slot:** Fixed mount on every hull (hull silhouette only affects art; stats come from parts).
- **Part:** Catalog item with a **tier**, **slot type**, **stat deltas** (multipliers or small absolutes on allowed `TrackConfiguration` keys), optional **tags** for synergies.
- **Loadout:** One equipped part per slot; persisted per pilot (like `PilotProfileStore.selectedHull`).
- **Stock parts:** Default equipment = **identity deltas** (effective stats equal today’s global tuning). Unequipping falls back to stock.

### 3.2 Slots (phased)

| Phase | Slot | Affects (allowed knobs) | Excluded |
|-------|------|-------------------------|----------|
| **1** | **Wings** | `torqueRate`, `turnBoost` (indirect), `noseSlip`/`tailSlip`, `spinDecay`, `boltTumbleDecay` (recovery), `bermGrab`/`bermHold`, `railHold`/`railScrape`, `insideBermSteer`/`insideBermHold` | `carveEdgeBuild`, `carveScrub`, `bermBowlCarve` (berm physics carve) |
| **1** | **Jets** | `thrustAcceleration`, `terminalSpeed`, `dragRate` (cruise overspeed behavior), `fuelBurnRate` / `fuelCoastRegenRate` when limited fuel is on | Carve, collision radius |
| **2** | **Armor plates** | `shipWeight`, `shipLeanRate`, `shipContactSpin` thresholds, `damagePerHit` taken/given modifiers, `boltHitShove`/`boltHitSpinScale` received, `impactSoak`, `stunCrashScale` | Carve; **collision radius** unchanged unless Ian explicitly approves hitbox mods |
| **Later** | **Weapons bay** (or armor sub-types) | `refireSeconds`, `boltRecoil` (if enabled), `ropeRecoil`, `ropeRange`, `beamHalfAngle`, `ropePull`, `zapStallSeconds`, **not** raw ammo count at launch | Changing 5+5 ammo without wire work |

**Ian rule:** Carve stays **race-wide base** — same for bots and humans unless Race Tuning says otherwise; **never** part of a loadout.

### 3.3 Tiers

| Tier | Earned? | IAP? | Design intent |
|------|---------|------|----------------|
| **Stock** | Default | — | Today’s handling. |
| **Standard** | Credits + modest grind | Optional single-mod IAP | Sidegrades: ~±3–5% on 1–2 stats, clear downside. |
| **Aftermarket** | Expensive credits or bundles | Premium SKUs | Stronger peaks (+6–10%) with sharper downsides; **tags** for synergies. |

Power budget (proposal): at **full aftermarket** without synergies, roughly **one “main” stat ~+8%** and **two “tax” stats ~−5%** vs stock. Synergy combos may reach **~+12% effective** on a niche axis (e.g. berm stack) for **&lt;3 s lap segments** or **one weapon exchange** — measurable in sim harnesses.

---

## 4. Part catalog (starter set — names and numbers are proposals)

### 4.1 Wings

| ID | Tier | Upside | Downside | Tags |
|----|------|--------|----------|------|
| `wing_stock` | Stock | — | — | — |
| `wing_keel` | Standard | +6% `torqueRate` | +8% `spinDecay` cost (slower spin recovery) | `precision` |
| `wing_glide` | Standard | +10% `bermHold`, +5% `railHold` | −6% `torqueRate` | `grip` |
| `wing_razor` | Aftermarket | +8% `torqueRate`, +12% `insideBermSteer` | −10% `railHold` | `precision`, `grip` |
| `wing_gyro` | Aftermarket | +15% `boltTumbleDecay` (recover from bolt rolls faster) | −7% `bermGrab` | `recovery` |

### 4.2 Jets

| ID | Tier | Upside | Downside | Tags |
|----|------|--------|----------|------|
| `jet_stock` | Stock | — | — | — |
| `jet_torch` | Standard | +7% `thrustAcceleration` | −5% `terminalSpeed` | `burst` |
| `jet_cruise` | Standard | +6% `terminalSpeed` | −8% `thrustAcceleration` | `speed` |
| `jet_sip` | Standard | −15% `fuelBurnRate` (when limited fuel on) | −5% `thrustAcceleration` | `economy` |
| `jet_afterburner` | Aftermarket | +10% thrust, +5% terminal | +20% `fuelBurnRate` when limited fuel; +5% `dragRate` past cruise | `burst`, `economy` |
| `jet_vector` | Aftermarket | +8% low-speed thrust only (custom curve) | −10% high-speed thrust | `burst` |

### 4.3 Armor (phase 2 — sketch)

| ID | Tier | Upside | Downside | Tags |
|----|------|--------|----------|------|
| `plate_stock` | Stock | — | — | — |
| `plate_bumper` | Standard | +10% lean (`shipLeanRate`), less spin on taps | +8% `shipWeight` | `contact` |
| `plate_weave` | Standard | −10% bolt damage taken | −5% `refireSeconds` recovery (longer shared refire) | `bolt` |
| `plate_soak` | Aftermarket | +15% `impactSoak` | −8% max thrust | `contact` |
| `plate_needle` | Aftermarket | −15% bolt shove taken | +10% bolt spin taken | `bolt` |

### 4.4 Weapons (phase 2b — via armor or dedicated slot)

Proposed **without** changing 5+5 ammo at first:

| ID | Tier | Effect |
|----|------|--------|
| `aux_stock` | Stock | — |
| `aux_quickdraw` | Aftermarket | −8% `refireSeconds` | +12% `ropeRecoil` |
| `aux_longbeam` | Aftermarket | +10% `ropeRange`, +5% `beamHalfAngle` | +10% `ropeRecoil` |
| `aux_needler` | Aftermarket | +10% `boltSpeed` | +15% own `boltTumbleSeconds` if self-hit rules ever apply; else −5% `boltHitShove` dealt |

---

## 5. Synergy / stacking (aftermarket “beat the system”)

**Rules (proposal):**

1. Synergies apply only when **two+ aftermarket parts** share a **tag** or a defined **pair table**.
2. Bonuses are **multiplicative on deltas**, capped: **+15% relative** on the synergy stat axis (post-merge).
3. **No synergy** touches carve or `shipRadius`.
4. Combos are **discoverable** in Hangar (greyed hint until owned).

**Example combos:**

| Combo | Parts | Effect (proposal) |
|-------|--------|-------------------|
| **Berm bank** | `wing_glide` + `wing_razor` (`grip` + `precision`) | +5% extra `bermHold` while sideways &lt; 45°; −5% `torqueRate` when sideways &gt; 60° |
| **Punch-in** | `jet_torch` + `plate_bumper` (`burst` + `contact`) | +10% closing speed damage contribution on rear lean; −8% `terminalSpeed` |
| **Tractor feud** | `aux_longbeam` + `wing_gyro` | +8% sling survivability (shorter effective stun from zap); +10% `ropeRecoil` |

These are intentional **edges**; telemetry and `WireFingerprintTests`-style harnesses should flag if lap-time spread exceeds agreed bounds (see §9).

---

## 6. Economy

### 6.1 In-game currency (proposal name: **Credits**)

| Source | Amount (proposal) | Notes |
|--------|-----------------|-------|
| Finish race (solo) | 50–200 by place | Scale with rival count |
| Online finish | 75–250 by place | Host records standing |
| Grand Prix round | +100 bonus top 3 | Align with `GrandPrix.points` table |
| Daily first race | +150 | Cap exploitation |
| Achievements / Game Center | one-time grants | Optional phase 2 |

**Standard part prices (proposal):** 2 000–6 000 Credits.  
**Aftermarket (single):** 15 000–25 000 Credits.  
**Aftermarket bundles:** 40 000–60 000 (3 parts).

Earn rate target (proposal): **~3–5 hours** of mixed play for one aftermarket part without IAP — **tunable** after playtest.

### 6.2 Real money (App Store — proposals)

| Product type | Example SKU | Price (proposal) |
|--------------|-------------|------------------|
| Credit pack S | `com.ianrichardson.ASTRORACER.credits.small` | $0.99 → 3 000 Credits |
| Credit pack M | `...credits.medium` | $4.99 → 18 000 |
| Credit pack L | `...credits.large` | $9.99 → 40 000 |
| Single aftermarket mod | `...mod.<partID>` | $1.99–$2.99 non-consumable **or** consumable unlock — **legal/copy must match type** |
| Bundle | `...mod.bundle.berm` | $4.99 |

Existing **hull IAPs** remain cosmetic unless Ian ties exclusive slots to premium hulls (open question).

**Storage:** Server-light approach matching hull entitlements: **StoreKit + local cache** for owned mod IDs; credits in **iCloud KVS or CloudKit** if cross-device sync is required (lobby already uses CloudKit).

---

## 7. Hangar UX

### 7.1 Information architecture

- Tabs or sections: **HULLS** | **PAINT** | **PARTS** (new).
- **Parts** screen:
  - Left: ship preview with **slot callouts** (wings / jets / plates greyed until phase 2).
  - Right: slot list → tap opens **part picker** (owned + shop rows).
  - Each card: icon, tier stripe, **stat ribbons** (+/−), credit price or `$`, **EQUIP** / **BUY**.
  - **Synergy panel** at bottom when selection shares tags with another equipped part.
- Copy replacement: explain that **parts change performance solo and online**; hulls/paint remain visual identity.

### 7.2 Online transparency

- Lobby / grid: small **loadout icons** under pilot name (optional phase 1.5).
- Pre-race: tap pilot → **loadout summary** (host-verified).

Mockups: see `docs/hull-mods/*.png`.

---

## 8. Online sync & simulation

### 8.1 Wire (format bump required)

Extend handshake / seating:

```text
.profile(seat: Int, hull: Hull, loadout: ShipLoadoutWire)
// or .loadout(seat: Int, loadout: ...) resent when hangar changes at table
```

`ShipLoadoutWire`: fixed-width part IDs (e.g. 16-bit catalog indices per slot) for **&lt;20 bytes** per pilot.

- **Bump `OnlineVersions.formatVersion`** (96 → 97) when payload shape changes.
- **`GuestParityTests`**: merge loadout per car before `stepShip`.
- **`WireFingerprintTests`**: new pinned hash line for v97.

### 8.2 Simulation (sim bump when behavior changes)

- Introduce `ShipLoadout.merge(into: TrackConfiguration) -> TrackConfiguration` in **WARBLECore** (pure, testable).
- `TrackEngine` holds `baseConfiguration` from host tuning + `[ShipLoadout]` per car index.
- Bots: default **stock** or curated presets per difficulty.

**Bump `simulationVersion`** (117 → 118) on first merge implementation.

### 8.3 Prediction surface

Guests predict with **own** merged config from host-sent loadouts. Any new field that affects `fly`/`settle`/weapons must be in merge and in fingerprint script.

### 8.4 Pay-to-win moderation (Ian asked for edge, not chaos)

- **Matchmaking (future):** optional loadout tier bucket.
- **Tournament mode (future):** forced stock parts.

---

## 9. Balance & measurement

### 9.1 Principles

1. **Stock loadout = today’s race** on default Ian iPhone tuning (sim 90 migration defaults).
2. **No carve mods** — ever.
3. **Collision circle unchanged** unless Ian approves hitbox parts.
4. Sidegrades default; aftermarket spikes niche roles.

### 9.2 Metrics (automated)

| Test harness | Purpose |
|--------------|---------|
| `LoadoutMergeTests` | Golden merged configs per catalog part |
| `LoadoutLapTests` | Autopilot lap time delta per track vs stock, cap e.g. **±1.5%** average / **±3%** single track |
| `LoadoutWeaponTests` | Bolt exchanges vs stock bots |
| Extend `GuestParityTests` | Online prediction with mixed loadouts |
| Telemetry (in-game, phase 2) | Win rate by loadout hash over 1k races |

### 9.3 Live ops

- Weekly **catalog multipliers** only via server-driven catalog JSON (optional) — avoid forced app updates for micro-nerfs.

---

## 10. Phased build order

| Phase | Deliverable | Risk |
|-------|-------------|------|
| **0** | This doc + Ian sign-off on slots, carve rule, P2W tone | — |
| **1a** | `ShipLoadout`, catalog JSON, merge in core, unit tests | Per-car config refactor |
| **1b** | Persist loadout, Parts Hangar UI, credit currency (local) | Copy + App Review |
| **1c** | Wire profile extension, host broadcast, guest merge | Format bump, old clients blocked |
| **2** | Armor slot + contact/bolt modifiers | Bolt feel regressions |
| **2b** | Weapon aux slot or plate hybrids | Refire/ammo coupling |
| **3** | IAP credit packs + mod SKUs, CloudKit credit sync | Store config |
| **4** | Synergy table + Hangar discoverability | Combo blowouts |
| **5** | Matchmaking buckets / leagues | Scope |

---

## 11. Risks

1. **Fairness perception** — gameplay mods online are sensitive; clear UI and optional disclosure help.
2. **Architecture** — single `configuration` today; per-car merge must be zero-copy hot path.
3. **Wire size** — stay within Game Center unreliable budget for snapshots (loadout on reliable only).
4. **App Review** — consumables vs non-consumables for mods; accurate metadata.
5. **Bot tuning** — bots with aftermarket could skew solo difficulty.
6. **Grand Prix** — carried damage + lighter hulls already interact with weight; armor parts need explicit rules in series.
7. **Limited fuel** — jet mods interact with experimental race rules.

---

## 12. Open questions for Ian

1. **Hitbox:** Should any part ever change effective `shipRadius` / visual-only scaling?
2. **Hull gating:** Exclusive aftermarket for premium hulls, or all parts on all hulls?
3. **Bots:** Stock only online? Stock + random aftermarket in solo?
4. **Ammo mods:** Ever increase 5+5 beyond wire 0–7 encoding, or keep fixed ammo and only change weapon *quality*?
5. **Carve clarification:** Confirm snowboard carve only (`carveEdgeBuild`/`carveScrub`) — berm pocket carve (`bermPocketCarve`) stays track physics, not mods?
6. **Credits sync:** iCloud only vs CloudKit pilot record vs device-local?
7. **IAP model:** Non-consumable “own this part forever” vs consumable credit packs only for gameplay items?
8. **Stacking ceiling:** Comfortable max lap-time swing online (e.g. 1% vs 3%)?
9. **Weapons slot timing:** Phase 2 with armor, or dedicated fourth slot?
10. **Series / Crash Out:** Should armor invalidate “worn hull is lighter” (`damageLightens`) interactions?

---

## 13. Visual assets

| File | Description |
|------|-------------|
| `docs/hull-mods/hangar-parts-mockup.png` | Hangar **PARTS** section UI |
| `docs/hull-mods/ship-slots-diagram.png` | Wing / jet / armor slot diagram |
| `docs/hull-mods/system-flow-diagram.png` | Earn/buy → own → equip → race (+ online sync) |
| `docs/hull-mods/synergy-combo-diagram.png` | Example berm-bank stacking |

---

## 14. References (code)

- Hulls & entitlements: `WARBLECore/Hulls.swift`, `WARBLE/HullStore.swift`, `WARBLE/HangarView.swift`
- Physics: `WARBLECore/TrackState.swift` (`TrackConfiguration`), `TrackEngine+Fly.swift`, `TrackEngine+Contact.swift`
- Carve: `carveEdgeBuild`, `carveScrub`, `CarState.carveEdge` (not moddable per Ian)
- Online: `WARBLECore/OnlineWire.swift` (`.profile`), `OnlineVersions.swift` (wire 96, sim 117)
- Ammo: `CarState.raceAmmo`, snapshot packing in `OnlineWire.swift`
- Build: `project.yml` `CURRENT_PROJECT_VERSION: 178`

---

*Document version: 1.0 — plan branch `cursor/hull-mods-plan-894d`.*