import Foundation
import Testing
import simd
@testable import WARBLECore

/// Grinds last as long as the pilot stays on the green, and a jump's landing
/// wall is settled onto, not slapped (Ian 2026-12-26).
@Suite struct GrindTests {
    private static func spined() -> TrackGeometry {
        var blueprint = TrackCatalog.builtInBlueprints.first { $0.id == "oval" }!
        blueprint.islands = [.init(at: .init(piece: 0, along: 0.5), across: 0.3, length: 2, width: 0.22, spine: true)]
        return TrackGeometry(blueprint: blueprint)
    }

    /// A ship set down on the spine's top at its middle, flying along it.
    private static func onTop(_ track: TrackGeometry, off: Double = 0) -> TrackEngine {
        var configuration = TrackTuningSnapshot(glideMode: .float).configuration
        configuration.rivalCount = 0
        var race = TrackEngine(track: track, configuration: configuration, laps: 3)
        let i = track.spineFace.indices.max { track.spineFace[$0] < track.spineFace[$1] }!
        let sample = track.samples[i]
        race.state.cars[0].position = sample.point + sample.normal * (track.spineOffset[i] + off)
        race.state.cars[0].velocity = sample.tangent
        race.state.cars[0].heading = atan2(sample.tangent.y, sample.tangent.x)
        race.state.cars[0].sampleIndex = i
        race.state.cars[0].lapProgress = 0.1
        race.state.phase = .racing
        return race
    }

    @Test func aSpinesTopIsAGrindWhereverItStandsAcrossTheRoad() {
        let track = Self.spined()
        var race = Self.onTop(track)
        var ticks = 0
        for _ in 0 ..< 48 {
            race.step(input: PlayerInput(tick: race.state.tick, torque: 0, thrust: false))
            ticks += race.state.cars[0].grind.balanced ? 1 : 0
        }
        #expect(ticks > 40, "the grind held \(ticks) of 48 ticks")
        #expect(race.state.cars[0].speed > 1.3)
        // Beside the spine there is nothing to grind.
        var beside = Self.onTop(track, off: -0.3)
        beside.step(input: PlayerInput(tick: beside.state.tick, torque: 0, thrust: false))
        #expect(!beside.state.cars[0].grind.active)
    }

    @Test func theFlatTopIsPartOfTheSpineNotTheWholeRoad() {
        let track = Self.spined()
        let top = track.spineGrind.max()!, reach = track.spineReach.max()!
        #expect(top < 0.11 && top > 0.03)
        #expect(reach > top)
    }

    @Test func letGoAndTheHullRightsItself() {
        var state = TrackGrind.State()
        for _ in 0 ..< 240 { #expect(TrackGrind.step(state: &state, onRail: true, steer: 0, stepDuration: 1 / 120)) }
        for _ in 0 ..< 8 { _ = TrackGrind.step(state: &state, onRail: true, steer: 1, stepDuration: 1 / 120) }
        #expect(state.balanced, "a tap does not end it")
        for _ in 0 ..< 60 { _ = TrackGrind.step(state: &state, onRail: true, steer: 1, stepDuration: 1 / 120) }
        #expect(!state.active, "a held steer rolls off")
        for _ in 0 ..< 60 { _ = TrackGrind.step(state: &state, onRail: true, steer: 0, stepDuration: 1 / 120) }
        #expect(state.balanced)
        _ = TrackGrind.step(state: &state, onRail: false, steer: 0, stepDuration: 1 / 120)
        #expect(!state.active && !state.balanced, "off the green the grind is over")
    }

    /// Tapping and holding steer on the green, a guest who hears the host ten
    /// times a second flies the same grind, tilt and roll-off included.
    @Test func aGuestGrindsAsTheHostDoes() throws {
        let track = Self.spined()
        var host = Self.onTop(track)
        var guest = host.state.cars[0]
        var paid = 0, tipped = 0.0
        for tick in 0 ..< 60 {
            let steer = tick < 10 ? 0.0 : tick < 16 ? 1.0 : tick < 28 ? 0.0 : 1.0
            let input = PlayerInput(tick: host.state.tick, torque: steer, thrust: true)
            host.step(input: input)
            guest = TrackEngine.stepShip(guest, control: input, track: track, configuration: host.configuration,
                                         deformation: host.state.deformation, rutMap: host.state.rutMap, phase: .racing).car
            let truth = host.state.cars[0]
            #expect(simd_distance(guest.position, truth.position) < 1e-3, "tick \(tick)")
            #expect(abs(guest.speed - truth.speed) < 1e-2, "tick \(tick)")
            #expect(abs(guest.grind.tilt - truth.grind.tilt) < 1e-3, "tick \(tick)")
            #expect(guest.grind.balanced == truth.grind.balanced && guest.grind.active == truth.grind.active, "tick \(tick)")
            paid += truth.grind.balanced ? 1 : 0
            tipped = max(tipped, abs(truth.grind.tilt))
            if tick % 12 == 11 {
                guest = RaceSnapshot(host.state).state(deformation: host.state.deformation).cars[0]
            }
        }
        #expect(paid > 20 && tipped > 0.3, "paid \(paid), tipped \(tipped)")
    }

    /// Every rhythm throw on every built-in, at three speeds: how many still
    /// slap the wall they land on (turned over 15 degrees in a tick). It was
    /// 120 of 276 before the soft landing.
    @Test func aThrownShipSettlesOntoTheFarWall() {
        let configuration = TrackTuningSnapshot(glideMode: .float).configuration
        var flights = 0, slaps = 0
        for track in TrackCatalog.all.map({ TrackCatalog.track(id: $0.id) }) {
            for (pin, next) in zip(track.rhythmPockets, track.rhythmPockets.dropFirst()) where pin.rhythm == next.rhythm {
                for speed in [1.0, 1.6, 2.4] {
                    guard let path = TrackEngine.tossFlight(on: track, from: pin, to: next, configuration: configuration, speed: speed)?.path,
                          path.count > 3 else { continue }
                    flights += 1
                    let turns = (max(1, path.count - 4) ..< path.count - 1).map { k in
                        let a = simd_normalize(path[k] - path[k - 1]), b = simd_normalize(path[k + 1] - path[k])
                        return acos(max(-1, min(1, simd_dot(a, b)))) * 180 / .pi
                    }
                    slaps += turns.max()! > 15 ? 1 : 0
                }
            }
        }
        #expect(flights > 200)
        #expect(Double(slaps) < Double(flights) * 0.32, "\(slaps) of \(flights) slap")
    }
}
