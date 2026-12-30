# Built-in track layout comparison (2026-12-29 professional redesign)

Overview grids: [`before/_overview.svg`](before/_overview.svg) (legacy builder exports from `main`) vs [`after/_overview.svg`](after/_overview.svg) (`ProfessionalLayouts.swift`).

| Track | Auto laps (new) | Lap length (new, approx) | Kept | Simplified |
|---|---:|---:|---|---|
| berbymedo | 4 | 39.7 | Bowl jumps, warp pads | Shorter oval bowl, fewer painted berms |
| bozo | 4 | 41.5 | Bridge crossing, hairpins | Cleaner loop + bridge sequence |
| bristler | 4 | ~42 | Three rhythm boxes | Stadium lane widened (`stadiumLane`); see [`bristler-width/`](bristler-width/) |
| claw | 4 | 35.7 | Back-straight chicane, rhythm | One rhythm section on main straight |
| command | 4 | 38.3 | High-speed oval | Fewer kinks, even corner radii |
| croikey | 4 | 40.6 | Hairpin snake | Five readable hairpins + drag |
| crossover | 4 | 36.1 | Figure-eight bridge | Symmetric long lobes |
| floopfinity | 4 | 41.9 | Stacked bridge hairpins | Fewer pieces, clearer tiers |
| gatepick | 4 | 40.9 | Gate islands | Three gates, one carousel |
| iansmaze | 4 | 35.4 | Berm flow circuit | ~10-piece loop vs 30+ builder pieces |
| itzakadoozie | 5 | 35.4 | Berm circuit | Smooth corners, no micro-radii |
| koru | 4 | 41.0 | Hairpin chain | Shorter serpent layout |
| kraken | 4 | 35.3 | Stadium oval | Clean four-turn oval |
| ladylamp | 4 | 35.3 | Pylon islands on straight | Smooth oval; **fixes guest ping parity** |
| lasso | 5 | 35.1 | Bridged loop | Shorter loop leg, wider corners |
| meollow | 4 | 35.4 | Ride-line jump on straight | Single ride line, simple oval |
| omega | 4 | 36.3 | Technical loop | ~10 pieces vs 54-piece export |
| outerbowl | 4 | ~38 | Slingshot pad, flick | Two sweepers + chicane (autopilot-safe) |
| oval | 7 | 15.3 | Physics test pieces 0 & 4 | Pinned test layout (unchanged role) |
| pinwheel | 4 | 37.3 | Counter-flick corners | Regular pinwheel rhythm |
| ribbon | 4 | 37.6 | Rock island | S-bends + split straight |
| serpent | 4 | 41.5 | Hairpin snake + rhythm | Six hairpins, flex rhythm on piece 0 |
| sharkbait | 4 | 35.9 | Teeth on straights | Shorter maze |
| shaveice | 4 | 36.1 | Figure-eight bridge | Same family as crossover |
| snapback | 4 | 35.1 | 180 snap + carousel | Short drag strip layout |
| soggygram | 4 | 35.7 | Stadium oval | Matches soggy theme without clutter |
| treblecliffs | 4 | 35.8 | Cliff slopes | Climb/spiral in fewer pieces |
| warble | 4 | 36.1 | Long bridge course | Shorter warble without nested noise |
| warpular | 4 | 35.8 | Loop + warp pads | Lasso family with time warps |
| wedge | 5 | 35.1 | Square + sweeper + hairpin | Three deliberate corners |
| wetzel | 4 | 36.3 | Berm circuit | Flowing 10-piece loop |
| whoopyard | 4 | 38.0 | Pad + rock + hairpin | Chicane without rhythm jumps |
| wigglywoo | 4 | 36.1 | Figure-eight bridge | Crossover cousin |

**Leaderboards:** Best-lap Game Center boards (`astrocross.bestlap.<id>`) are per-track. Shorter laps invalidate cross-era comparisons; pilots need a new simulation epoch (bumps to **simulation 149**) or separate board IDs if you want to keep old records.

**Online:** `OnlineVersions.simulationVersion` → **149** (format still **101**).