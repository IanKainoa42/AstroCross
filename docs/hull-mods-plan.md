# AstroCross hull mods — design plan (review only)

**Status:** Proposal for Ian Richardson — no implementation on this branch.  
**Revision:** 1.1 — per-mod **$0.99** non-consumables (no Credits); **cross-slot** synergies only.  
**Grounded in:** `main` as of build **178**, wire format **96**, simulation **117**.

---

## 1. Ian’s goal (paraphrased)

Pilots should be able to **buy and equip mods** on their hull that change how the ship **flies, reacts to the track, interacts with other ships, and uses weapons** — including **online**, where loadouts can confer a real edge. Parts are typed (wings, jets; armor later), individually balanced, but **aftermarket combinations across slots** can stack into stronger builds. **Snowboard-style carve** (`carveEdgeBuild` / `carveScrub` in Race Tuning) stays **base handling for everyone** — not a mod slot.

---

## 2. How the game works today (constraints)

| Area | Today | Implication for mods |
|------|--------|----------------------|
| **Hulls** | Eight silhouettes; collision is one circle (`shipRadius` from Race Tuning ship size, not hull). Documented as cosmetic in `WARBLECore/Hulls.swift` and Hangar copy. | Mods must change **`TrackConfiguration` (or per-car overlays)**, not hitbox shape. Visual attachment points can follow hull art. |
| **Physics** | One shared `TrackConfiguration` per race from `TrackTuningSnapshot` → `TrackEngine.configuration`. | **Per-car loadouts** need a new layer: e.g. `ShipLoadout` merged into effective config when stepping car `i`. Guests must use the **same merge** in `stepShip` (GuestParityTests). |
| **Carve** | Per-race sliders `carveEdgeBuild`, `carveScrub` on `TrackConfiguration`; state in `CarState.carveEdge`. Separate from berm “drop soak” (`bermBowlCarve`). | Mod catalog **must not** expose carve sliders. Ian’s “carve is the base” = keep **snowboard carve** at race/slider defaults only. |
| **Weapons** | Recoil-limited; shared `refireSeconds` (~0.58 s). **5 bolts + 5 lasso casts** per race (`CarState.raceAmmo`); wire packs 0–7 per type in snapshot nibble (format 93+). | Weapon parts should adjust **configuration** (recoil, beam reach, zap stall, etc.), not wire ammo packing without a **format bump**. |
| **Online** | Host steps engine; guests predict. Hulls sync via `.profile(seat:hull:)` (reliable). | Extend profile (or new payload) with **compact loadout IDs**; bump **wire 97+** and **sim** when merge affects guest prediction. |
| **Monetization** | StoreKit 2 **non-consumables** for four hulls @ **$0.99** (`com.ianrichardson.ASTRORACER.hull.*`). | Each **paid mod** is the same model: **one-time $0.99 non-consumable** per part ID (starting price; may change before ship). **No in-game currency.** Stock parts free. |
| **Fairness copy** | Hangar: *“Hulls and paint are cosmetic. Every ship flies…”* | Must be replaced; App Review will expect accurate descriptions for gameplay parts. |

---

## 3. System overview

### 3.1 Core concepts

- **Slot:** Fixed mount on every hull — **one equipped part per slot** (wings, jets, armor later).
- **Part:** Catalog item with a **tier**, **slot type**, **stat deltas**, optional **tags** for cross-slot synergies.
- **Loadout:** At most one part per slot; persisted per pilot (like `PilotProfileStore.selectedHull`).
- **Stock parts:** Default equipment = **identity deltas** (effective stats equal today’s global tuning). Unequipping falls back to stock (free).

### 3.2 Slots (phased)

| Phase | Slot | Affects (allowed knobs) | Excluded |
|-------|------|-------------------------|----------|
| **1** | **Wings** | `torqueRate`, `turnBoost` (indirect), `noseSlip`/`tailSlip`, `spinDecay`, `boltTumbleDecay` (recovery), `bermGrab`/`bermHold`, `railHold`/`railScrape`, `insideBermSteer`/`insideBermHold` | `carveEdgeBuild`, `carveScrub`, `bermBowlCarve` |
| **1** | **Jets** | `thrustAcceleration`, `terminalSpeed`, `dragRate`, `fuelBurnRate` / `fuelCoastRegenRate` when limited fuel is on | Carve, collision radius |
| **2** | **Armor plates** | `shipWeight`, `shipLeanRate`, `shipContactSpin` thresholds, damage/bolt modifiers, `impactSoak`, `stunCrashScale` | Carve; **collision radius** unless Ian approves hitbox mods |
| **Later** | **Weapons bay** (or armor sub-types) | `refireSeconds`, `ropeRecoil`, `ropeRange`, `beamHalfAngle`, etc. — not raw 5+5 ammo at launch | Ammo wire encoding unchanged without format bump |

**Ian rule:** Carve stays **race-wide base** — never part of a loadout.

### 3.3 Tiers

| Tier | Price (proposal) | Design intent |
|------|------------------|----------------|
| **Stock** | Free | Today’s handling; always available. |
| **Standard** | **$0.99** non-consumable each (starting price) | Sidegrades: ~±3–5% on 1–2 stats, clear downside. |
| **Aftermarket** | **$0.99** non-consumable each (starting price) | Stronger peaks (+6–10%) with sharper downsides; **tags** for cross-slot synergies. |

There is **no** earnable currency, credit packs, or bundles in this plan. Every paid mod is purchased individually through the App Store, mirroring premium hulls. **$0.99 is the starting price** for all paid mods and may be revised per part before release.

Power budget (proposal): at **full aftermarket** without synergies, roughly **one “main” stat ~+8%** and **two “tax” stats ~−5%** vs stock. **Cross-slot** synergy combos may reach **~+12% effective** on a niche axis for short race moments — measurable in sim harnesses.

---

## 4. Part catalog (starter set — names and numbers are proposals)

Paid rows use SKU pattern `com.ianrichardson.ASTRORACER.mod.<partID>` @ **$0.99** to start (same StoreKit pattern as hulls; pinned in tests when implemented).

### 4.1 Wings

| ID | Tier | Upside | Downside | Tags |
|----|------|--------|----------|------|
| `wing_stock` | Stock | — | — | — |
| `wing_keel` | Standard | +6% `torqueRate` | +8% `spinDecay` cost | `precision` |
| `wing_glide` | Standard | +10% `bermHold`, +5% `railHold` | −6% `torqueRate` | `grip` |
| `wing_razor` | Aftermarket | +8% `torqueRate`, +12% `insideBermSteer` | −10% `railHold` | `precision`, `grip` |
| `wing_gyro` | Aftermarket | +15% `boltTumbleDecay` | −7% `bermGrab` | `recovery` |

### 4.2 Jets

| ID | Tier | Upside | Downside | Tags |
|----|------|--------|----------|------|
| `jet_stock` | Stock | — | — | — |
| `jet_torch` | Standard | +7% `thrustAcceleration` | −5% `terminalSpeed` | `burst` |
| `jet_cruise` | Standard | +6% `terminalSpeed` | −8% `thrustAcceleration` | `speed` |
| `jet_sip` | Standard | −15% `fuelBurnRate` (limited fuel) | −5% `thrustAcceleration` | `economy` |
| `jet_afterburner` | Aftermarket | +10% thrust, +5% terminal | +20% `fuelBurnRate` when limited fuel; +5% `dragRate` past cruise | `burst`, `economy` |
| `jet_vector` | Aftermarket | +8% low-speed thrust only | −10% high-speed thrust | `burst` |

### 4.3 Armor (phase 2 — sketch)

| ID | Tier | Upside | Downside | Tags |
|----|------|--------|----------|------|
| `plate_stock` | Stock | — | — | — |
| `plate_bumper` | Standard | +10% lean (`shipLeanRate`) | +8% `shipWeight` | `contact` |
| `plate_weave` | Standard | −10% bolt damage taken | −5% effective refire recovery | `bolt` |
| `plate_soak` | Aftermarket | +15% `impactSoak` | −8% max thrust | `contact` |
| `plate_needle` | Aftermarket | −15% bolt shove taken | +10% bolt spin taken | `bolt` |

### 4.4 Weapons (phase 2b — via armor or dedicated slot)

| ID | Tier | Effect |
|----|------|--------|
| `aux_stock` | Stock | — |
| `aux_quickdraw` | Aftermarket | −8% `refireSeconds` / +12% `ropeRecoil` |
| `aux_longbeam` | Aftermarket | +10% `ropeRange`, +5% `beamHalfAngle` / +10% `ropeRecoil` |
| `aux_needler` | Aftermarket | +10% `boltSpeed` / tradeoffs on shove or self-tumble |

---

## 5. Synergy / stacking (aftermarket “beat the system”)

**One part per slot** — synergies never require two wings or two jets equipped at once.

**Rules (proposal):**

1. Synergies fire when **two or more equipped parts occupy different slots** and either (a) share a **tag**, or (b) match a **pair/table row** in the synergy catalog.
2. With armor live, a **three-slot** synergy can require wing + jet + armor, each contributing a required tag (e.g. all three expose `burst` on their respective parts).
3. Bonuses apply on **multiplicative deltas**, capped **+15% relative** on the synergy axis (post-merge).
4. **No synergy** touches carve or `shipRadius`.
5. Hangar shows hints for combos you **own** (greyed until all required parts are purchased).

**Example combos (all cross-slot):**

| Combo | Slots | Parts | Effect (proposal) |
|-------|--------|--------|-------------------|
| **Berm line** | Wings + Jets | `wing_glide` + `jet_torch` | +5% `bermHold` on shallow entries; −5% `terminalSpeed` (tax) |
| **Punch-in** | Jets + Armor | `jet_torch` + `plate_bumper` | +10% rear-lean contact payoff; −8% `terminalSpeed` |
| **Tractor feud** | Wings + Armor (2b) | `wing_gyro` + `aux_longbeam` | +8% zap survivability; +10% `ropeRecoil` |
| **Full send** (3-slot, phase 2) | Wings + Jets + Armor | `wing_razor` + `jet_vector` + `plate_soak` (each tagged `precision` or table-defined) | +8% `insideBermSteer` in berms; −10% `impactSoak` elsewhere |

These are intentional **edges**; harnesses should flag lap-time spread beyond agreed bounds (see §9).

---

## 6. Purchases & entitlements

### 6.1 Store model

| Item | Model | Price (proposal) |
|------|--------|------------------|
| **Stock parts** | Built-in | Free |
| **Every paid mod** (Standard or Aftermarket) | Non-consumable IAP | **$0.99 each** to start (may change later) |
| **Premium hulls** (existing) | Non-consumable IAP | $0.99 |

No Credits, no racing rewards currency, no credit packs, no bundles, no CloudKit credit ledger.

### 6.2 Implementation sketch (when built)

- Reuse **`HullStore` / `HullEntitlements` patterns**: `ModStore`, `ModEntitlements`, product IDs in catalog, `Transaction.currentEntitlements` + restore.
- Localized price from StoreKit (`displayPrice`) — never hard-code $0.99 in UI strings for non–Run-from-Xcode builds.
- **`WARBLE.storekit`** gains one non-consumable row per mod for Xcode testing (like hulls).

Existing hull IAPs stay **cosmetic silhouette** unless Ian later gates slots by hull (open question).

---

## 7. Hangar UX

### 7.1 Information architecture

- Tabs: **HULLS** | **PAINT** | **PARTS**.
- **Parts** screen:
  - Left: preview + slot callouts (W / J / A).
  - Right: one row per **slot** → picker lists owned parts + locked parts with **Buy $0.99** (StoreKit price when loaded).
  - Cards: tier stripe, stat ribbons (+/−), **EQUIP** / **BUY**.
  - **Synergy panel**: references parts in **other slots** (e.g. “Equip a **Burst** jet to pair with your Glide Fins”).
- Copy: parts change performance **solo and online**; hulls/paint = look; stock parts = free.

### 7.2 Online transparency

- Optional loadout chips on lobby/grid; tap for host-verified summary.

Mockups: `docs/hull-mods/*.png`.

---

## 8. Online sync & simulation

(Unchanged from v1.0 — implementation later.)

Extend `.profile(seat:hull:)` (or sibling) with compact loadout IDs; bump wire **97+**, sim **118+** when merge ships. `ShipLoadout.merge(into:)` per car; GuestParity + WireFingerprint guards.

---

## 9. Balance & measurement

1. Stock loadout = today’s defaults.  
2. No carve mods.  
3. Collision circle unchanged unless Ian approves.  
4. Synergies validated **only** for legal multi-slot loadouts.

Harnesses: `LoadoutMergeTests`, `LoadoutLapTests`, `LoadoutSynergyTests` (cross-slot only), `GuestParityTests`, fingerprint pins.

---

## 10. Phased build order

| Phase | Deliverable | Risk |
|-------|-------------|------|
| **0** | This doc + Ian sign-off | — |
| **1a** | `ShipLoadout`, catalog, merge in core, tests | Per-car config |
| **1b** | Parts Hangar UI, `ModStore` / entitlements ($0.99 SKUs) | Copy + App Review |
| **1c** | Wire profile + guest merge | Format bump |
| **2** | Armor slot + contact/bolt mods | Feel regressions |
| **2b** | Weapon aux / plate hybrids | Refire coupling |
| **3** | Synergy table + Hangar discoverability | Combo blowouts |
| **4** | Matchmaking / stock tournaments (optional) | Scope |

(Credit economy, packs, and CloudKit currency sync are **out of scope**.)

---

## 11. Risks

1. **Fairness perception** online — disclose loadouts.  
2. **Per-car merge** performance.  
3. **App Review** — gameplay non-consumables must describe stat changes accurately.  
4. **SKU proliferation** — many $0.99 products to maintain in App Store Connect.  
5. **Bots / Grand Prix / limited fuel** — same as v1.0.

---

## 12. Open questions for Ian

1. **Hitbox:** Any part change `shipRadius` or visual-only scale?  
2. **Hull gating:** Exclusive mods for premium hulls, or all mods on all hulls?  
3. **Bots:** Stock only online? Aftermarket in solo?  
4. **Ammo:** Keep 5+5 fixed; only weapon *quality* mods?  
5. **Carve:** Confirm snowboard sliders only — not berm pocket carve?  
6. **Price:** Is uniform **$0.99** for every paid mod at launch OK, or tier different prices later while keeping non-consumable model?  
7. **Stacking ceiling:** Max lap-time swing online (1% vs 3%)?  
8. **Weapons slot timing:** With armor or fourth slot?  
9. **Series / Crash Out:** Armor vs `damageLightens`?

---

## 13. Visual assets

| File | Description |
|------|-------------|
| `docs/hull-mods/hangar-parts-mockup.png` | Parts tab — **$0.99** buy buttons, no Credits |
| `docs/hull-mods/ship-slots-diagram.png` | Slots + carve base |
| `docs/hull-mods/system-flow-diagram.png` | App Store → own → equip → race |
| `docs/hull-mods/synergy-combo-diagram.png` | **Cross-slot** combo (wing + jet + armor) |

---

## 14. References (code)

- `WARBLECore/Hulls.swift`, `WARBLE/HullStore.swift`, `WARBLE/HangarView.swift`, `WARBLE/WARBLE.storekit`
- `WARBLECore/TrackState.swift`, `OnlineWire.swift`, `OnlineVersions.swift`

---

*Document version: 1.1 — branch `cursor/hull-mods-plan-revise-894d`.*