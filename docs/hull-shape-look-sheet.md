# AstroCross hull shape look sheet

![Generated snowmobile / dune-buggy concept sheet](hull-shape-concept-sheet.png)

The redesign target is a planted, abstract snowmobile-bike / dune-buggy silhouette:

- narrow steering nose, like a fork or ski rather than a missile;
- broad rear haunches that make the ship feel settled on the course;
- visible side runner / suspension cues so it reads as a machine with stance;
- open cut-ins and mechanical gaps instead of one smooth pebble mass;
- enough asymmetry and utility to avoid fighter-jet wings.

The in-app editor lives in `Hull Shape Lab`. It is intentionally non-destructive: it edits a parametric silhouette recipe, previews four directions, persists the current recipe locally, and copies a paste-ready `silhouette` array. It does not change `WARBLECore/Ships.json` until a direction is chosen.

For an iPad-friendly version, open [`hull-shape-lab.html`](hull-shape-lab.html) directly in Safari. It is a single file with no build step: drag the white top-view points, drag the separate side-profile points for the nose/shoulder/mid/rear/tail tiers, orbit the live 3D port, adjust the silhouette, volume, and side-profile sliders, then use **Copy hull JSON**, **Download SVG**, or **Download JSON**. The side profile drives the 3D wall heights and tier transitions. Safari keeps the latest recipe locally on that device.

To open it during development, launch AstroCross with `-hullShapeLab`. In a TestFlight/sandbox build, use the `Hull Shape Lab` button in the garage tools.

The four starting directions are:

- **Trail Bike** — narrow fork and planted hips;
- **Dune Buggy** — broad cage and the most utility;
- **Snow Runner** — long nose and runner-led stance;
- **Scrambler** — short, chunky, playful proportions.

Once a direction is selected, the next design pass should add the matching 3D language: exposed runner/suspension pieces, a low center body, and a smaller canopy. The existing physics and collision circle can remain unchanged.
