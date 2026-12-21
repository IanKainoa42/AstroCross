import WARBLECore
import SwiftUI
import UIKit

struct TouchControls: View {
    enum Loadout: Equatable {
        case ship
        case racer
    }

    @Binding var torque: Double
    @Binding var thrust: Bool
    @Binding var brake: Bool
    @Binding var fire: Bool
    /// The tractor beam, on while held. `fire` is the bump bolt; on the circuit the two
    /// take the pads by thrust.
    @Binding var rope: Bool
    /// The pad coasts instead of burns: see `TrackSession.pads`.
    @AppStorage("autoThrust") private var autoThrust = false
    let largeControls: Bool
    let leftHanded: Bool
    /// The court's frame in global coordinates. The pads live in the margins
    /// either side of it: a thumb never has to reach past the court's edge
    /// and never covers the play.
    let arenaFrame: CGRect
    /// The whole window in global coordinates, safe-area insets included.
    /// The steering strip is laid out against this rather than against the
    /// view's own bounds: the pads sit inside the safe area and under the
    /// HUD, which put the strip's outer and bottom edges 60-odd points in
    /// from the screen's -- dead space right where a landscape thumb rests.
    let windowFrame: CGRect
    /// What the pads are flying. Both fly the same ship; on the circuit the
    /// beam and cannon pads fire the angled thrusters instead. The same
    /// four thumb positions serve both, so nobody hunts for a trigger that
    /// does nothing.
    var loadout: Loadout = .ship
    /// Off the line the bolt and rope are cold (`weaponsColdSeconds`): their
    /// pads dim and show a lock, so a dead press reads as the rule, not a bug.
    var weaponsLocked = false
    /// The beam has hold of something: the pad stays lit while held.
    var ropeAttached = false
    /// Bolts and lasso casts the pilot has left this race (five each), shown
    /// as a small count badge on each weapon pad.
    var boltAmmo = CarState.raceAmmo
    var lassoAmmo = CarState.raceAmmo
    /// Online the pad always burns while held (OnlineInputRules).
    var online = false
    private var coasts: Bool { autoThrust && !online }

    @State private var leftPressed = false
    @State private var rightPressed = false
    @State private var thrustPressed = false
    @State private var brakePressed = false
    @State private var firePressed = false
    @State private var tractorPressed = false
    /// Ian places the pads himself: Settings → Arrange Touch Controls, or
    /// Arrange Pads on the pause card, then drag them. Offsets from the drawn
    /// default, in points, per pad.
    @AppStorage("arrangePads") private var arranging = false
    /// The pad size the arrange banner flips; the race reads it as
    /// `largeControls`.
    @AppStorage("largeControls") private var largePadsSetting = false
    /// Bumped whenever the default layout changes shape, so old drags do not
    /// stack on pads that have moved.
    @AppStorage("padOffsets3") private var padOffsetsData = Data()

    /// Where Ian dragged the pads on the Mac window (build 34, ~1323x1000 pt, 262 pt engine
    /// margin); the layout math below is the anchor, these ride on top after scaling to the
    /// current window (x by engine-margin width, y by height). Saved drags stack on these.
    private static let bakedReference = CGSize(width: 262, height: 1000)
    /// Steering is deliberately absent: its baked drag pushed the strip 129 pt
    /// inboard, which vacated the outer bottom corner -- exactly where a
    /// landscape thumb rests. The strip is anchored to that corner instead.
    private static let bakedOffsets: [String: CGSize] = [
        "tractor": CGSize(width: -109, height: -303),
        "fire": CGSize(width: -49, height: -280),
        "thrust": CGSize(width: -123, height: -246),
    ]
    @State private var dragging: [String: CGSize] = [:]
    /// Where each pad actually landed on the glass, measured after every
    /// offset is applied. A drag is committed against this, so a pad can
    /// never be flung somewhere the pilot cannot reach it again.
    @State private var padFrames: [String: CGRect] = [:]

    /// A margin narrower than this cannot hold a pad; the old full-bleed
    /// split (steer left, engine right) takes over, as on a portrait phone.
    private let minimumMargin: CGFloat = 60

    /// The circuit needs two different grips. A phone is held in the hands
    /// with thumbs close to the lower corners; a slab -- an iPad, or an
    /// iPhone Duo opened out -- is wide enough for the steering and engine
    /// clusters to sit apart without covering the racing line. The rule is
    /// `ArenaLayout.holdsLikeAPad`, on the window's size: a Duo changes grip
    /// when it folds, so the idiom cannot say. (The app requires full
    /// screen, so Split View never shrinks an iPad's window.)
    private func holdsLikeAPad(_ geometry: GeometryProxy) -> Bool {
        ArenaLayout.holdsLikeAPad(Self.windowFrame(in: geometry).size)
    }

    /// The window a `GeometryReader` sits in, insets added back on.
    static func windowFrame(in geometry: GeometryProxy) -> CGRect {
        let safe = geometry.frame(in: .global)
        let insets = geometry.safeAreaInsets
        return CGRect(
            x: safe.minX - insets.leading,
            y: safe.minY - insets.top,
            width: safe.width + insets.leading + insets.trailing,
            height: safe.height + insets.top + insets.bottom
        )
    }

    var body: some View {
        GeometryReader { geometry in
            let local = geometry.frame(in: .global)
            let leftMargin = max(0, arenaFrame.minX - local.minX)
            let rightMargin = max(0, local.maxX - arenaFrame.maxX)
            let steeringWidth = leftHanded ? rightMargin : leftMargin
            let engineWidth = leftHanded ? leftMargin : rightMargin
            // The margin pads run from the glass to the map's wall, so that
            // is the column to measure, not the safe area's share of it: the
            // Duo's outer screen keeps 84 pt clear on its island side, which
            // left 52 pt beside the map and fell through to the full-bleed
            // grid with the steering zone over half the lap.
            let window = windowFrame.isEmpty ? local : windowFrame
            let leftColumn = max(0, arenaFrame.minX - window.minX)
            let rightColumn = max(0, window.maxX - arenaFrame.maxX)
            let steeringColumn = leftHanded ? rightColumn : leftColumn
            let engineColumn = leftHanded ? leftColumn : rightColumn
            if holdsLikeAPad(geometry) {
                stationLayout(local: local)
            } else if steeringColumn >= minimumMargin, engineColumn >= minimumMargin {
                marginLayout(
                    local: local,
                    steeringWidth: steeringWidth,
                    engineWidth: engineWidth
                )
            } else {
                fullBleedLayout
            }
        }
        .overlay(alignment: .top) {
            if arranging { arrangeBanner }
        }
        .accessibilityElement(children: .contain)
        .onDisappear { clearInput() }
    }

    // MARK: Station layout (iPad, iPhone Duo open)

    /// A slab gets two explicit lower-corner stations instead of scaled-up
    /// phone pads. The open space between them keeps the whole lap legible,
    /// while both stations remain comfortably reachable from the bezel.
    private func stationLayout(local: CGRect) -> some View {
        let window = windowFrame.isEmpty ? local : windowFrame
        let edge: CGFloat = 26
        let steeringSize = CGSize(
            width: min(460, max(350, window.width * 0.30)),
            height: min(310, max(240, window.height * 0.38))
        )
        let engineSize = CGSize(width: 174, height: 178)
        let retroSize = CGSize(width: 146, height: 118)
        let slop: CGFloat = 18
        let steeringX = leftHanded ? window.maxX - local.minX - edge - steeringSize.width : edge
        let engineX = leftHanded ? edge + engineSize.width / 2 : window.maxX - local.minX - edge - engineSize.width / 2
        let engineY = window.maxY - local.minY - edge - engineSize.height / 2
        let retroY = engineY - engineSize.height / 2 - 18 - retroSize.height / 2
        // The second angled thruster sits beside the first, toward the middle.
        let innerX = engineX + (leftHanded ? 1 : -1) * (retroSize.width + 14)

        return ZStack(alignment: .topLeading) {
            // Same pad ids as the phone's margin layout, so Arrange works
            // here too, but the drags are saved under the station grip: a
            // Duo folds from one grip to the other, and a drag clamped to
            // the open window can put a pad off the closed one.
            placeable("steering", scale: .zero, grip: .station) {
                steeringPad(chrome: steeringSize)
                    .frame(width: steeringSize.width, height: steeringSize.height)
            }
            .position(
                x: steeringX + steeringSize.width / 2,
                y: window.maxY - local.minY - edge - steeringSize.height / 2
            )
            placeable("thrust", scale: .zero, grip: .station) {
                ControlZone(
                    icon: coasts ? "pause.fill" : "arrowtriangle.up.fill", label: coasts ? "Coast" : "Thrust", identifier: "thrust-control", tint: .green,
                    active: thrustPressed, chrome: engineSize, bottomPadding: 0,
                    pressChanged: setThrustPressed
                )
                .frame(width: engineSize.width + slop, height: engineSize.height + slop)
            }
            .position(x: engineX, y: engineY)
            if loadout == .racer {
                // Each thruster pad on its own side: the left one to the left.
                placeable("fire", scale: .zero, grip: .station) {
                    veerPad(left: leftHanded, chrome: retroSize, bottomPadding: 0)
                        .frame(width: retroSize.width + slop, height: retroSize.height + slop)
                }
                .position(x: engineX, y: retroY)
                placeable("tractor", scale: .zero, grip: .station) {
                    veerPad(left: !leftHanded, chrome: retroSize, bottomPadding: 0)
                        .frame(width: retroSize.width + slop, height: retroSize.height + slop)
                }
                .position(x: innerX, y: retroY)
                placeable("brake", scale: .zero, grip: .station) {
                    brakePad(chrome: retroSize)
                        .frame(width: retroSize.width + slop, height: retroSize.height + slop)
                }
                .position(x: engineX, y: retroY - retroSize.height - 14)
            } else {
            ControlZone(
                icon: loadout == .racer ? "arrow.uturn.backward.circle.fill" : "arrow.down.to.line.compact",
                label: loadout == .racer ? "Retro burn" : "Tractor beam",
                identifier: "tractor-control",
                tint: loadout == .racer ? .red : .purple,
                active: tractorPressed, chrome: retroSize, bottomPadding: 0,
                pressChanged: setTractorPressed
            )
            .frame(width: retroSize.width + slop, height: retroSize.height + slop)
            .position(x: engineX, y: retroY)
            if loadout == .ship {
                ControlZone(
                    icon: "bolt.fill", label: "Fire", identifier: "fire-control", tint: .yellow,
                    active: firePressed, chrome: retroSize, bottomPadding: 0,
                    pressChanged: setFirePressed
                )
                .frame(width: retroSize.width + slop, height: retroSize.height + slop)
                .position(x: engineX, y: retroY - retroSize.height - 14)
            }
            }
        }
    }

    // MARK: Margin layout

    /// Ian's drawing. Steering owns the whole strip outside the far wall,
    /// L and R halves, full height. On the engine side a thumb cluster
    /// climbs from the bottom corner: thrust sits on the ground with its
    /// inner edge on the wall, the tractor pad directly above it straddling
    /// the wall, and fire up and out toward the screen corner.
    private func marginLayout(local: CGRect, steeringWidth: CGFloat, engineWidth: CGFloat) -> some View {
        let wall = leftHanded ? arenaFrame.minX - local.minX : arenaFrame.maxX - local.minX
        let edge: CGFloat = 6
        let gap: CGFloat = 10
        let slop: CGFloat = 16
        let bottom = local.height - edge
        let bakedScale = CGSize(
            width: min(1, engineWidth / Self.bakedReference.width),
            // Phones (~430 pt tall) keep the pads on the floor; the lift grows with the window.
            height: min(1, max(0, local.height - 400) / (Self.bakedReference.height - 400))
        )
        let thrust = thrustChrome
        let fire = fireChrome

        // Measured outward from the wall (positive = away from the court).
        let thrustOut = thrust.width / 2 + edge
        var tractorOut = fire.width / 2 + edge
        var fireOut = tractorOut + fire.width + gap
        let farthest = engineWidth - edge - fire.width / 2
        if fireOut > farthest {
            fireOut = farthest
            tractorOut = min(tractorOut, fireOut - fire.width - gap)
        }
        let sign: CGFloat = leftHanded ? -1 : 1
        // The racer's two weapon pads, side by side on the floor; they shrink
        // to a column too narrow for two of them (below).
        var veer = fire
        var thrustX = wall + sign * thrustOut
        var tractorX = wall + sign * tractorOut
        var fireX = wall + sign * fireOut

        // The safe area stops short of the glass. Thrust's zone runs on down to
        // it, the drawn pad staying put, so a thumb in the corner under the
        // pad still burns -- steering already reaches the glass.
        let window = windowFrame.isEmpty ? local : windowFrame
        let thrustFloor = max(0, window.maxY - local.maxY) + edge
        var thrustY = bottom - (thrust.height + slop) / 2 + thrustFloor / 2
        let thrustTop = bottom - thrust.height
        var tractorY = thrustTop - gap - (fire.height + slop) / 2
        var fireY = thrustTop + 12 - (fire.height + slop) / 2
        var brakeY = thrustY - thrust.height / 2 - gap - (fire.height + slop) / 2

        // The racer: the angled thrusters on the floor, one down and left of
        // thrust and one down and right, the way each one blows. Thrust sits
        // over the gap between them.
        if loadout == .racer {
            // The whole triangle lives in the side column the map leaves free:
            // the outer pad against the glass, the inner one a pad over.
            // Thrust is the main button, low in the middle; the small veer pads
            // spread to the column's two bottom corners either side of it.
            let glassOut = engineWidth + (leftHanded ? local.minX - window.minX : window.maxX - local.maxX)
            // Two pads need their width twice over plus 10 pt either side
            // and 4 between. A fifth of an iPhone is just enough; a fifth of
            // the Duo's outer screen (136 pt) is not, and the two zones lay
            // half over each other, so the pads shrink to the column instead.
            let veerFit = min(1, (glassOut - 24) / (2 * fire.width))
            veer = CGSize(width: fire.width * veerFit, height: fire.height * veerFit)
            let outerOut = glassOut - 10 - veer.width / 2
            let innerOut = 10 + veer.width / 2
            // "tractor" draws the left thruster, "fire" the right: the inner pad
            // is on the left for a right thumb, on the right for a left.
            tractorX = wall + sign * (leftHanded ? outerOut : innerOut)
            fireX = wall + sign * (leftHanded ? innerOut : outerOut)
            thrustX = wall + sign * (innerOut + outerOut) / 2
            let veerY = window.maxY - local.minY - 10 - (veer.height + slop) / 2
            tractorY = veerY
            fireY = veerY
            thrustY = veerY - veer.height / 2 - 2 - thrust.height / 2
            brakeY = thrustY - thrust.height / 2 - gap - (fire.height + slop) / 2
        }

        // Steering owns the screen's outer bottom corner, from the glass to the
        // wall of the map's column and a little over half the screen tall, with
        // its outer and bottom edges on the screen's own edges -- not the safe
        // area's. It stops at the wall so the lap is never under it.
        let naturalSpan = steeringWidth + (leftHanded ? window.maxX - local.maxX : local.minX - window.minX)
        let steeringSpan = max(naturalSpan, min(260, window.width * 0.30))
        let steeringHeight = max(170, window.height * 0.55)
        let steeringX = (leftHanded ? window.maxX - steeringSpan : window.minX) - local.minX
        let steeringY = window.maxY - local.minY - steeringHeight

        return ZStack(alignment: .topLeading) {
            placeable("steering", scale: bakedScale) {
                steeringPad(chrome: CGSize(width: steeringSpan - 8, height: steeringHeight - 8))
                    .frame(width: steeringSpan, height: steeringHeight)
            }
            .offset(x: steeringX, y: steeringY)
            // Each thruster pad on its own side of the screen: the inner pad
            // is the left thruster for a right thumb, the right for a left.
            placeable("tractor", scale: bakedScale) {
                Group {
                    if loadout == .racer {
                        veerPad(left: !leftHanded, chrome: veer, bottomPadding: 0)
                            .frame(width: veer.width + slop, height: veer.height + slop)
                    } else {
                        tractorPad(chrome: fire)
                            .frame(width: fire.width + slop, height: fire.height + slop)
                    }
                }
            }
            .position(x: tractorX, y: tractorY)
            if loadout == .racer {
                placeable("fire", scale: bakedScale) {
                    veerPad(left: leftHanded, chrome: veer, bottomPadding: 0)
                        .frame(width: veer.width + slop, height: veer.height + slop)
                }
                .position(x: fireX, y: fireY)
            } else {
                placeable("fire", scale: bakedScale) {
                    ControlZone(
                        icon: "bolt.fill", label: "Fire", identifier: "fire-control", tint: .yellow,
                        active: firePressed, chrome: fire, bottomPadding: 0,
                        pressChanged: setFirePressed
                    )
                    .frame(width: fire.width + slop, height: fire.height + slop)
                }
                .position(x: fireX, y: fireY)
            }
            placeable("thrust", scale: bakedScale) {
                ControlZone(
                    icon: coasts ? "pause.fill" : "arrowtriangle.up.fill", label: coasts ? "Coast" : (loadout == .racer ? "Boost" : "Thrust"), identifier: "thrust-control", tint: .green,
                    active: thrustPressed, chrome: thrust, bottomPadding: loadout == .racer ? 0 : thrustFloor,
                    pressChanged: setThrustPressed
                )
                // The racer's veer pads own the floor under thrust.
                .frame(width: thrust.width + slop, height: thrust.height + slop + (loadout == .racer ? 0 : thrustFloor))
            }
            .position(x: thrustX, y: thrustY)
            if loadout == .racer {
                placeable("brake", scale: bakedScale) {
                    brakePad(chrome: fire)
                        .frame(width: fire.width + slop, height: fire.height + slop)
                }
                .position(x: thrustX, y: brakeY)
            }
        }
    }

    /// Over every layout while arranging: what to do, and the ways out.
    private var arrangeBanner: some View {
        HStack(spacing: 10) {
            Text("DRAG THE PADS")
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.7))
            arrangeChip(largePadsSetting ? "SIZE: LARGE" : "SIZE: STANDARD", identifier: "pad-size-inline") {
                largePadsSetting.toggle()
            }
            arrangeChip("RESET", identifier: "reset-pads-inline") {
                padOffsets = [:]
                dragging = [:]
            }
            arrangeChip("DONE", identifier: "finish-arranging") {
                dragging = [:]
                arranging = false
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Capsule().fill(Color.black.opacity(0.55)))
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
    }

    // MARK: Placing pads by hand

    private var padOffsets: [String: CGSize] {
        get {
            guard let raw = try? JSONDecoder().decode([String: [Double]].self, from: padOffsetsData) else { return [:] }
            return raw.compactMapValues { $0.count == 2 ? CGSize(width: $0[0], height: $0[1]) : nil }
        }
        nonmutating set {
            let raw = newValue.mapValues { [Double($0.width), Double($0.height)] }
            padOffsetsData = (try? JSONEncoder().encode(raw)) ?? Data()
        }
    }

    /// While arranging, the pad stops taking presses and can be dragged
    /// anywhere on the glass; its offset from the drawn default persists.
    /// The commit is clamped to the window, so a pad the pilot shoves at the
    /// edge stops at the edge instead of disappearing off it -- the layout is
    /// shipped to everyone, and a stranger who loses a pad has no way back.
    /// Which grip a saved drag belongs to. Phone drags keep the bare pad id
    /// they always had; station drags are filed under `station.<id>`.
    private enum Grip {
        case phone, station

        func key(_ id: String) -> String {
            switch self {
            case .phone: id
            case .station: "station." + id
            }
        }
    }

    private func placeable<Pad: View>(_ id: String, scale: CGSize, grip: Grip = .phone, @ViewBuilder _ pad: () -> Pad) -> some View {
        // The racer's three pads are one triangle: they share a lift and take
        // no sideways bake, or the thrusters slide out from under thrust.
        // The racer's pads sit in the map's side column by the layout math
        // alone; the Mac bake belongs to the old floating cluster.
        let raw = loadout == .racer ? .zero : Self.bakedOffsets[id] ?? .zero
        let baked = CGSize(width: raw.width * scale.width, height: raw.height * scale.height)
        let key = grip.key(id)
        let saved = padOffsets[key] ?? .zero
        let live = dragging[id] ?? .zero
        let applied = CGSize(
            width: baked.width + saved.width + live.width,
            height: baked.height + saved.height + live.height
        )
        return pad()
            .allowsHitTesting(!arranging)
            .overlay {
                if arranging {
                    RoundedRectangle(cornerRadius: 20)
                        .stroke(Color.white.opacity(0.7), style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                        .contentShape(Rectangle())
                        .gesture(
                            // Global, not local: the pad moves under the finger, so
                            // a local translation fights the offset and jitters.
                            DragGesture(coordinateSpace: .global)
                                .onChanged { dragging[id] = $0.translation }
                                .onEnded { value in
                                    let proposed = CGSize(
                                        width: saved.width + value.translation.width,
                                        height: saved.height + value.translation.height
                                    )
                                    var offsets = padOffsets
                                    offsets[key] = onGlass(proposed, id: id, baked: baked)
                                    padOffsets = offsets
                                    dragging[id] = nil
                                }
                        )
                }
            }
            .offset(x: applied.width, y: applied.height)
            // Measured outside the offset, so this is the pad's anchor: where it
            // sits with no offset at all. Inside it, the reader saw the moved pad
            // and `onGlass` counted the offset twice, snapping the drop elsewhere.
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onChange(of: proxy.frame(in: .global), initial: true) { _, frame in
                            padFrames[id] = frame
                        }
                }
            }
    }

    /// Pulls a proposed offset back until the pad sits inside the window.
    /// `padFrames` holds the pad's anchor -- its frame with no offset on --
    /// so everything here is arithmetic on that. A pad larger than the
    /// window (the steering strip on a small phone) is held covering it
    /// rather than squeezed inside it.
    private func onGlass(_ proposed: CGSize, id: String, baked: CGSize) -> CGSize {
        guard let measured = padFrames[id], !windowFrame.isEmpty else { return proposed }
        let anchor = CGPoint(x: measured.minX, y: measured.minY)
        let lowX = windowFrame.maxX - measured.width
        let lowY = windowFrame.maxY - measured.height
        let x = min(
            max(anchor.x + baked.width + proposed.width, min(windowFrame.minX, lowX)),
            max(windowFrame.minX, lowX)
        )
        let y = min(
            max(anchor.y + baked.height + proposed.height, min(windowFrame.minY, lowY)),
            max(windowFrame.minY, lowY)
        )
        return CGSize(width: x - anchor.x - baked.width, height: y - anchor.y - baked.height)
    }

    /// A small capsule for the arrange banner. Nothing else on the pads is a
    /// button, so it carries its own look rather than a shared style.
    private func arrangeChip(
        _ title: String,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Capsule().fill(Color.white.opacity(0.18)))
                .overlay(Capsule().stroke(Color.white.opacity(0.45), lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }

    /// How far the steering strip reaches back over the wall into the court.
    /// The margin alone is a narrow ribbon on a phone -- about 150 pt of pad --
    /// and a thumb rolling left and right wants a much broader landing area
    /// than that, so the strip reaches well past the wall. It is the faintest
    /// pad on the screen and sits in the bottom corner, so the court it covers
    /// is court the ball is rarely in.
    private let steeringReach: CGFloat = 190

    private func steeringPad(chrome: CGSize) -> some View {
        return ZStack {
            RoundedRectangle(cornerRadius: 26)
                .fill(padWash(tint: .cyan, active: leftPressed || rightPressed))
                .frame(width: chrome.width, height: chrome.height)
            steeringSeam
                .frame(width: seamWidth, height: max(0, chrome.height - 48))
            steeringSlider(width: max(120, chrome.width - 28))
                .frame(width: chrome.width, height: chrome.height)
                .allowsHitTesting(false)
            SteeringCapture(
                onTorque: { torque = $0 },
                onActive: { left, right in leftPressed = left; rightPressed = right }
            )
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Steer")
        .accessibilityValue(leftPressed ? "Rotating left" : rightPressed ? "Rotating right" : "Idle")
        .accessibilityIdentifier("steering-control")
    }

    /// The racer's two weapon pads. They sit where the angled thrusters
    /// did, so `left` still only says which of the two slots this is.
    private func veerPad(left: Bool, chrome: CGSize, bottomPadding: CGFloat) -> some View {
        ControlZone(
            icon: weaponsLocked ? "lock.fill" : left ? "bolt.fill" : "dot.radiowaves.forward",
            label: left ? "Bump bolt" : "Tractor beam",
            identifier: left ? "bolt-control" : "rope-control",
            tint: left ? .yellow : .purple,
            active: left ? firePressed : tractorPressed || ropeAttached,
            chrome: chrome, bottomPadding: bottomPadding,
            pressChanged: left ? setFirePressed : setTractorPressed
        )
        .overlay(alignment: .topTrailing) {
            if loadout == .racer {
                AmmoBadge(count: left ? boltAmmo : lassoAmmo, tint: left ? .yellow : .purple, face: min(chrome.width, chrome.height) * 0.86)
                    .allowsHitTesting(false)
            }
        }
        .opacity(weaponsLocked || (left ? boltAmmo : lassoAmmo) <= 0 ? 0.45 : 1)
        .animation(.easeOut(duration: 0.25), value: weaponsLocked)
        .accessibilityValue("\(left ? boltAmmo : lassoAmmo) left")
    }

    private func tractorPad(chrome: CGSize) -> some View {
        ControlZone(
            icon: loadout == .racer ? "arrow.uturn.backward.circle.fill" : "arrow.down.to.line.compact",
            label: loadout == .racer ? "Retro burn" : "Tractor beam",
            identifier: "tractor-control",
            tint: loadout == .racer ? .red : .purple,
            active: tractorPressed, chrome: chrome, bottomPadding: 12,
            pressChanged: setTractorPressed
        )
    }

    /// A dedicated retro pad lets a pilot slow down while still lining up a
    /// bolt or rope; it is never hidden behind a weapon action.
    private func brakePad(chrome: CGSize) -> some View {
        ControlZone(
            icon: "arrow.down.to.line.compact", label: "Brake", identifier: "brake-control", tint: .red,
            active: brakePressed, chrome: chrome, bottomPadding: 0,
            pressChanged: setBrakePressed
        )
    }

    // MARK: Full-bleed fallback

    private var fullBleedLayout: some View {
        HStack(spacing: 0) {
            if leftHanded {
                thrustZone
                neutralGap
                steeringZones
            } else {
                steeringZones
                neutralGap
                thrustZone
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The seam between the two halves of the steering strip. Which side of it
    /// a thumb lands on decides which way the ship turns, so unlike the rest of
    /// the chrome it does not dissolve sideways -- it is a hairline, and it
    /// only fades out at its two ends so it still reads as part of the wash.
    private let seamWidth: CGFloat = 1.5

    private var steeringSeam: some View {
        Capsule()
            .fill(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: Color.cyan.opacity(leftPressed || rightPressed ? 0.34 : 0.24),
                              location: 0.5),
                        .init(color: .clear, location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .allowsHitTesting(false)
    }

    /// A dead strip down the middle so a stray thumb over the arena does nothing.
    private var neutralGap: some View {
        Color.clear.frame(width: largeControls ? 24 : 36)
    }

    private var steeringZones: some View {
        ZStack(alignment: .center) {
            RoundedRectangle(cornerRadius: 24)
                .fill(padWash(tint: .cyan, active: leftPressed || rightPressed))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(12)
            steeringSeam
                .frame(width: seamWidth)
                .padding(.vertical, 32)
            steeringSlider(width: min(340, steeringChrome.width * 2 - 24))
                .allowsHitTesting(false)
            SteeringCapture(
                onTorque: { torque = $0 },
                onActive: { left, right in leftPressed = left; rightPressed = right }
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Steer")
        .accessibilityValue(leftPressed ? "Rotating left" : rightPressed ? "Rotating right" : "Idle")
        .accessibilityIdentifier("steering-control")
    }

    /// Fire over thrust, and the beam over fire, all for the one thumb.
    private var thrustZone: some View {
        VStack(spacing: 0) {
            if loadout == .racer {
                HStack(spacing: 0) {
                    veerPad(left: true, chrome: fireChrome, bottomPadding: 14)
                    veerPad(left: false, chrome: fireChrome, bottomPadding: 14)
                }
                brakePad(chrome: fireChrome)
            } else {
                tractorPad(chrome: fireChrome)
                ControlZone(
                    icon: "bolt.fill", label: "Fire", identifier: "fire-control", tint: .yellow,
                    active: firePressed, chrome: fireChrome, pressChanged: setFirePressed
                )
            }
            ControlZone(
                icon: coasts ? "pause.fill" : "arrowtriangle.up.fill", label: coasts ? "Coast" : (loadout == .racer ? "Boost" : "Thrust"), identifier: "thrust-control", tint: .green,
                active: thrustPressed, chrome: thrustChrome, pressChanged: setThrustPressed
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Shared

    private func steeringSlider(width totalWidth: CGFloat) -> some View {
        let maxOffset: CGFloat = totalWidth / 2 - 16
        // Torque: +1 is left, -1 is right
        let currentOffset: CGFloat = CGFloat(-torque) * maxOffset
        let isPegged = abs(torque) >= 0.98
        let active = abs(torque) > 0.02

        return ZStack {
            Capsule()
                .fill(Color.white.opacity(0.12))
                .frame(width: totalWidth, height: 6)

            Rectangle()
                .fill(Color.white.opacity(0.35))
                .frame(width: 2, height: 16)

            HStack {
                Image(systemName: "chevron.left")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Color.cyan.opacity(leftPressed ? 0.95 : 0.4))
                Spacer()
                Text("STEER")
                    .font(.system(size: 9, weight: .heavy, design: .monospaced))
                    .tracking(2.5)
                    .foregroundStyle(Color.cyan.opacity(active ? 0.85 : 0.35))
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Color.cyan.opacity(rightPressed ? 0.95 : 0.4))
            }
            .frame(width: totalWidth)
            .offset(y: -24)

            Capsule()
                .fill(Color.cyan.opacity(active ? (isPegged ? 1.0 : 0.9) : 0.3))
                .frame(width: isPegged ? 30 : 22, height: 12)
                .shadow(color: Color.cyan.opacity(active ? 0.85 : 0), radius: isPegged ? 8 : 4)
                .offset(x: currentOffset)
                .animation(.easeOut(duration: 0.08), value: torque)
        }
    }

    private var steeringChrome: CGSize {
        largeControls ? CGSize(width: 144, height: 144) : CGSize(width: 120, height: 124)
    }
    /// The racer's pads are small enough that the triangle fits in the map's
    /// side column; the ship loadout keeps its big stacked pads.
    private var thrustChrome: CGSize {
        if loadout == .racer {
            return largeControls ? CGSize(width: 132, height: 132) : CGSize(width: 120, height: 120)
        }
        return largeControls ? CGSize(width: 148, height: 164) : CGSize(width: 126, height: 142)
    }
    private var fireChrome: CGSize {
        if loadout == .racer {
            return largeControls ? CGSize(width: 82, height: 84) : CGSize(width: 72, height: 74)
        }
        return largeControls ? CGSize(width: 116, height: 130) : CGSize(width: 98, height: 108)
    }

    private func setThrustPressed(_ pressed: Bool) {
        if pressed != thrustPressed {
            pressed ? FeedbackCenter.shared.controlPressed() : FeedbackCenter.shared.controlReleased()
        }
        thrustPressed = pressed
        thrust = pressed
    }

    private func setBrakePressed(_ pressed: Bool) {
        if pressed != brakePressed {
            pressed ? FeedbackCenter.shared.controlPressed() : FeedbackCenter.shared.controlReleased()
        }
        brakePressed = pressed
        brake = pressed
    }

    private func setFirePressed(_ pressed: Bool) {
        if pressed != firePressed {
            pressed ? FeedbackCenter.shared.controlPressed() : FeedbackCenter.shared.controlReleased()
        }
        firePressed = pressed
        fire = pressed
    }

    private func setTractorPressed(_ pressed: Bool) {
        if pressed != tractorPressed {
            pressed ? FeedbackCenter.shared.controlPressed() : FeedbackCenter.shared.controlReleased()
        }
        tractorPressed = pressed
        rope = pressed
    }

    private func clearInput() {
        leftPressed = false
        rightPressed = false
        thrustPressed = false
        brakePressed = false
        firePressed = false
        tractorPressed = false
        torque = 0
        thrust = false
        brake = false
        fire = false
        rope = false
    }
}

/// A pad has no outline any more. It is a wash that is brightest in the middle
/// and has reached nothing well before its own edge, so it dissolves into the
/// court instead of drawing a box on top of it. Holding warms the middle and
/// blooms the icon; it never draws a ring, because the ring was the thing that
/// kept catching the eye mid-rally.
fileprivate func padWash(tint: Color, active: Bool) -> EllipticalGradient {
    EllipticalGradient(
        stops: [
            .init(color: tint.opacity(active ? 0.16 : 0.09), location: 0),
            .init(color: tint.opacity(active ? 0.09 : 0.045), location: 0.55),
            .init(color: .clear, location: 1)
        ],
        center: .center,
        startRadiusFraction: 0,
        endRadiusFraction: 0.62
    )
}

private struct ControlZone: View {
    let icon: String
    let label: String
    let identifier: String
    let tint: Color
    let active: Bool
    let chrome: CGSize
    var bottomPadding: CGFloat = 14
    let pressChanged: ((Bool) -> Void)?

    private var iconSize: CGFloat {
        chrome.height >= 160 ? 42 : chrome.height >= 120 ? 34 : chrome.height >= 90 ? 30 : 24
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            // Holding anywhere in the zone tints all of it, so it is obvious that
            // the whole side is the control and not just the drawn pad. It has
            // to fall off the same way the pad does -- a flat fill over the zone
            // draws a hard square, which is the edge we just took off the pad.
            Rectangle()
                .fill(
                    EllipticalGradient(
                        stops: [
                            .init(color: tint.opacity(active ? 0.055 : 0), location: 0),
                            .init(color: .clear, location: 1)
                        ],
                        center: .center,
                        startRadiusFraction: 0,
                        endRadiusFraction: 0.72
                    )
                )
            // A round controller button: a lit face, a glowing rim, and a
            // press that sinks it and flares the glow (Ian, 2026-11-05).
            let face = min(chrome.width, chrome.height) * 0.86
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [tint.opacity(active ? 0.62 : 0.30), tint.opacity(active ? 0.30 : 0.12)],
                            center: UnitPoint(x: 0.4, y: 0.35),
                            startRadius: 0,
                            endRadius: face * 0.6
                        )
                    )
                Circle()
                    .stroke(tint.opacity(active ? 1 : 0.75), lineWidth: active ? 3 : 2)
                // Gloss across the top, the bit that makes it read as a button.
                Ellipse()
                    .fill(LinearGradient(colors: [.white.opacity(active ? 0.10 : 0.22), .clear], startPoint: .top, endPoint: .bottom))
                    .frame(width: face * 0.66, height: face * 0.36)
                    .offset(y: -face * 0.2)
                Image(systemName: icon)
                    .font(.system(size: iconSize, weight: .bold))
                    .foregroundStyle(.white.opacity(active ? 1 : 0.88))
                    .shadow(color: tint, radius: active ? 8 : 4)
            }
            .frame(width: face, height: face)
            .shadow(color: tint.opacity(active ? 0.9 : 0.45), radius: active ? 16 : 8)
            .scaleEffect(active ? 0.93 : 1)
            .animation(.easeOut(duration: 0.08), value: active)
                .frame(width: chrome.width, height: chrome.height)
                .padding(.bottom, bottomPadding)
            if let pressChanged {
                // Fills the zone, so this is what actually receives the touch.
                PressCapture(pressChanged: pressChanged)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(active ? "Pressed" : "Released")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(identifier)
    }
}

private struct SteeringCapture: UIViewRepresentable {
    let onTorque: (Double) -> Void
    let onActive: (Bool, Bool) -> Void

    func makeUIView(context: Context) -> SteeringCaptureView {
        let view = SteeringCaptureView()
        view.isMultipleTouchEnabled = true
        view.isAccessibilityElement = false
        view.onTorqueChanged = onTorque
        view.onActiveChanged = onActive
        return view
    }

    func updateUIView(_ view: SteeringCaptureView, context: Context) {
        view.onTorqueChanged = onTorque
        view.onActiveChanged = onActive
    }
}

private final class SteeringCaptureView: UIView {
    var onTorqueChanged: ((Double) -> Void)?
    var onActiveChanged: ((Bool, Bool) -> Void)?

    private var activeTouchID: ObjectIdentifier?
    private var lastTorque = 0.0

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        guard activeTouchID == nil, let touch = touches.first else { return }
        activeTouchID = ObjectIdentifier(touch)
        lastTorque = 0
        updateTorque(for: touch)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesMoved(touches, with: event)
        guard let activeID = activeTouchID,
              let touch = touches.first(where: { ObjectIdentifier($0) == activeID }) else { return }
        updateTorque(for: touch)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        guard let activeID = activeTouchID,
              touches.contains(where: { ObjectIdentifier($0) == activeID }) else { return }
        releaseTouch()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        guard let activeID = activeTouchID,
              touches.contains(where: { ObjectIdentifier($0) == activeID }) else { return }
        releaseTouch()
    }

    /// Two buttons under one thumb: whichever half it is over is a full
    /// turn that way, and sliding over the seam flips it. A tick on every
    /// press and every flip.
    private func updateTorque(for touch: UITouch) {
        let torque = SteeringSplit.torque(x: Double(touch.location(in: self).x), width: Double(bounds.width))
        guard torque != lastTorque else { return }
        lastTorque = torque
        FeedbackCenter.shared.controlPressed()
        onTorqueChanged?(torque)
        onActiveChanged?(torque > 0, torque < 0)
    }

    private func releaseTouch() {
        let wasSteering = activeTouchID != nil && lastTorque != 0
        activeTouchID = nil
        lastTorque = 0
        if wasSteering { FeedbackCenter.shared.controlReleased() }
        onTorqueChanged?(0.0)
        onActiveChanged?(false, false)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window == nil else { return }
        releaseTouch()
    }
}

private struct PressCapture: UIViewRepresentable {
    let pressChanged: (Bool) -> Void

    func makeUIView(context: Context) -> PressCaptureView {
        let view = PressCaptureView()
        view.isMultipleTouchEnabled = true
        view.isAccessibilityElement = false
        view.pressChanged = pressChanged
        return view
    }

    func updateUIView(_ view: PressCaptureView, context: Context) {
        view.pressChanged = pressChanged
    }
}

private final class PressCaptureView: UIView {
    var pressChanged: ((Bool) -> Void)?
    private var pressTracker = ControlPressTracker<ObjectIdentifier>()

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        updateTrackedTouches(touches) { pressTracker.began($0) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        updateTrackedTouches(touches) { pressTracker.ended($0) }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        updateTrackedTouches(touches) { pressTracker.cancelled($0) }
    }

    private func updateTrackedTouches(_ touches: Set<UITouch>, _ update: (ObjectIdentifier) -> Void) {
        touches.forEach { update(ObjectIdentifier($0)) }
        pressChanged?(pressTracker.isPressed)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window == nil else { return }
        pressTracker.cancelAll()
        pressChanged?(false)
    }
}

/// The count of bolts or lassos left, pinned to the top-right of the weapon
/// pad: a dark pill with a tinted rim, greyed out with a dash-free "0" when
/// the rack is empty.
private struct AmmoBadge: View {
    let count: Int
    let tint: Color
    let face: CGFloat

    var body: some View {
        let empty = count <= 0
        let size = max(18, face * 0.34)
        Text("\(max(0, count))")
            .font(.system(size: size * 0.62, weight: .heavy, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(empty ? Color.white.opacity(0.55) : Color.white)
            .frame(minWidth: size, minHeight: size)
            .background(Capsule().fill(Color.black.opacity(0.72)))
            .overlay(Capsule().stroke(empty ? Color.gray.opacity(0.7) : tint.opacity(0.95), lineWidth: 1.5))
            .shadow(color: empty ? .clear : tint.opacity(0.6), radius: 4)
            .offset(x: size * 0.15, y: -size * 0.1)
            .animation(.easeOut(duration: 0.15), value: count)
    }
}
