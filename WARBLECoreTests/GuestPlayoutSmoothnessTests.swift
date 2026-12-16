import Foundation
import Testing
import simd
@testable import WARBLECore

/// What a guest draws of the other ships when 30 Hz snapshots arrive late,
/// early and clumped, against a field flying a known path.
@Suite("Guest playout smoothness")
struct GuestPlayoutSmoothnessTests {
    enum Feed { case newestOnly, everyOneFrameStamped, everyOneTrueStamped }

    struct Stats {
        var maxError = 0.0
        var rmsError = 0.0
        var backwards = 0
        var frames = 0
        var delayRange = 0.0
        var maxDelay = 0.0
    }

    static let speed = 1.5
    static let radius = 2.0

    /// A field of three ships circling at constant speed, stamped at `tick`.
    static func state(at seconds: Double, template: TrackState) -> TrackState {
        var state = template
        state.phase = .racing
        state.timeScale = 1
        state.slowSeconds = 0
        state.tick = UInt64((seconds * 120).rounded())
        for index in state.cars.indices {
            let omega = speed / radius
            let theta = omega * seconds + Double(index) * 0.7
            state.cars[index].position = SIMD2(cos(theta), sin(theta)) * radius
            state.cars[index].velocity = SIMD2(-sin(theta), cos(theta)) * speed
            state.cars[index].heading = theta + .pi / 2
        }
        return state
    }

    static func truth(at seconds: Double, car: Int) -> SIMD2<Double> {
        let theta = speed / radius * seconds + Double(car) * 0.7
        return SIMD2(cos(theta), sin(theta)) * radius
    }

    /// Splitmix-style deterministic noise in 0 ..< 1.
    struct Noise {
        var state: UInt64
        mutating func next() -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
        }
    }

    /// Arrival times of snapshots sent at 30 Hz: a base one-way delay and a
    /// little jitter, with stalls where everything sent meanwhile lands
    /// together when the link comes back, in order.
    static func arrivals(seconds: Double, seed: UInt64, latency: Double = 0.03, stallsPerSecond: Double, stallRange: ClosedRange<Double>) -> [(sent: Double, arrived: Double)] {
        var noise = Noise(state: seed)
        var out: [(Double, Double)] = []
        var stallEnds = 0.0
        var last = 0.0
        var k = 0
        while Double(k) / 30 < seconds {
            let sent = Double(k) / 30
            if sent >= stallEnds, noise.next() < stallsPerSecond / 30 {
                stallEnds = sent + stallRange.lowerBound + noise.next() * (stallRange.upperBound - stallRange.lowerBound)
            }
            var arrived = sent + latency + noise.next() * 0.006
            if sent < stallEnds { arrived = max(arrived, stallEnds + noise.next() * 0.002) }
            arrived = max(arrived, last)
            last = arrived
            out.append((sent, arrived))
            k += 1
        }
        return out
    }

    static func run(feed: Feed, seconds: Double = 20, seed: UInt64, stallsPerSecond: Double = 1.5,
                    stallRange: ClosedRange<Double> = 0.08 ... 0.2, slowFrames: Bool = true, latency: Double = 0.03,
                    configure: (inout RaceSmoothing) -> Void = { _ in }) -> Stats {
        var tuning = TrackTuningSnapshot.defaults
        tuning.trackID = "oval"
        tuning.rivalCount = 2
        let engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: 3, pilots: 2)
        let template = engine.state
        var smoothing = RaceSmoothing()
        configure(&smoothing)
        let packets = arrivals(seconds: seconds, seed: seed, latency: latency, stallsPerSecond: stallsPerSecond, stallRange: stallRange)
        var noise = Noise(state: seed ^ 0xABCDEF)
        var next = 0
        var frame = 0.04
        var previousFrame = frame
        var previous: [SIMD2<Double>]?
        var stats = Stats()
        var sumSquares = 0.0
        var minDelay = Double.infinity
        var maxDelay = 0.0
        while frame < seconds - 0.3 {
            var due: [(sent: Double, arrived: Double)] = []
            while next < packets.count, packets[next].arrived <= frame {
                due.append(packets[next])
                next += 1
            }
            switch feed {
            case .newestOnly:
                if let newest = due.last { smoothing.insert(state(at: newest.sent, template: template), arrivedAt: frame) }
            case .everyOneFrameStamped:
                for packet in due { smoothing.insert(state(at: packet.sent, template: template), arrivedAt: frame) }
            case .everyOneTrueStamped:
                for packet in due { smoothing.insert(state(at: packet.sent, template: template), arrivedAt: packet.arrived) }
            }
            smoothing.decay(dt: frame - previousFrame)
            if frame > 2, let shown = smoothing.shown(at: frame, transit: latency) {
                let positions = shown.cars.map(\.position)
                if let previous {
                    let dt = frame - previousFrame
                    for car in 0 ..< 3 {
                        let step = positions[car] - previous[car]
                        let expected = speed * dt
                        let error = abs(simd_length(step) - expected)
                        stats.maxError = max(stats.maxError, error)
                        sumSquares += error * error
                        stats.frames += 1
                        let along = SIMD2(-sin(speed / radius * frame + Double(car) * 0.7), cos(speed / radius * frame + Double(car) * 0.7))
                        if simd_dot(step, along) < 0 { stats.backwards += 1 }
                    }
                }
                previous = positions
                minDelay = min(minDelay, smoothing.delay)
                maxDelay = max(maxDelay, smoothing.delay)
            }
            previousFrame = frame
            var dt = 1.0 / 60
            if slowFrames, noise.next() < 0.02 { dt = 0.057 + noise.next() * 0.018 }
            frame += dt
        }
        stats.rmsError = sqrt(sumSquares / Double(max(1, stats.frames)))
        stats.delayRange = maxDelay - minDelay
        stats.maxDelay = maxDelay
        return stats
    }

    private static func sweep(_ feed: Feed, stall: ClosedRange<Double>, rate: Double = 1.5, latency: Double = 0.03,
                               seeds: ClosedRange<UInt64> = 1 ... 8) -> (maxError: Double, rms: Double, backwards: Int, maxDelay: Double) {
        var worst = 0.0, rms = 0.0, back = 0, delay = 0.0
        for seed in seeds {
            let s = run(feed: feed, seed: seed, stallsPerSecond: rate, stallRange: stall, latency: latency)
            worst = max(worst, s.maxError)
            rms += s.rmsError / Double(seeds.count)
            back += s.backwards
            delay = max(delay, s.maxDelay)
        }
        return (worst, rms, back, delay)
    }

    // One frame of a ship at `speed` is 0.025; errors are measured against it.

    @Test("A steady link draws every rival at exactly its speed, slow frames and all")
    func steadyLinkIsSmooth() {
        for feed in [Feed.newestOnly, .everyOneFrameStamped, .everyOneTrueStamped] {
            let r = Self.sweep(feed, stall: 0.1 ... 0.1, rate: 0)
            // Stamped by frame, arrivals carry up to a frame of noise of
            // their own; stamped as they landed, they carry none.
            let limit = feed == .everyOneTrueStamped ? 0.001 : 0.008
            #expect(r.maxError < limit, "\(feed): stepped \(r.maxError) off a frame's motion")
            #expect(r.backwards == 0)
        }
    }

    @Test("Snapshots clumped by stalls of up to 200 ms never hop a rival more than a frame or run it backwards")
    func clumpedArrivalsStaySmooth() {
        for feed in [Feed.newestOnly, .everyOneFrameStamped, .everyOneTrueStamped] {
            for latency in [0.03, 0.08] {
                let r = Self.sweep(feed, stall: 0.08 ... 0.2, latency: latency)
                // Builds before 135: max 0.065 (2.6 frames), rms 0.0036.
                #expect(r.maxError < 0.025, "\(feed) at \(latency): hopped \(r.maxError)")
                #expect(r.rms < 0.0012, "\(feed) at \(latency): rms \(r.rms)")
                #expect(r.backwards == 0, "\(feed) at \(latency): ran backwards \(r.backwards) times")
            }
        }
    }

    @Test("Short stalls are absorbed with the buffer the link already asks for")
    func shortStallsStaySmooth() {
        let r = Self.sweep(.everyOneTrueStamped, stall: 0.03 ... 0.08)
        #expect(r.maxError < 0.008, "hopped \(r.maxError)")
        #expect(r.backwards == 0)
    }

    @Test("A clump does not stack worst-case snapshot delay on top of ping jitter")
    func isolatedClumpDoesNotCompoundJitter() {
        var tuning = TrackTuningSnapshot.defaults
        tuning.trackID = "oval"
        let template = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: 3, pilots: 2).state
        let base = RaceSmoothing.baseDelay(jitterMilliseconds: 30)
        var smoothing = RaceSmoothing(renderDelay: base)
        // A 120 ms pause every two seconds delivers four packets together.
        // The steady packets have up to 20 ms of additional variation.
        for i in 0..<300 {
            let sent = Double(i) / 30
            let offset = i % 60
            let jitter = Double(i % 3) * 0.01
            let delay = max(jitter, 0.12 - Double(offset) / 30)
            smoothing.insert(Self.state(at: sent, template: template), arrivedAt: sent + 0.03 + delay)
            #expect(smoothing.delay <= base + 0.01)
        }
    }

    @Test("The delay grows to cover a stall, never past its ceiling, and is given back on a steady link")
    func delayCoversAStallThenSettles() {
        var tuning = TrackTuningSnapshot.defaults
        tuning.trackID = "oval"
        tuning.rivalCount = 2
        let template = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: 3, pilots: 2).state
        var smoothing = RaceSmoothing()
        var arrivedAt = 0.03
        var sent = 0.0
        func deliver(until end: Double) {
            while arrivedAt < end {
                smoothing.insert(Self.state(at: sent, template: template), arrivedAt: arrivedAt)
                sent += 1.0 / 30
                arrivedAt += 1.0 / 30
            }
        }
        deliver(until: 3)
        #expect(smoothing.delay < smoothing.renderDelay + 0.01)
        // A 180 ms stall: the next packet lands three snapshots' worth late.
        arrivedAt += 0.18
        deliver(until: 4)
        #expect(smoothing.delay > 0.12, "delay stayed \(smoothing.delay) after a stall")
        #expect(smoothing.delay <= smoothing.maximumDelay)
        // Steady again for long enough to forget it.
        deliver(until: 14)
        #expect(smoothing.delay < smoothing.renderDelay + 0.01, "delay stayed \(smoothing.delay)")
    }

    @Test("A shift in the arrival clock bends the playhead's speed by at most the slew, never jumps it")
    func playheadSlewsInsteadOfJumping() {
        var tuning = TrackTuningSnapshot.defaults
        tuning.trackID = "oval"
        tuning.rivalCount = 2
        let template = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: 3, pilots: 2).state
        var smoothing = RaceSmoothing()
        var frame = 0.0
        var lastX: Double?
        var worstSpeed = 0.0
        var sent = 0.0
        var latency = 0.07
        while frame < 6 {
            while sent + latency <= frame {
                smoothing.insert(Self.state(at: sent, template: template), arrivedAt: sent + latency)
                sent += 1.0 / 30
            }
            // The path gets 40 ms faster for good at 3 s: every arrival
            // from then on says the host's clock is further along.
            // (Frames before 3 s ran on the slower path.)
            if frame >= 3 { latency = 0.03 }
            let shown = smoothing.shown(at: frame, transit: 0.03)
            if frame > 1, let shown {
                let x = shown.cars[1].position.x
                if let lastX { worstSpeed = max(worstSpeed, abs(x - lastX) / (1.0 / 60)) }
                lastX = x
            }
            frame += 1.0 / 60
        }
        #expect(worstSpeed < Self.speed * 1.2, "sped to \(worstSpeed)")
    }
}
