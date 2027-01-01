import SceneKit
import SwiftUI
import UIKit
import WARBLECore
import simd

/// The real 3D race view, phase 1 (Ian 2026-12-25: "I don't want faked. I
/// want real."). The track is an actual mesh built from the simulation's own
/// geometry, the ships are solid models, and a camera tilted
/// `Race3DStage.tiltDegrees` from straight down looks at them. Nothing is
/// drawn on to suggest height: a slope is lower because its vertices are.
///
/// `Race3DSurface` is the shape of the road, `Race3DCourse` the road and
/// every feature on it (phase 2), and this file the stage they stand on:
/// ships, camera, light and sky.
///
/// Drawing only. It reads `TrackGeometry`, `TrackConfiguration` and each
/// frame's `TrackState`, and never writes to any of them, so physics, the
/// wire and the fingerprints do not move. Off unless `warble.view3D` is set;
/// the SpriteKit scene still runs underneath: it gates the start and decides
/// when every effect happens, and hands them to `Race3DEffects` to draw.

// MARK: - The stage

@MainActor
final class Race3DStage {
    /// Camera tilt from straight down, through a long lens (Ian 2026-12-25,
    /// off the look sheet: "I like the 45 degrees", "long lens no blur").
    static let tiltDegrees = 45.0
    /// Ian 2026-12-25: "give me an angle and zoom slider".
    static let angleKey = "warble.view3DAngle3", zoomKey = "warble.view3DZoom4"
    /// Ian 2026-12-27: 45 degrees, zoom .75 on an iPhone and .6 on an iPad.
    static var stockZoom: Double { UIDevice.current.userInterfaceIdiom == .phone ? 0.75 : 0.6 }
    static let angleRange = 0.0 ... 60.0, zoomRange = 0.5 ... 2.5
    private static func preference(_ key: String, _ stock: Double, in range: ClosedRange<Double>) -> Double {
        guard UserDefaults.standard.object(forKey: key) != nil else { return stock }
        return min(range.upperBound, max(range.lowerBound, UserDefaults.standard.double(forKey: key)))
    }
    /// Scene units per world unit, so a ship is a few units across.
    static let scale = 100.0
    /// Camera distance from the ship it follows, in ship radii.
    /// Twice as far through a lens twice as long since b207: the same
    /// framing from higher up, so near walls loom less (Ian 2026-12-27).
    static let cameraDistance = 300.0
    /// The haze: clear this many radii nearer the camera than the pilot, full this many past them.
    static let haze = (near: 6.0, far: 70.0, colour: UIColor(red: 0.05, green: 0.1, blue: 0.14, alpha: 1))
    static let fieldOfView = 6.57
    /// The sun shines this way: low across the road from the camera's left,
    /// so slopes and banks take light on one side and lose it on the other.
    nonisolated static let sunlight = simd_normalize(SIMD3<Float>(0.85, 0.3, -0.6))
    nonisolated static let filllight = simd_normalize(SIMD3<Float>(-0.7, 0.5, -0.7))
    nonisolated private static let sunPower: Float = 1500, fillPower: Float = 220, ambientPower: Float = 150

    /// How much of the scene's light a face gets, 1 for a plain white one.
    nonisolated static func daylight(_ normal: SIMD3<Float>) -> Float {
        (ambientPower + sunPower * max(0, -simd_dot(normal, sunlight)) + fillPower * max(0, -simd_dot(normal, filllight))) / 1000
    }

    let scene = SCNScene()
    let cameraNode = SCNNode()
    private let trackNode = SCNNode()
    private let shipLayer = SCNNode()
    private let sun = SCNNode()
    private let skyNode = SCNNode()
    private let lightNode = SCNNode()
    private var lightMaterial: SCNMaterial?
    private let bolts = SCNNode(), beams = SCNNode()
    private var course: Race3DCourse?
    private var covers: [Float] = []
    private var coverInks: [Int: [SCNMaterial]] = [:]
    private var coverSteps: [Int] = []
    private var laying: Task<Void, Never>?
    private var ledColours: [SIMD3<Float>] = []
    private var builtKey = ""
    private var ships: [Ship] = []
    let effects = Race3DEffects()
    private let glass = Race3DGlass()
    private let nearMiss = Race3DTag(), riding = Race3DTag(), jumpTag = Race3DTag()
    private var ghostClock = 0.0
    private var lastFrame: CFTimeInterval?
    /// What the glass shows, for the 2D scene's spectator drags and culling:
    /// world units to a point across and up it, and how far a ship is seen.
    private var worldPerPoint = SIMD2<Double>.zero, sight = 0.0

    @MainActor
    private final class Ship {
        let node: SCNNode, model: SCNNode, flame: SCNNode, light: SCNNode
        let unit: Float, hull: Hull, parts: [String], tint: Int, colour: UIColor
        let tag = Race3DTag()
        /// Only on the pilot's own ship: nobody else's gear is known here.
        var gears: Race3DGears?
        /// Afterimages: a fixed few flat copies of the outline.
        let trail: [SCNNode]
        var trailLife = Array(repeating: 0.0, count: TrackScene.ghostsPerShip), trailNext = 0
        /// How far a bolt has it tumbling, radians.
        var roll = 0.0
        /// How far a rail it is grinding holds it up, in ship radii.
        var perch = 0.0
        /// The ground a jump is measured from, and how fast the ship is coming
        /// down: a flight ends on the ground, not on the berm's thin end.
        var flightFloor: Double?, sink = 0.0
        /// Which way its deck faces, eased so no edge snaps it.
        var up = SIMD3<Double>(0, 0, 1)

        init(node: SCNNode, model: SCNNode, flame: SCNNode, light: SCNNode, unit: Float, hull: Hull, parts: [String], tint: Int, colour: UIColor, trail: [SCNNode]) {
            (self.node, self.model, self.flame, self.light) = (node, model, flame, light)
            self.parts = parts
            (self.unit, self.hull, self.tint, self.colour, self.trail) = (unit, hull, tint, colour, trail)
        }
    }
    private var focus: SIMD3<Float>?
    /// How far ahead of the ship the camera looks, eased (Ian 2026-12-27:
    /// "I wish the camera led the racer ... I don't know what's coming next").
    private var lead = SIMD2<Float>(0, 0)
    static let leadKey = "warble.view3DLead1", stockLead = 0.2, leadRange = 0.0 ... 0.4
    /// The pilot's own shape, drawn over whatever hides them.
    private var ghost = SCNNode()

    init() {
        scene.background.contents = UIColor(red: 0.024, green: 0.027, blue: 0.047, alpha: 1)
        scene.rootNode.addChildNode(skyNode)
        scene.rootNode.addChildNode(trackNode)
        lightNode.castsShadow = false
        lightNode.renderingOrder = 90
        scene.rootNode.addChildNode(lightNode)
        scene.rootNode.addChildNode(bolts)
        scene.rootNode.addChildNode(beams)
        scene.rootNode.addChildNode(shipLayer)
        scene.rootNode.addChildNode(effects.node)
        scene.rootNode.addChildNode(nearMiss.node)
        scene.rootNode.addChildNode(riding.node)
        scene.rootNode.addChildNode(jumpTag.node)

        let camera = SCNCamera()
        camera.fieldOfView = Self.fieldOfView
        camera.zNear = 10
        camera.zFar = 6000
        cameraNode.camera = camera
        cameraNode.eulerAngles.x = Float(Self.tiltDegrees * .pi / 180)
        scene.rootNode.addChildNode(cameraNode)
        cameraNode.addChildNode(glass.node)

        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = CGFloat(Self.ambientPower)
        ambient.light?.color = UIColor(red: 0.75, green: 0.85, blue: 1, alpha: 1)
        scene.rootNode.addChildNode(ambient)

        // A weak cool light from the other side, so a shaded face still has a shape.
        let fill = SCNNode()
        fill.light = SCNLight()
        fill.light?.type = .directional
        fill.light?.intensity = CGFloat(Self.fillPower)
        fill.light?.color = UIColor(red: 0.55, green: 0.7, blue: 1, alpha: 1)
        fill.look(at: SCNVector3(Self.filllight.x, Self.filllight.y, Self.filllight.z), up: SCNVector3(0, 1, 0), localFront: SCNVector3(0, 0, -1))
        scene.rootNode.addChildNode(fill)

        let light = SCNLight()
        light.type = .directional
        light.intensity = CGFloat(Self.sunPower)
        light.color = UIColor(red: 1, green: 0.95, blue: 0.87, alpha: 1)
        light.maximumShadowDistance = 4000
        light.castsShadow = true
        light.shadowColor = UIColor(white: 0, alpha: 0.55)
        light.shadowRadius = 4
        light.shadowSampleCount = 8
        light.shadowMapSize = CGSize(width: 2048, height: 2048)
        light.orthographicScale = 60
        light.automaticallyAdjustsShadowProjection = true
        sun.light = light
        sun.look(at: SCNVector3(Self.sunlight.x, Self.sunlight.y, Self.sunlight.z), up: SCNVector3(0, 1, 0), localFront: SCNVector3(0, 0, -1))
        scene.rootNode.addChildNode(sun)
    }

    /// The Track Builder's 3D look: lay this track and nothing else.
    func preview(track: TrackGeometry, configuration: TrackConfiguration) {
        builtKey = "preview|\(UUID().uuidString)"
        build(track: track, configuration: configuration)
    }

    /// Forget the built track; the next frame lays it again.
    func invalidate() { builtKey = "" }

    /// Whether a ship is near enough the middle of the glass to be on it.
    func sees(_ position: SIMD2<Double>) -> Bool {
        guard let focus else { return false }
        return simd_distance(position * Self.scale, SIMD2(Double(focus.x), Double(focus.y))) < sight * Self.scale
    }

    /// A finger's move over the glass as a move over the world.
    func drag(_ move: CGSize) -> SIMD2<Double>? {
        guard worldPerPoint.x > 0 else { return nil }
        return SIMD2(-Double(move.width) * worldPerPoint.x, Double(move.height) * worldPerPoint.y)
    }

    /// Draw one frame of the race, whatever the 2D scene has just worked out.
    func show(_ state: TrackState, from view: TrackScene) {
        let track = view.track, configuration = view.configuration, hulls = view.hulls, colorSeat = view.colorSeat
        let aim = view.beamOn ? view.aimEnd : nil
        let now = CACurrentMediaTime(), dt = lastFrame.map { min(0.1, now - $0) } ?? 1 / 60
        lastFrame = now
        let key = "\(track.id)|\(track.samples.count)|\(track.totalLength)|\(configuration.shipRadius)"
        if key != builtKey {
            builtKey = key
            // The same track again (Race Again, the next round): keep it.
            if course?.track != track || course?.configuration != configuration {
                build(track: track, configuration: configuration)
            }
            focus = nil
            ships = []
            effects.clear()
        }
        guard let course else { return }
        let surface = course.surface
        if ships.count != state.cars.count || zip(ships, state.cars.indices).contains(where: { ship, car in
            ship.hull != Self.hull(car, hulls, colorSeat) || ship.parts != view.hullParts[car] ?? [] || ship.tint != OnlineSeating.localCar(car, seat: colorSeat)
        }) {
            buildShips(count: state.cars.count, hulls: hulls, parts: view.hullParts, colorSeat: colorSeat, radius: configuration.shipRadius)
        }
        let s = Self.scale
        let count = track.samples.count
        let depth = view.slowDepth
        ghostClock += dt
        let drop = depth > 0.5 && ghostClock >= TrackScene.ghostEvery
        if drop { ghostClock = 0 }
        for (index, raced) in state.cars.enumerated() where index < ships.count {
            let ship = ships[index]
            // On road 2 of a Y, that road's own surface and lap.
            let (surface, car) = surface.under(raced), track = surface.track, count = track.samples.count
            let i = min(max(0, car.sampleIndex), count - 1)
            let routePlacement = track.placement(of: car.position, near: car.sampleIndex, forkBranch: car.forkBranch)
            let route = track.routeSample(atArcLength: routePlacement.progress * track.totalLength, forkBranch: car.forkBranch)
            // Read between the two samples it is flying past: off the nearest
            // one alone, a ship climbs a tall road in steps.
            let (next, share) = Self.between(car.position, near: i, on: track)
            let moundH = track.hasSupercrossMounds
                ? (track.moundHeight[i] * (1 - share) + track.moundHeight[next] * share) * configuration.shipRadius
                : 0
            let sxAir = max(0, (car.jumpAir?.height ?? 0) - moundH)
            let air = (car.bermAirborne?.height ?? 0) + sxAir
            let routeOffset = min(surface.left[i], max(-surface.right[i], simd_dot(car.position - route.point, route.normal)))
            // On a side road it is the offset from that road's own middle at both samples.
            let here = routeOffset, there = car.forkBranch > 0 ? min(surface.left[next], max(-surface.right[next], routeOffset)) : Self.offset(of: car, at: next, on: surface)
            var ground = surface.ride(i, here) * (1 - share) + surface.ride(next, there) * share
            // A side road climbs over the roads it crosses.
            if car.forkBranch > 0, let arc = track.forkArc(atLapArc: routePlacement.progress * track.totalLength) {
                ground += surface.forkRise(at: arc, base: surface.road(i, 0))
            }
            let lean = surface.normal(i, here) * (1 - share) + surface.normal(next, there) * share
            // Off the lip the hull runs on along the face, up and back down.
            // On a Supercross jump it pitches nose-up on launch and dives
            // nose-down onto the landing slope. On a rail it lies flat.
            var want = lean
            let abreast = SIMD3(route.normal, 0)
            if let side = car.bermAirborne?.side {
                want = SIMD3(0, 0, cos(Race3DSurface.airLean)) - abreast * (side.sign * sin(Race3DSurface.airLean))
            } else if let sx = car.jumpAir {
                let speed = max(0.35, car.speed)
                let pitch = max(-0.55, min(0.60, atan2(sx.verticalSpeed, speed)))
                let travel = car.speed > 0.1
                    ? SIMD3(car.velocity.x / car.speed, car.velocity.y / car.speed, 0)
                    : SIMD3(cos(car.heading), sin(car.heading), 0)
                want = simd_normalize(SIMD3(0, 0, cos(pitch)) + travel * sin(pitch))
            } else if car.grind.active {
                want = simd_normalize(SIMD3(0, 0, 1) + abreast * tan(0.7 * car.grind.tilt))
            }
            ship.up += (want - ship.up) * (1 - exp(-dt * (car.bermAirborne != nil || car.jumpAir != nil || car.grind.active ? 14 : 40)))
            let up = simd_length_squared(ship.up) > 1e-6 ? simd_normalize(ship.up) : lean
            let nose = SIMD3(cos(car.heading), sin(car.heading), 0)
            let forward = simd_normalize(nose - up * simd_dot(nose, up))
            let across = simd_cross(forward, up)
            // The hull's own magnets carry it: its zero is the road.
            // A bolt's tumble rolls it right over, then it settles level.
            if car.adrift != nil {
                ship.roll += car.spin * dt
            } else if abs(car.spin) > 12, !car.wrecked {
                ship.roll += car.spin * dt
            } else {
                ship.roll = ship.roll.remainder(dividingBy: 2 * .pi) * exp(-dt * 7)
            }
            ship.model.eulerAngles.y = Float(ship.roll)
            ship.model.simdPosition = SIMD3(0, car.wrecked ? 0 : (ship.gears?.lunge ?? 0) * ship.unit, 0)
            // A rail stands proud of what it runs along, so a ship on one sits
            // on its top, higher still by what its low wing drops when it tips.
            let bar = car.grind.spine ? 0.03 + Race3DSurface.spineBar : 0.05 + Race3DSurface.lipRail.height
            let perch = car.grind.active ? bar + 0.04 + 0.5 * abs(sin(0.7 * car.grind.tilt)) : 0
            ship.perch += (perch - ship.perch) * (1 - exp(-dt * 14))
            // A jump's arc is measured from the berm it left: where the berm
            // thins out under it, the ship keeps falling to the ground below.
            var floor = ground
            if let flight = car.bermAirborne {
                floor = max(ship.flightFloor ?? ground, ground)
                ship.flightFloor = floor
                ship.sink = max(0, -flight.verticalSpeed)
            } else if let held = ship.flightFloor {
                ship.sink += TrackEngine.airGravity(configuration) * TrackEngine.lipRise * dt
                floor = held - ship.sink * dt
                ship.flightFloor = floor > ground ? floor : nil
                floor = max(floor, ground)
            }
            // Over the edge it sinks at a steady rate, and never stops.
            let lift = floor + air + configuration.shipRadius * (0.04 + ship.perch + 0.7 * abs(sin(ship.roll / 2)) - Self.voidSink * car.voidSeconds)
            var transform = matrix_identity_float4x4
            transform.columns.0 = SIMD4(SIMD3<Float>(across), 0)
            transform.columns.1 = SIMD4(SIMD3<Float>(forward), 0)
            transform.columns.2 = SIMD4(SIMD3<Float>(up), 0)
            transform.columns.3 = SIMD4(Float(car.position.x * s), Float(car.position.y * s), Float(lift * s), 1)
            ship.node.simdTransform = transform
            // The rail is electric: it crackles under a ship on it.
            if car.grind.active, sees(car.position) {
                let tangent = track.samples[i].tangent, way: Double = simd_dot(car.velocity, tangent) < 0 ? -1 : 1
                effects.grind(under: SIMD3(transform.columns.3.x, transform.columns.3.y, transform.columns.3.z),
                              along: SIMD3<Float>(SIMD3(tangent * way, 0)), across: SIMD3<Float>(abreast),
                              drift: SIMD3<Float>(SIMD3(car.velocity * s, 0)), dt: dt)
            }
            let voidScale = car.adrift != nil ? Float(VoidFall.scale(voidSeconds: car.voidSeconds)) : 1
            ship.node.scale = SCNVector3(voidScale, voidScale, voidScale)
            ship.node.opacity = car.adrift != nil ? CGFloat(max(0, 1 - car.voidSeconds / 6)) * CGFloat(voidScale) : car.wrecked ? 0.35 : 1
            // With a gear picked the jet grows and pulses with the revs and
            // stutters at the limit; the gear itself is the diamonds in it
            // (`Race3DGears`). Stalled cuts it out.
            let bursting = car.counterTurnBoostSeconds > 0, charged = car.counterBurnHeld && !car.thrusting && !bursting
            let stalled = car.engineStalled
            if index == 0, let cue = view.shiftCue {
                view.shiftCue = nil
                if !car.wrecked {
                    ship.gears?.shifted(cue.grade)
                    let tail = SIMD3(transform.columns.3.x, transform.columns.3.y, transform.columns.3.z) + SIMD3<Float>(forward) * (ship.unit * -20) + SIMD3<Float>(up) * (ship.unit * 3)
                    let drift = SIMD3<Float>(SIMD3(car.velocity * s, 0))
                    if cue.grade == .perfect {
                        effects.shiftRing(at: tail, along: SIMD3<Float>(forward), drift: drift, facing: cameraNode.simdOrientation.act(SIMD3(0, 0, 1)), unit: ship.unit, colour: Race3DGears.colours[min(3, max(0, cue.gear - 1))])
                    } else if cue.grade == .late {
                        effects.shiftSparks(at: tail, along: SIMD3<Float>(forward), across: SIMD3<Float>(across), drift: drift, unit: ship.unit)
                    }
                }
            }
            ship.flame.isHidden = stalled || !(car.thrusting || bursting || charged) || car.wrecked || ship.gears?.cut == true
            let rpm = Gearbox.rpm(
                speed: car.speed,
                terminalSpeed: configuration.terminalSpeed * configuration.power(of: car),
                gear: car.gear,
                thrusting: car.thrusting
            )
            var jetLong: Float?
            if !ship.flame.isHidden {
                let flare = bursting ? min(1, car.counterTurnBoostSeconds / 0.15) : 0
                let rpmScale = car.gear > 0 ? (0.5 + 1.5 * min(1.08, rpm)) : 1.0
                let atRedline = car.gear > 0 && car.gear < Gearbox.high && car.thrusting && rpm >= Gearbox.redline
                let long = charged ? 0.35 : rpmScale * (ship.gears?.spike ?? 1) + 1.2 * flare
                let wide = Float((car.gear > 0 ? 0.85 + 0.35 * min(1.1, rpm) : 1.0) + 0.35 * flare)
                let pulseFreq = car.gear > 0 ? (18.0 + 135.0 * min(1.15, rpm)) : 40.0
                let flicker = ship.hull.look.flicker
                // With no gears it keeps the hull's own flame and hot core.
                let baseFlame = ship.hull.look.flame
                let hotColour = car.gear > 0 ? Race3DGears.flame
                    : UIColor(red: baseFlame.x, green: baseFlame.y, blue: baseFlame.z, alpha: 1)
                for (jetIdx, jet) in ship.flame.childNodes.enumerated() {
                    let wave: Double
                    if atRedline {
                        // Angry ~28 Hz rev-limiter stutter so redline is unmistakable.
                        wave = sin(now * 175 + Double(jetIdx) * 1.4) > -0.15 ? 1.15 : 0.32
                    } else if car.thrusting {
                        let pulse = sin(now * pulseFreq + Double(jetIdx) * 1.7) * (0.10 + 0.14 * min(1, rpm))
                        wave = 1.0 + pulse + Double.random(in: (-1.5 * flicker) ... (1.5 * flicker))
                    } else {
                        wave = 1.0
                    }
                    jet.simdScale = SIMD3(wide, Float(long * max(0.2, wave)), wide)
                    if let outer = jet.childNodes.first {
                        outer.geometry?.firstMaterial?.diffuse.contents = hotColour
                        if let cone = outer.geometry as? SCNCone { jetLong = Float(cone.height) * Float(long) }
                    }
                    if jet.childNodes.count > 1 { jet.childNodes[1].isHidden = car.gear > 0 }
                }
            }
            ship.gears?.show(gear: car.wrecked ? 0 : car.gear, revs: rpm / Gearbox.redline, jet: jetLong, dt: dt)
            for (k, copy) in ship.trail.enumerated() where !copy.isHidden {
                ship.trailLife[k] -= dt
                copy.isHidden = ship.trailLife[k] <= 0
                copy.opacity = 0.3 * depth * max(0, ship.trailLife[k]) / TrackScene.ghostLife
            }
            if drop, !car.wrecked, car.speed > 0.2, sees(car.position) {
                let copy = ship.trail[ship.trailNext]
                copy.simdTransform = transform
                copy.simdScale = SIMD3(repeating: ship.unit)
                copy.simdPosition += SIMD3<Float>(up) * ship.unit * 4
                copy.opacity = 0.3 * depth
                copy.isHidden = false
                ship.trailLife[ship.trailNext] = TrackScene.ghostLife
                ship.trailNext = (ship.trailNext + 1) % ship.trail.count
            }
            // The magnets' light stays on the road and dies as a ship leaves it.
            let hold = max(0, 1 - air / (configuration.shipRadius * 1.5))
            ship.light.isHidden = car.wrecked || hold <= 0
            ship.light.opacity = hold
            ship.light.simdPosition.z = 0.6 - Float(air * s) / ship.unit
            ship.light.renderingOrder = Race3DCourse.order(tier: track.tier(i), paint: true) + 2
        }
        moveCamera(state, from: view, over: course, dt: dt)
        showWeapons(state, aim: aim, on: surface, configuration: configuration, radius: configuration.shipRadius, hulls: hulls, colorSeat: colorSeat)
        let lit = course.lights(view.ledField, offsets: view.ledOffset, lanes: view.ledLane, colours: ledColours)
        let glow = lit.isEmpty ? nil : lit.geometry(.paint)
        // One material for every frame's mesh, so nothing is set up again.
        if lightMaterial == nil { lightMaterial = glow?.firstMaterial }
        if let lightMaterial { glow?.materials = [lightMaterial] }
        lightNode.geometry = glow

        let turn = cameraNode.simdOrientation
        let right = turn.act(SIMD3(1, 0, 0)), up = turn.act(SIMD3(0, 1, 0)), toward = turn.act(SIMD3(0, 0, 1))
        let places = ships.map(\.node.simdPosition), r = Float(configuration.shipRadius * s)
        // Effects hang on the race's shared clock, like the 2D scene's.
        let clock = state.timeScale.isFinite && state.timeScale > 0 ? state.timeScale : 1
        effects.show(state, on: surface, radius: configuration.shipRadius, dt: dt * clock, plumes: view.engineSmokePuffs, points: Double(view.pointsPerUnit),
                     tints: ships.map { Race3DMesh.rgb($0.colour) }, ships: places, right: right, up: up, mark: view.aimCatch,
                     landing: view.spectating ? nil : landingMark(state, on: surface, configuration: configuration))
        // Words by the ships, always upright and always the same size.
        let unit = Float(worldPerPoint.x * s)
        for (index, ship) in ships.enumerated() {
            ship.tag.show(sees(state.cars[index].position) ? view.tagName(index) : nil, ship.colour,
                          at: places[index] - up * (r * 1.7 + 6 * unit) + toward * r, facing: turn, unit: unit)
        }
        guard let pilot = state.cars.first, let place = places.first else { return }
        let miss = effects.nearMiss
        nearMiss.show(miss.map { "NEAR MISS \($0)%" }, UIColor(red: 1, green: 0.45, blue: 0.15, alpha: 1),
                      at: place + up * (r * 2.6 + 8 * unit) + toward * r, facing: turn, unit: unit, backed: true)
        let ride = pilot.wrecked ? nil : view.ships.first?.bermLabel.flatMap { $0.isHidden ? nil : $0 }
        riding.show(ride?.text, ride?.fontColor ?? .white, at: place - up * (r * 1.7 + 19 * unit) + toward * r, facing: turn, unit: unit, backed: true)
        // No words tell a pilot to shift (Ian 2026-12-30: "I don't want to
        // follow commands. I want to visually see and know"): the flame's
        // colour is the rev counter.
        if !pilot.wrecked, let callout = pilot.jumpCallout {
            let colour: UIColor
            switch callout.kind {
            case .quad, .monster: colour = UIColor(red: 1.0, green: 0.85, blue: 0.2, alpha: 1)
            case .triple, .double, .tabletop, .clean: colour = UIColor(red: 0.35, green: 1.0, blue: 0.72, alpha: 1)
            case .cased: colour = UIColor(red: 1.0, green: 0.42, blue: 0.18, alpha: 1)
            }
            let text = (callout.kind == .cased || callout.kind == .clean || callout.kind == .tabletop)
                ? callout.kind.rawValue : "\(callout.kind.rawValue)!"
            jumpTag.show(text, colour, at: place + up * (r * 3.1 + 12 * unit) + toward * r, facing: turn, unit: unit, backed: true)
        } else {
            jumpTag.show(nil, .white, at: place, facing: turn, unit: unit)
        }
    }

    /// The camera rides behind and above the pilot's ship; once they are only
    /// watching, wherever the spectator's view has been dragged or pinched to.
    /// The pilot's own landing (`TrackEngine.jumpLanding`), on the road's surface.
    private func landingMark(_ state: TrackState, on surface: Race3DSurface, configuration: TrackConfiguration) -> (at: SIMD3<Float>, up: SIMD3<Float>, out: Bool, seconds: Double)? {
        guard state.phase == .racing, let raced = state.cars.first, raced.finishSeconds == nil else { return nil }
        let (road, car) = surface.under(raced)
        guard let mark = TrackEngine.jumpLanding(car, track: road.track, configuration: configuration) else { return nil }
        let i = mark.sampleIndex, across = min(road.left[i], max(-road.right[i], mark.offset))
        let z = road.ride(i, across) + 0.25 * configuration.shipRadius
        return (SIMD3(Float(mark.position.x * Self.scale), Float(mark.position.y * Self.scale), Float(z * Self.scale)),
                SIMD3<Float>(road.normal(i, across)), mark.out, mark.seconds)
    }

    private func moveCamera(_ state: TrackState, from view: TrackScene, over course: Race3DCourse, dt: Double) {
        guard let pilot = state.cars.first else { return }
        let s = Self.scale, radius = view.configuration.shipRadius
        let watching = view.spectating
        let subjectIndex = watching && state.cars.indices.contains(view.focusCar) ? view.focusCar : 0
        let roaming = watching && view.freeLook
        let (surface, subject) = { car in roaming ? (course.surface, car) : course.surface.under(car) }(state.cars.indices.contains(subjectIndex) ? state.cars[subjectIndex] : pilot)
        let track = surface.track, count = track.samples.count, onSecond = subject.forkBranch == 0 && surface.second.isEmpty && course.second != nil
        var spot = subject.position, i = min(max(0, subject.sampleIndex), count - 1)
        if watching, view.freeLook {
            spot = view.watchedPlace
            i = track.placement(of: spot).sampleIndex
        }
        let (next, share) = Self.between(spot, near: i, on: track)
        let baseZ = Float((surface.base[i] * (1 - share) + surface.base[next] * share) * s)
        // Follow the ship's real 3D height through berm faces, Supercross mounds,
        // and airborne arcs so jumps stay centered on the pilot (stop tracking
        // downward once fallen into the void).
        let followingShip = !(watching && view.freeLook) && subject.adrift == nil && ships.indices.contains(subjectIndex)
        let targetZ = followingShip ? max(baseZ, ships[subjectIndex].node.simdPosition.z) : baseZ
        let target = SIMD3<Float>(Float(spot.x * s), Float(spot.y * s), targetZ)
        // On the clock, not the frame: a late frame must not leave the camera behind.
        var eased = focus.map { $0 + (target - $0) * Float(1 - exp(-20 * dt)) } ?? target
        focus = eased
        let tilt = Float(Self.preference(Self.angleKey, Self.tiltDegrees, in: Self.angleRange) * .pi / 180)
        cameraNode.eulerAngles.x = tilt
        // Zoom is the lens, not the distance: a nearer camera would fly
        // into the high roads of a tall track. Slow motion leans it in.
        let zoom = Self.preference(Self.zoomKey, Self.stockZoom, in: Self.zoomRange), lens = tan(Self.fieldOfView * .pi / 360) / zoom
        let base = Self.cameraDistance * radius * s
        // Haze in the arena: what is further from the camera than the
        // pilot fades toward the dark, a little at a time (Ian 2026-12-28).
        scene.fogColor = Self.haze.colour
        scene.fogDensityExponent = 1
        defer {
            let far = Double(simd_distance(cameraNode.simdPosition, focus ?? cameraNode.simdPosition)), unit = radius * s
            scene.fogStartDistance = CGFloat(far - Self.haze.near * unit)
            scene.fogEndDistance = CGFloat(far + Self.haze.far * unit)
        }
        var reach = base, seen = lens * (watching ? 1 : Double(view.viewScale))
        let glassSize = view.size, aspect = Double(glassSize.width / max(1, glassSize.height))
        if watching {
            // From the race's own view at 1 to the whole lap at the far end,
            // by standing further back.
            let whole = max(course.extent.x * s / aspect, course.extent.y * s * Double(cos(tilt)) + course.extent.z * s * Double(sin(tilt))) * 1.15
            let near = 2 * base * lens, most = Double(log(max(1.01, view.maximumViewScale)))
            let share = Double(log(max(0.5, view.viewScale))) / most
            reach = base * max(0.5, pow(max(1, whole / near), share))
            seen = lens
        }
        cameraNode.camera?.fieldOfView = CGFloat(2 * atan(seen) * 180 / .pi)
        cameraNode.camera?.zFar = max(6000, reach * 3)
        let high = 2 * reach * seen
        let across = high / s / Double(max(1, glassSize.height))
        worldPerPoint = SIMD2(across, across / Double(max(0.4, cos(tilt))))
        sight = high / s * hypot(aspect, 1 / Double(max(0.4, cos(tilt)))) / 2 + radius * 4
        // The ship sits back from the middle, the way it is going, by a share
        // of the view; slower than the ship itself, so the view swings.
        var want = SIMD2<Float>(0, 0)
        let speed = simd_length(subject.velocity)
        if !watching, !subject.wrecked, subject.bermAirborne == nil, speed > 1e-6 {
            let pace = min(1, speed / max(view.configuration.burnTopSpeed, 1e-6))
            let share = Self.preference(Self.leadKey, Self.stockLead, in: Self.leadRange)
            let way = subject.velocity / speed
            // The glass shows less of the road up and down it than across.
            want = SIMD2(Float(way.x * high * aspect), Float(way.y * high / Double(max(0.4, cos(tilt))))) * Float(share * pace * 0.5)
        }
        lead += (want - lead) * Float(1 - exp(-(subject.bermAirborne != nil ? 8.0 : 2.2) * dt))
        eased += SIMD3(lead.x, lead.y, 0)
        sight += Double(simd_length(lead)) / s
        cameraNode.simdPosition = eased + SIMD3(0, -sin(tilt), cos(tilt)) * Float(reach)
        if view.shake > 0.2 {
            // The flinch is the camera's alone: `focus` stays steady under it.
            let jolt = Float(Double(view.shake) * across * s)
            let turn = cameraNode.simdOrientation
            cameraNode.simdPosition += turn.act(SIMD3(.random(in: -jolt ... jolt), .random(in: -jolt ... jolt), 0))
        }
        glass.show(view, unit: Float(across * s), depth: Float(reach))
        sun.simdPosition = eased - Self.sunlight * Float(base)

        // A road over the ship turns to glass until it is out from under it.
        let follows = !(watching && view.freeLook)
        let over = follows ? course.covering(subject.position, at: i, onSecond: onSecond, tilt: Double(tilt)) : []
        // It thins in a soft window about the pilot (`Race3DCourse.hole`), and
        // the pieces either side thin with it, so no piece shows its cut end.
        let spans = course.allSpans
        let home = spans.indices.first { ($0 >= course.spans.count) == onSecond && spans[$0].range.contains(i) }
        var thin = over
        for index in over { for near in [index - 1, index + 1] where spans.indices.contains(near) && (near < course.spans.count) == (index < course.spans.count) && near != home { thin.insert(near) } }
        if covers.count != spans.count { covers = Array(repeating: 0, count: spans.count); coverSteps = Array(repeating: 0, count: spans.count); coverInks = [:] }
        for (index, span) in spans.enumerated() {
            let goal: Float = thin.contains(index) ? 1 : 0, now = covers[index]
            guard now != goal || now > 0 else { continue }
            covers[index] = abs(goal - now) < 0.02 ? goal : now + (goal - now) * (goal > now ? 0.4 : 0.2)
            // The node's own opacity is the part of the fade that needs no
            // shader; the soft window on top of it is a step of shader text.
            span.node.opacity = CGFloat(1 - (1 - Race3DCourse.coverOpacity) * covers[index])
            if coverInks[index] == nil {
                var inks: [SCNMaterial] = []
                span.node.enumerateHierarchy { node, _ in inks += node.geometry?.materials ?? [] }
                coverInks[index] = inks
            }
            let step = Int((covers[index] * Float(Race3DCourse.coverSteps.count - 1)).rounded())
            if coverSteps[index] != step {
                coverSteps[index] = step
                for ink in coverInks[index] ?? [] { Race3DCourse.cover(ink, step: step, unit: course.fadeUnit) }
            }
        }
        // Behind their own berm the pilot's ship shows through as a shape.
        let (under, flown) = course.surface.under(pilot)
        let own = min(max(0, flown.sampleIndex), under.track.samples.count - 1)
        let lift = under.ride(own, Self.offset(of: flown, at: own, on: under)) + radius * 0.5
        let hidden = !pilot.wrecked && !watching && (flown.forkBranch == pilot.forkBranch ? course : course.second ?? course).hides(pilot.position, at: own, lift: lift, tilt: Double(tilt))
        ghost.opacity += ((hidden ? 0.7 : 0) - ghost.opacity) * 0.25
    }

    /// How far across the road a ship is, from where it is: `railOffset` is
    /// zero until the first tick, which sank a staged ship into a bank.
    private static func offset(of car: CarState, at i: Int, on surface: Race3DSurface) -> Double {
        let sample = surface.track.samples[i]
        return min(surface.left[i], max(-surface.right[i], simd_dot(car.position - sample.point, sample.normal)))
    }

    /// The sample on the other side of a spot from `i`, and how far over to it the spot is.
    private static func between(_ position: SIMD2<Double>, near i: Int, on track: TrackGeometry) -> (next: Int, share: Double) {
        let count = track.samples.count, sample = track.samples[i]
        let along = simd_dot(position - sample.point, sample.tangent)
        let next = along >= 0 ? (i + 1) % count : (i + count - 1) % count
        let gap = simd_dot(track.samples[next].point - sample.point, sample.tangent)
        guard abs(gap) > 1e-9 else { return (i, 0) }
        return (next, min(1, max(0, along / gap)))
    }

    // MARK: Weapons

    /// Radii a second a ship that went over the edge sinks into the void.
    static let voidSink = 6.0

    /// Bolts and beams as thin lasers: a white core in a coloured glow (9B).
    /// `aim` is where the pilot's held beam reaches while it holds nothing.
    private func showWeapons(_ state: TrackState, aim: SIMD2<Double>?, on surface: Race3DSurface, configuration: TrackConfiguration, radius: Double, hulls: [Hull], colorSeat: Int) {
        let s = Self.scale, r = Float(radius * s), count = surface.track.samples.count
        func place(_ p: SIMD2<Double>, near i: Int, forkBranch: Int = 0) -> SIMD3<Float> {
            if forkBranch > 0, let fork = surface.track.forks.first, let road = surface.second.first {
                let spot = road.track.placement(of: p, near: fork.roadIndex[min(max(0, i), count - 1)]), k = spot.sampleIndex
                let ground = road.ride(k, min(road.left[k], max(-road.right[k], spot.offset)))
                return SIMD3(Float(p.x * s), Float(p.y * s), Float((ground + radius * 0.7) * s))
            }
            let placement = surface.track.placement(of: p, near: i, forkBranch: forkBranch)
            let i = min(max(0, placement.sampleIndex), count - 1)
            let sample = surface.track.routeSample(atArcLength: placement.progress * surface.track.totalLength, forkBranch: forkBranch)
            let offset = min(surface.left[i], max(-surface.right[i], simd_dot(p - sample.point, sample.normal)))
            var ground = surface.ride(i, offset)
            if forkBranch > 0, let arc = surface.track.forkArc(atLapArc: placement.progress * surface.track.totalLength) {
                ground += surface.forkRise(at: arc, base: surface.road(i, 0))
            }
            return SIMD3(Float(p.x * s), Float(p.y * s), Float((ground + radius * 0.7) * s))
        }
        for (k, bolt) in state.bolts.enumerated() {
            let speed = simd_length(bolt.velocity)
            let along = speed > 1e-6 ? bolt.velocity / speed * radius * 1.6 : SIMD2(radius, 0)
            let primary = Self.hull(bolt.owner, hulls, colorSeat).look.primary
            let branch: Int
            if !surface.second.isEmpty {
                branch = bolt.forkBranch
            } else if state.cars.indices.contains(bolt.owner) {
                branch = state.cars[bolt.owner].forkBranch
            } else if !surface.track.forks.isEmpty {
                let main = surface.track.placement(of: bolt.position, near: bolt.sampleIndex)
                let alternate = surface.track.placement(of: bolt.position, near: bolt.sampleIndex, forkBranch: 1)
                branch = simd_distance_squared(alternate.closest, bolt.position)
                    < simd_distance_squared(main.closest, bolt.position) ? 1 : 0
            } else {
                branch = bolt.forkBranch
            }
            Self.laser(bolts, k, from: place(bolt.position - along, near: bolt.sampleIndex, forkBranch: branch), to: place(bolt.position + along, near: bolt.sampleIndex, forkBranch: branch),
                       thick: r * 0.08, glow: UIColor(red: primary.x, green: primary.y, blue: primary.z, alpha: 1), opacity: 1)
        }
        Self.trim(bolts, to: state.bolts.count)
        let cyan = UIColor(red: 0.1, green: 0.8, blue: 1, alpha: 1)
        let mint = UIColor(red: 0.35, green: 1, blue: 0.7, alpha: 1)
        var used = 0
        for rope in state.ropes where state.cars.indices.contains(rope.owner) {
            let owner = state.cars[rope.owner], end: SIMD3<Float>
            switch rope.target {
            case .car(let target):
                guard state.cars.indices.contains(target) else { continue }
                end = place(state.cars[target].position, near: state.cars[target].sampleIndex,
                            forkBranch: state.cars[target].forkBranch)
            case .wall(let anchor):
                end = place(anchor, near: surface.track.placement(of: anchor, near: owner.sampleIndex,
                                                                  forkBranch: owner.forkBranch).sampleIndex,
                            forkBranch: owner.forkBranch)
            }
            // Mint and thick while letting go would sling the holder past.
            let sling = TrackEngine.slingReady(rope, configuration: configuration)
            Self.laser(beams, used, from: place(TrackEngine.mount(owner, side: owner.lassoSide, configuration: configuration), near: owner.sampleIndex, forkBranch: owner.forkBranch), to: end, thick: r * (sling ? 0.13 : 0.06), glow: sling ? mint : cyan, opacity: 1)
            used += 1
        }
        // Targeting lasers: the bolt's a solid red line, the beam's dashed cyan.
        let red = UIColor(red: 1, green: 0.22, blue: 0.15, alpha: 1)
        for (index, car) in state.cars.enumerated() where car.aim != 0 && !car.wrecked {
            let end = TrackScene.laserEnd(index, state, track: surface.track, configuration: configuration)
            let a = place(TrackEngine.mount(car, side: car.aim == 1 ? car.gunSide : car.lassoSide, configuration: configuration), near: car.sampleIndex, forkBranch: car.forkBranch), b = place(end, near: surface.track.placement(of: end, near: car.sampleIndex, forkBranch: car.forkBranch).sampleIndex, forkBranch: car.forkBranch)
            if car.aim == 1 {
                Self.laser(beams, used, from: a, to: b, thick: r * 0.014, glow: red, opacity: 0.75)
                used += 1
            } else {
                let dashes = max(1, Int(simd_distance(a, b) / (r * 0.9)))
                for k in 0 ..< dashes {
                    let from = a + (b - a) * (Float(k) / Float(dashes)), to = a + (b - a) * ((Float(k) + 0.5) / Float(dashes))
                    Self.laser(beams, used, from: from, to: to, thick: r * 0.014, glow: cyan, opacity: 0.75)
                    used += 1
                }
            }
        }
        if let aim, let pilot = state.cars.first {
            Self.laser(beams, used, from: place(TrackEngine.mount(pilot, side: pilot.lassoSide, configuration: configuration), near: pilot.sampleIndex, forkBranch: pilot.forkBranch),
                       to: place(aim, near: surface.track.placement(of: aim, near: pilot.sampleIndex, forkBranch: pilot.forkBranch).sampleIndex, forkBranch: pilot.forkBranch), thick: r * 0.04, glow: cyan, opacity: 0.45)
            used += 1
        }
        Self.trim(beams, to: used)
    }

    /// Stretches the `k`th laser under `layer` between two points, making it
    /// the first time that many are up at once.
    private static func laser(_ layer: SCNNode, _ k: Int, from a: SIMD3<Float>, to b: SIMD3<Float>, thick: Float, glow: UIColor, opacity: CGFloat) {
        while layer.childNodes.count <= k {
            let node = SCNNode()
            for wide in [1.0, 2.8] {
                let rod = SCNCylinder(radius: wide, height: 1)
                rod.radialSegmentCount = 8
                rod.firstMaterial?.lightingModel = .constant
                if wide > 1 {
                    rod.firstMaterial?.blendMode = .add
                    rod.firstMaterial?.transparency = 0.6
                    rod.firstMaterial?.writesToDepthBuffer = false
                } else {
                    rod.firstMaterial?.diffuse.contents = UIColor.white
                }
                let part = SCNNode(geometry: rod)
                part.castsShadow = false
                part.renderingOrder = 80
                node.addChildNode(part)
            }
            layer.addChildNode(node)
        }
        let node = layer.childNodes[k], run = b - a, length = simd_length(run)
        node.isHidden = length < 0.01
        guard !node.isHidden else { return }
        node.opacity = opacity
        let shine = node.childNodes[1].geometry?.firstMaterial?.diffuse
        if shine?.contents as? UIColor != glow { shine?.contents = glow }
        let along = run / length
        let side = simd_normalize(simd_cross(along, abs(along.z) < 0.9 ? SIMD3(0, 0, 1) : SIMD3(1, 0, 0))), up = simd_cross(side, along)
        node.simdTransform = simd_float4x4(SIMD4(side * thick, 0), SIMD4(run, 0), SIMD4(up * thick, 0), SIMD4((a + b) / 2, 1))
    }

    private static func trim(_ layer: SCNNode, to used: Int) {
        for (k, node) in layer.childNodes.enumerated() where k >= used { node.isHidden = true }
    }

    private static func hull(_ car: Int, _ hulls: [Hull], _ colorSeat: Int) -> Hull {
        hulls.indices.contains(car) ? hulls[car] : Hull.forCar(OnlineSeating.localCar(car, seat: colorSeat))
    }

    // MARK: Track

    /// Lays the course off the main thread: a long track is a few hundred
    /// thousand vertices, and the lights are already counting.
    private func build(track: TrackGeometry, configuration: TrackConfiguration) {
        laying?.cancel()
        course = nil
        focus = nil
        trackNode.childNodes.forEach { $0.removeFromParentNode() }
        lightNode.geometry = nil
        let inks = Race3DInks()
        ledColours = TrackScene.ledColours.map(Race3DMesh.rgb)
        // The 2D slope trail is darker than its road; on a lit one it read as soot.
        ledColours[TrackScene.LED.slope.rawValue] = Race3DMesh.rgb(FeatureInk.lifted(FeatureInk.slope, by: 0.45))
        hangSky(track: track)
        let key = builtKey, scale = Self.scale
        laying = Task { [weak self] in
            let laid = await Task.detached(priority: .userInitiated) {
                Race3DCourse(track: track, configuration: configuration, scale: scale, inks: inks)
            }.value
            guard let self, !Task.isCancelled, self.builtKey == key else { return }
            self.course = laid
            self.trackNode.addChildNode(laid.root)
            self.hangLandmarks(track: track, below: laid.floor)
        }
    }

    // MARK: Sky

    /// The track's own sky, on the glass behind everything.
    private func hangSky(track: TrackGeometry) {
        skyNode.childNodes.forEach { $0.removeFromParentNode() }
        let scenery = track.scenery
        let size = CGSize(width: 960, height: 540)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        scene.background.contents = UIGraphicsImageRenderer(size: size, format: format).image { context in
            SceneryArt.background(scenery.theme).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            SceneryArt.sky(scenery, size: size)?.draw(in: CGRect(origin: .zero, size: size))
            SceneryArt.starField(scenery, size: size, scale: 2)?.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    private static func onBlack(_ image: UIImage) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        format.opaque = true
        return UIGraphicsImageRenderer(size: image.size, format: format).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(origin: .zero, size: image.size))
            image.draw(at: .zero)
        }
    }

    /// The landmarks and the ground's dot grid, really below the road, so
    /// they slide past slower than it does.
    private func hangLandmarks(track: TrackGeometry, below floor: Float) {
        let s = Self.scale
        func plane(_ width: CGFloat, _ height: CGFloat, _ contents: Any, at place: SIMD3<Float>, order: Int) -> SCNNode {
            let plane = SCNPlane(width: width, height: height)
            plane.firstMaterial?.lightingModel = .constant
            plane.firstMaterial?.diffuse.contents = contents
            plane.firstMaterial?.writesToDepthBuffer = false
            let node = SCNNode(geometry: plane)
            node.simdPosition = place
            node.castsShadow = false
            node.renderingOrder = order
            skyNode.addChildNode(node)
            return node
        }
        let drop = floor - 60
        for landmark in track.scenery.landmarks {
            let side = CGFloat(landmark.size) * SceneryArt.scale(landmark.kind) * SceneryArt.extent(landmark.kind) * 2 * CGFloat(s)
            guard side > 1 else { continue }
            let art = SceneryArt.image(landmark.kind, hue: landmark.hue, pixels: 768)
            // SceneKit blends in linear light, which swells a soft glow into a
            // hard disc. Things that shine are added to the sky instead.
            let shines = switch landmark.kind {
            case .sun, .nebula, .galaxy, .pulsar, .cluster, .comet, .wormhole: true
            default: false
            }
            let node = plane(side, side, shines ? Self.onBlack(art) : art,
                             at: SIMD3(Float(landmark.position.x * s), Float(landmark.position.y * s), drop), order: -10)
            if shines { node.geometry?.firstMaterial?.blendMode = .add }
            node.eulerAngles.z = Float(landmark.turn)
            node.opacity = SceneryArt.alpha(landmark.kind)
        }
        guard FeatureInk.look.grid else { return }
        var low = SIMD2<Double>(repeating: .greatestFiniteMagnitude), high = -low
        for sample in track.samples { low = simd_min(low, sample.point); high = simd_max(high, sample.point) }
        let step = 0.25, pad = 4.0
        let cells = ((high - low + 2 * pad) / step).rounded(.up)
        let dot = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).image { context in
            UIColor(white: 1, alpha: 0.14).setFill()
            context.fill(CGRect(x: 30.5, y: 30.5, width: 3, height: 3))
        }
        let middle = (low + high) / 2
        let grid = plane(CGFloat(cells.x * step * s), CGFloat(cells.y * step * s), dot,
                         at: SIMD3(Float(middle.x * s), Float(middle.y * s), floor - Race3DCourse.groundDrop), order: -9)
        if let diffuse = grid.geometry?.firstMaterial?.diffuse {
            diffuse.wrapS = .repeat
            diffuse.wrapT = .repeat
            diffuse.mipFilter = .linear
            diffuse.contentsTransform = SCNMatrix4MakeScale(Float(cells.x), Float(cells.y), 1)
        }
    }

    // MARK: Ships

    private func buildShips(count: Int, hulls: [Hull], parts: [Int: [String]], colorSeat: Int, radius: Double) {
        shipLayer.childNodes.forEach { $0.removeFromParentNode() }
        ships = (0 ..< count).map { car in
            let hull = Self.hull(car, hulls, colorSeat)
            let hostCar = OnlineSeating.localCar(car, seat: colorSeat)
            let tint = ShipPalette.sk(hostCar)
            // Every pilot's workbench parts, their own and what came by wire.
            let fitted = parts[car] ?? []
            let model = Race3DHull(hull, build: HullBuild(hull: hull, parts: fitted))
            let extent = max(1, model.outline.map { max(abs($0.x), abs($0.y)) }.max() ?? 1)
            let k = Float(radius * HullBank.visualScale * Self.scale) / extent
            let body = SCNNode(), node = model.body(tint: tint, shine: car == 0)
            node.simdScale = SIMD3(repeating: k)
            body.addChildNode(node)
            let flame = model.flame(), light = model.magnetLight(tint: tint)
            node.addChildNode(flame)
            node.addChildNode(light)

            func outline(overAll: Bool) -> SCNGeometry {
                let path = UIBezierPath()
                for (k, p) in model.outline.enumerated() {
                    let at = CGPoint(x: CGFloat(p.x), y: CGFloat(p.y))
                    if k == 0 { path.move(to: at) } else { path.addLine(to: at) }
                }
                path.close()
                let shape = SCNShape(path: path, extrusionDepth: 0)
                shape.firstMaterial?.lightingModel = .constant
                shape.firstMaterial?.diffuse.contents = tint
                shape.firstMaterial?.isDoubleSided = true
                shape.firstMaterial?.readsFromDepthBuffer = !overAll
                shape.firstMaterial?.writesToDepthBuffer = false
                return shape
            }
            let shadow = outline(overAll: false)
            let trail = (0 ..< TrackScene.ghostsPerShip).map { _ in
                let copy = SCNNode(geometry: shadow)
                copy.castsShadow = false
                copy.renderingOrder = 72
                copy.isHidden = true
                shipLayer.addChildNode(copy)
                return copy
            }
            if car == 0 {
                let shape = outline(overAll: true)
                ghost = SCNNode(geometry: shape)
                ghost.castsShadow = false
                ghost.renderingOrder = 95
                ghost.opacity = 0
                node.addChildNode(ghost)
                node.addChildNode(model.edgeLight(tint: tint))
                let ring = SCNTorus(ringRadius: CGFloat(extent) * 1.25, pipeRadius: 0.6)
                ring.firstMaterial?.lightingModel = .constant
                ring.firstMaterial?.diffuse.contents = UIColor(red: 0.3, green: 0.86, blue: 1, alpha: 0.7)
                let ringNode = SCNNode(geometry: ring)
                // A torus lies in x-z: stand it up into the hull's x-y plane.
                ringNode.eulerAngles.x = .pi / 2
                ringNode.simdPosition = SIMD3(0, 0, 0.5)
                ringNode.castsShadow = false
                node.addChildNode(ringNode)
            }
            if car == 0 {
                // The pilot's own magnets really light the road: one lamp, not
                // ten, because every one is paid for on every lit pixel.
                let lamp = SCNNode()
                lamp.light = SCNLight()
                lamp.light?.type = .omni
                lamp.light?.color = tint
                lamp.light?.intensity = 1400
                lamp.light?.attenuationStartDistance = CGFloat(radius * Self.scale)
                lamp.light?.attenuationEndDistance = CGFloat(radius * Self.scale * 6)
                lamp.simdPosition.z = Float(radius * Self.scale * 1.1)
                body.addChildNode(lamp)
            }
            shipLayer.addChildNode(body)
            let ship = Ship(node: body, model: node, flame: flame, light: light, unit: k, hull: hull, parts: fitted, tint: hostCar, colour: tint, trail: trail)
            shipLayer.addChildNode(ship.tag.node)
            if car == 0 {
                let gears = Race3DGears(jets: model.jets)
                node.addChildNode(gears.node)
                ship.gears = gears
            }
            return ship
        }
    }
}

// MARK: - The view

/// The SceneKit view laid over the SpriteKit race while the 3D view is on.
struct Race3DView: UIViewRepresentable {
    let scene: TrackScene
    var onlineFrameRate: Int? = nil

    func makeUIView(context: Context) -> SCNView {
        let stage = scene.stage3D ?? Race3DStage()
        scene.stage3D = stage
        let view = SCNView()
        view.scene = stage.scene
        view.pointOfView = stage.cameraNode
        view.antialiasingMode = .multisampling4X
        view.backgroundColor = .black
        view.isUserInteractionEnabled = false
        view.rendersContinuously = true
        view.isPlaying = true
        applyFrameRate(to: view)
        scene.showStage3D()
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        applyFrameRate(to: view)
        if scene.stage3D == nil, let stage = context.coordinator.stage {
            scene.stage3D = stage
        }
        context.coordinator.stage = scene.stage3D
    }

    static func dismantleUIView(_ view: SCNView, coordinator: Coordinator) {
        view.isPlaying = false
        coordinator.owner?.stage3D = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator(owner: scene) }

    final class Coordinator {
        weak var owner: TrackScene?
        var stage: Race3DStage?
        init(owner: TrackScene) { self.owner = owner }
    }

    private func applyFrameRate(to view: SCNView) {
        if let onlineFrameRate {
            view.preferredFramesPerSecond = OnlineFrameRate.effective(chosen: onlineFrameRate, lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
        } else {
            view.preferredFramesPerSecond = ProcessInfo.processInfo.isLowPowerModeEnabled ? 60 : 120
        }
    }
}

/// The 3D camera's two sliders, in Player Settings and over a paused race.
struct Race3DCameraSliders: View {
    @AppStorage(Race3DStage.angleKey) private var angle = Race3DStage.tiltDegrees
    @AppStorage(Race3DStage.zoomKey) private var zoom = Race3DStage.stockZoom
    @AppStorage(Race3DStage.leadKey) private var lead = Race3DStage.stockLead
    var details = true

    var body: some View {
        TuningSlider(title: "3D Camera Angle", value: $angle, range: Race3DStage.angleRange, step: 1,
                     readout: { "\(Int($0.rounded()))°" },
                     detail: details ? "0° looks straight down. More leans the camera back and shows more height." : nil)
        TuningSlider(title: "3D Camera Zoom", value: $zoom, range: Race3DStage.zoomRange, step: 0.05,
                     readout: { $0.formatted(.number.precision(.fractionLength(2))) + "×" },
                     detail: details ? "Higher is closer to your ship." : nil)
        TuningSlider(title: "3D Camera Lead", value: $lead, range: Race3DStage.leadRange, step: 0.05,
                     readout: { "\(Int(($0 * 100).rounded()))%" },
                     detail: details ? "How far ahead of your ship the camera looks. 0% keeps the ship dead centre." : nil)
    }
}

/// The sliders over the paused race itself, so each drag shows at once.
struct Race3DCameraPanel: View {
    let redraw: () -> Void
    let done: () -> Void
    @AppStorage(Race3DStage.angleKey) private var angle = Race3DStage.tiltDegrees
    @AppStorage(Race3DStage.zoomKey) private var zoom = Race3DStage.stockZoom

    var body: some View {
        HStack(spacing: 20) {
            Race3DCameraSliders(details: false)
            Button("Reset") { angle = Race3DStage.tiltDegrees; zoom = Race3DStage.stockZoom }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("camera-3d-reset")
            Button("Done", action: done)
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("camera-3d-done")
        }
        .font(.text(15, .semibold))
        .tint(.cyan)
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 18))
        .frame(maxWidth: 720)
        .onChange(of: angle) { redraw() }
        .onChange(of: zoom) { redraw() }
    }
}

extension TrackScene {
    /// Hand the 3D stage this frame, if the 3D view is up.
    func showStage3D() {
        guard let stage3D, let snapshot else { return }
        stage3D.show(snapshot, from: self)
    }
}
