import Foundation
import Testing
import simd
@testable import WARBLECore

/// Stage B (sim 99): one impact soak for rails, berm rails, jump faces and
/// landing rails.
@Suite("Impact soak") struct ImpactSoakTests {
    static func configuration(_ tweak: (inout TrackConfiguration) -> Void = { _ in }) -> TrackConfiguration {
        var c = TrackTuningSnapshot.defaults.configuration
        c.rivalCount = 0
        tweak(&c)
        return c
    }

    @Test("The soak rises smoothly with how hard and how square a hit is, and never soaks it all")
    func soakCurve() {
        let c = Self.configuration()
        #expect(c.impactSoak == 0.6)
        // Soft or glancing: nothing.
        #expect(TrackEngine.impactSoak(into: 0.4, sine: 1, configuration: c) == 0)
        #expect(TrackEngine.impactSoak(into: 5, sine: 0.05, configuration: c) == 0)
        // Hard and square: the most.
        #expect(abs(TrackEngine.impactSoak(into: 3.5, sine: 1, configuration: c) - 0.6) < 1e-12)
        // Monotonic in both, never all of it, even with the knob forced up.
        var last = -1.0
        for into in stride(from: 0.0, through: 6, by: 0.25) {
            let s = TrackEngine.impactSoak(into: into, sine: 0.8, configuration: c)
            #expect(s >= last - 1e-12)
            last = s
        }
        last = -1
        for sine in stride(from: 0.0, through: 1, by: 0.05) {
            let s = TrackEngine.impactSoak(into: 2, sine: sine, configuration: c)
            #expect(s >= last - 1e-12)
            last = s
        }
        let greedy = Self.configuration { $0.impactSoak = 5 }
        #expect(TrackEngine.impactSoak(into: 9, sine: 1, configuration: greedy) <= 0.9)
        #expect(TrackTuningSnapshot(impactSoak: 5).impactSoak == TrackTuningSnapshot.impactSoakRange.upperBound)
        #expect(TrackTuningSnapshot.impactSoakRange.upperBound < 1)
    }

    /// One strike on the lab straight's plain right rail.
    static func hit(speed: Double, degrees: Double, configuration c: TrackConfiguration) -> (along: Double, back: Double, alongIn: Double, speedOut: Double) {
        let track = RailFeelTests.lab()
        let span = track.pieceSpans[RailFeelTests.straight]
        let index = track.sampleIndex(atArcLength: (span.lowerBound + span.upperBound) / 2)
        let sample = track.samples[index]
        let width = track.halfWidth(.right, index: index)
        let position = sample.point - sample.normal * (width - c.shipRadius)
        let placement = track.placement(of: position, near: index)
        let outward = placement.normal * RailSide.right.sign
        let a = degrees * .pi / 180
        var car = CarState(position: position, heading: atan2(placement.tangent.y, placement.tangent.x), sampleIndex: placement.sampleIndex)
        car.velocity = placement.tangent * (speed * cos(a)) + outward * (speed * sin(a))
        let into = simd_dot(car.velocity, outward)
        var events: [TrackEvent] = []
        TrackEngine.strike(car: &car, index: 0, side: .right, placement: placement, width: width, outward: outward, into: into, track: track, configuration: c, events: &events)
        return (simd_dot(car.velocity, placement.tangent), -simd_dot(car.velocity, outward), speed * cos(a), simd_length(car.velocity))
    }

    @Test("A hard square hit soaks some of its bounce, never the speed along the wall")
    func soakNeverTouchesAlong() {
        let on = Self.configuration()
        let off = Self.configuration { $0.impactSoak = 0 }
        for (speed, degrees) in [(5.0, 60.0), (4.0, 35.0), (2.0, 80.0), (6.0, 15.0)] {
            let soaked = Self.hit(speed: speed, degrees: degrees, configuration: on)
            let plain = Self.hit(speed: speed, degrees: degrees, configuration: off)
            #expect(abs(soaked.along - plain.along) < 1e-12, "along \(soaked.along) vs \(plain.along)")
            let into = speed * sin(degrees * .pi / 180)
            let share = TrackEngine.impactSoak(into: into, sine: sin(degrees * .pi / 180), configuration: on)
            #expect(abs(soaked.back - plain.back * (1 - share)) < 1e-9, "back \(soaked.back) vs \(plain.back) x \(1 - share)")
            // Some bounce is always left.
            if plain.back > 1e-6 { #expect(soaked.back > 0.1 * plain.back) }
        }
        // A 5-speed nose-first hit gives back clearly less.
        let square = Self.hit(speed: 5, degrees: 75, configuration: on), squarePlain = Self.hit(speed: 5, degrees: 75, configuration: off)
        #expect(square.back < squarePlain.back * 0.6)
    }

    @Test("A smooth landing keeps 98-100% of its speed")
    func smoothLandingsKeepTheirSpeed() {
        let c = Self.configuration()
        for speed in [2.0, 4.0, 6.0] {
            for degrees in [2.0, 5.0, 8.0] {
                let run = Self.hit(speed: speed, degrees: degrees, configuration: c)
                #expect(run.speedOut >= 0.98 * speed, "\(speed) at \(degrees) deg kept \(run.speedOut / speed)")
                #expect(run.speedOut <= speed + 1e-9)
            }
        }
    }

    @MainActor @Test("Impact soak, soft and hard are Race Tuning knobs: they reach the engine, clamp, persist; online they are stock")
    func knobs() {
        var tuning = TrackTuningSnapshot.defaults
        tuning.impactSoak = 0.3
        tuning.impactSoft = 1
        tuning.impactHard = 4
        #expect(tuning.configuration.impactSoak == 0.3)
        #expect(tuning.configuration.impactSoft == 1)
        #expect(tuning.configuration.impactHard == 4)
        #expect(TrackTuningSnapshot(impactHard: 99).impactHard == TrackTuningSnapshot.impactHardRange.upperBound)
        #expect(TrackTuningSnapshot(impactSoft: .nan).impactSoft == TrackTuningSnapshot.defaultImpactSoft)
        #expect(OnlineSeating.raceTuning(tuning, pilots: 2).impactSoak == TrackTuningSnapshot.defaultImpactSoak)
        let defaults = UserDefaults(suiteName: "ImpactSoakTests-\(UUID().uuidString)")!
        let store = TrackTuningStore(defaults: defaults)
        store.impactSoak = 0.2
        #expect(TrackTuningStore(defaults: defaults).snapshot.impactSoak == 0.2)
    }

    @Test("Islands are squishy: a hard square hit bounces back off an island softer, never not at all; the slide along it and a gentle touch are unchanged")
    func islandsAreSquishy() {
        let on = Self.configuration()
        let off = Self.configuration { $0.impactSoak = 0 }
        let normal = SIMD2<Double>(0, 1)
        for (speed, degrees) in [(5.0, 80.0), (4.0, 50.0), (3.0, 30.0), (0.4, 80.0)] {
            let a = degrees * .pi / 180
            let v = SIMD2<Double>(speed * cos(a), -speed * sin(a))
            let soaked = TrackEngine.islandBounce(v, normal: normal, configuration: on)
            let plain = TrackEngine.islandBounce(v, normal: normal, configuration: off)
            #expect(abs(soaked.x - plain.x) < 1e-12, "slide along the island untouched")
            let share = TrackEngine.impactSoak(into: speed * sin(a), sine: sin(a), configuration: on)
            #expect(abs(soaked.y - plain.y * (1 - share)) < 1e-12)
            #expect(soaked.y > 0.1 * plain.y, "never all of it")
            if speed * sin(a) < on.impactSoft { #expect(soaked == plain) }
        }
        // A 5-speed nose-first hit comes back off at under 60% of the old bounce.
        let v = SIMD2<Double>(0.5, -5)
        #expect(TrackEngine.islandBounce(v, normal: normal, configuration: on).y < 0.6 * TrackEngine.islandBounce(v, normal: normal, configuration: off).y)
        // The engine uses it.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try? String(contentsOf: root.appending(path: "WARBLECore/TrackEngine+Rails.swift"), encoding: .utf8)
        #expect(source?.contains("car.velocity = Self.islandBounce(car.velocity, normal: normal, configuration: configuration)") == true)
    }
}
