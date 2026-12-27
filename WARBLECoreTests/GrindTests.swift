import Foundation
import Testing
import simd
@testable import WARBLECore

/// A loop with one long outside berm on its opening straight's right rail.
enum BermRig {
    static let track = TrackGeometry(blueprint: TrackBlueprint(id: "zz_lip", name: "Lip", blurb: "", pieces: [
        .straight(8, 0.6), .left(1.2, 120, 0.6), .flex(0.6), .left(1.6, 120, 0.6), .flex(0.6), .left(1.6, 120, 0.6),
    ], berms: [.init(side: .right, from: .init(piece: 0, along: 0.05), to: .init(piece: 0, along: 0.95))]))
    static let start = track.sampleIndex(atArcLength: track.arcLength(of: .init(piece: 0, along: 0.25))!)
}

/// A spine is a snowboard box and a berm's lip a rail that holds you (Ian's
/// dial-in sheet, 2026-12-26); a jump's landing wall is settled onto, not slapped.
@Suite struct GrindTests {
    private static func spined() -> TrackGeometry {
        var blueprint = TrackCatalog.builtInBlueprints.first { $0.id == "oval" }!
        blueprint.islands = [.init(at: .init(piece: 0, along: 0.5), across: 0.3, length: 2, width: 0.22, spine: true)]
        return TrackGeometry(blueprint: blueprint)
    }

    /// A ship set down on the spine's bar at its middle, sliding across it at
    /// `across` ship radii a second.
    private static func onTop(_ track: TrackGeometry, off: Double = 0, across: Double = 0, turned: Double = 0) -> TrackEngine {
        var configuration = TrackTuningSnapshot(glideMode: .float).configuration
        configuration.rivalCount = 0
        var race = TrackEngine(track: track, configuration: configuration, laps: 3)
        let i = track.spineFace.indices.max { track.spineFace[$0] < track.spineFace[$1] }!
        let sample = track.samples[i], radius = configuration.shipRadius
        race.state.cars[0].position = sample.point + sample.normal * (track.spineOffset[i] + off * radius)
        race.state.cars[0].velocity = sample.tangent + sample.normal * (across * radius)
        race.state.cars[0].heading = atan2(sample.tangent.y, sample.tangent.x) + turned
        race.state.cars[0].sampleIndex = i
        race.state.cars[0].lapProgress = 0.1
        race.state.phase = .racing
        return race
    }

    private static func fly(_ race: inout TrackEngine, _ ticks: Int, torque: Double = 0, thrust: Bool = false) {
        for _ in 0 ..< ticks { race.step(input: PlayerInput(tick: race.state.tick, torque: torque, thrust: thrust)) }
    }

    private static func sideways(_ race: TrackEngine) -> Double {
        let car = race.state.cars[0]
        return simd_dot(car.velocity, race.track.samples[car.sampleIndex].normal) / race.configuration.shipRadius
    }

    @Test func aSpineIsABoxYouSlideTheWayYouCameOn() {
        let track = Self.spined()
        var race = Self.onTop(track, off: -0.2, across: 1.5)
        Self.fly(&race, 24)
        #expect(race.state.cars[0].grind.spine)
        #expect(abs(Self.sideways(race) - 1.5) < 0.05, "it kept sliding, at \(Self.sideways(race))")
        // Turning alone only points the nose.
        var turning = Self.onTop(track, off: -0.2, across: 1.5)
        Self.fly(&turning, 24, torque: 1)
        #expect(abs(Self.sideways(turning) - 1.5) < 0.05)
        #expect(abs(turning.state.cars[0].heading - race.state.cars[0].heading) > 0.3)
        // Thrust with the nose turned against the slide slows it.
        var feathered = Self.onTop(track, off: -0.2, across: 1.5, turned: -1.2)
        Self.fly(&feathered, 24, thrust: true)
        #expect(Self.sideways(feathered) < 1.2, "feathered to \(Self.sideways(feathered))")
    }

    @Test func aSpineLetsGoEitherSideAndItsSlopesPushYouOff() {
        for way in [-1.0, 1.0] {
            var race = Self.onTop(Self.spined(), across: 5 * way)
            Self.fly(&race, 36)
            #expect(!race.state.cars[0].grind.active)
            #expect(Self.sideways(race) * way > 5.2, "the slope sped it off: \(Self.sideways(race))")
        }
    }

    @Test func theRailIsElectric() {
        var race = Self.onTop(Self.spined())
        Self.fly(&race, 36)
        #expect(race.state.cars[0].grind.spine)
        // A small lift, never a launch (Ian 2026-12-26: "maybe a 5% to 10% boost").
        #expect(race.state.cars[0].speed > 1.0, "\(race.state.cars[0].speed)")
        #expect(race.state.cars[0].speed <= TrackEngine.raceTop(race.configuration) * TrackGrind.spineCeiling + 1e-6)
    }

    /// A ship at rest across a berm at `gap` lip-lock reaches short of its edge.
    private static func onLip(gap: Double, turned: Double = 0) -> TrackEngine {
        var configuration = TrackTuningSnapshot(glideMode: .float).configuration
        configuration.rivalCount = 0
        let track = BermRig.track
        var race = TrackEngine(track: track, configuration: configuration, laps: 3)
        let i = BermRig.start, sample = track.samples[i]
        let limit = track.rightWidth[i] - configuration.shipRadius
        race.state.cars[0].position = sample.point - sample.normal * (limit - gap * TrackEngine.lipReach * configuration.shipRadius)
        race.state.cars[0].velocity = sample.tangent
        race.state.cars[0].heading = atan2(sample.tangent.y, sample.tangent.x) + turned
        race.state.cars[0].sampleIndex = i
        race.state.cars[0].lapProgress = 0.1
        race.state.phase = .racing
        return race
    }

    @Test func allTheWayUpABermLocksInAndShortOfItComesBackDown() {
        var locked = Self.onLip(gap: 0.5)
        Self.fly(&locked, 60)
        // Nothing holds a ship on the lip rail (Ian 2026-12-27: "It should be
        // hard to stay on"): coasting, the face takes it back down.
        #expect(!locked.state.cars[0].grind.active)
        // The hull never leans off the outside: this berm is on the right.
        #expect(locked.state.cars[0].grind.tilt >= 0)
        // Riding the lip rail nose out is a ride, not a string of hits.
        var pressed = Self.onLip(gap: 0.5, turned: -0.3), hits = 0
        for _ in 0 ..< 90 {
            Self.fly(&pressed, 1, thrust: true)
            hits += pressed.lastEvents.filter { if case .railStrike = $0 { true } else { false } }.count
        }
        #expect(hits <= 1, "\(hits) hits")
        var short = Self.onLip(gap: 3)
        Self.fly(&short, 60)
        #expect(!short.state.cars[0].grind.active)
        // Thrust with the nose turned in leaves whenever the pilot wants.
        var leaving = Self.onLip(gap: 0.2, turned: 0.9)
        Self.fly(&leaving, 50, thrust: true)
        #expect(!leaving.state.cars[0].grind.active, "\(leaving.state.cars[0].railOffset) \(Self.sideways(leaving))")
    }

    /// Steering, feathering and coasting on the bar, a guest who hears the
    /// host ten times a second flies the same grind.
    @Test func aGuestGrindsAsTheHostDoes() throws {
        for lip in [false, true] {
            let track = lip ? BermRig.track : Self.spined()
            var host = lip ? Self.onLip(gap: 0.3) : Self.onTop(track, off: -0.2, across: 0.5)
            var guest = host.state.cars[0]
            var paid = 0
            for tick in 0 ..< 60 {
                let input = PlayerInput(tick: host.state.tick, torque: tick % 20 < 5 ? 1 : 0, thrust: tick % 3 == 0)
                host.step(input: input)
                guest = TrackEngine.stepShip(guest, control: input, track: track, configuration: host.configuration,
                                             deformation: host.state.deformation, rutMap: host.state.rutMap, phase: .racing).car
                let truth = host.state.cars[0]
                #expect(simd_distance(guest.position, truth.position) < 1e-3, "lip \(lip) tick \(tick) \(truth.railOffset) \(guest.railOffset) \(truth.speed) \(guest.speed) \(truth.grind) \(guest.grind)")
                #expect(abs(guest.speed - truth.speed) < 1e-2, "lip \(lip) tick \(tick) \(truth.railOffset) \(guest.railOffset) \(truth.speed) \(guest.speed) \(truth.grind) \(guest.grind)")
                #expect(guest.grind.active == truth.grind.active && guest.grind.spine == truth.grind.spine, "lip \(lip) tick \(tick) \(truth.railOffset) \(guest.railOffset) \(truth.speed) \(guest.speed) \(truth.grind) \(guest.grind)")
                paid += truth.grind.active ? 1 : 0
                if tick % 12 == 11 {
                    guest = RaceSnapshot(host.state).state(deformation: host.state.deformation).cars[0]
                }
            }
            #expect(paid > (lip ? 2 : 15), "lip \(lip) paid \(paid)")
        }
    }

    /// Every rhythm throw on every built-in, at three speeds: how many still
    /// slap the wall they land on (turned over 15 degrees in a tick). Counting only real landings, it was
    /// 120 of 276 before the soft landing.
    @Test func aThrownShipSettlesOntoTheFarWall() {
        let configuration = TrackTuningSnapshot(glideMode: .float).configuration
        var flights = 0, slaps = 0
        for track in TrackCatalog.all.map({ TrackCatalog.track(id: $0.id) }) {
            for (pin, next) in zip(track.rhythmPockets, track.rhythmPockets.dropFirst()) where pin.rhythm == next.rhythm {
                for speed in [1.0, 1.6, 2.4] {
                    guard let path = TrackEngine.tossFlight(on: track, from: pin, to: next, configuration: configuration, speed: speed)?.path,
                          path.count > 3, path.count < 260 else { continue } // later than that it has coasted off to some corner
                    flights += 1
                    let turns = (max(1, path.count - 4) ..< path.count - 1).map { k in
                        let a = simd_normalize(path[k] - path[k - 1]), b = simd_normalize(path[k + 1] - path[k])
                        return acos(max(-1, min(1, simd_dot(a, b)))) * 180 / .pi
                    }
                    slaps += turns.max()! > 15 ? 1 : 0
                }
            }
        }
        #expect(flights > 100)
        // 68 of 203 since the throw's boost was halved (sim 134).
        #expect(Double(slaps) < Double(flights) * 0.36, "\(slaps) of \(flights) slap")
    }
}
