# Bristler width fix (Ian 2026-12-29)

Post–PR #193 feedback: the redesigned stadium was too narrow and borderline broken.

| | SVG |
|---|---|
| Before (PR #193 layout) | [`before.svg`](before.svg) |
| After (sim v152) | [`after.svg`](after.svg) |

Changes in `ProfessionalLayouts.swift`:

- `stadiumLane` half-width **0.52** (catalog default **0.45**)
- Straights **8.4** m, corner radius **1.5** m (was 7.2 / 1.25)
- Rhythm pockets depth **0.18**, width **1.35** (less pinch than defaults on a tight box)