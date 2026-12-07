import Foundation
import Testing
import simd
@testable import WARBLECore

/// A rose of `passes` petals (an odd number): that many straights through one
/// middle point, each joined to the next by a loop. Every pass crosses all
/// the others at the same spot -- the many-way overlap the builder lets
/// anyone draw. `raised` marks which straights the author put on a bridge.
private func rose(passes: Int = 3, raised: Set<Int> = [], halfWidth: Double = 0.2, radius: Double = 0.6) -> TrackBlueprint {
    let k = Double(passes)
    let turn = 180 + 180 / k
    // Half of each straight: out from the middle to where its loop starts.
    let leg = radius * sin((turn / 2) * .pi / 180) / sin((90 / k) * .pi / 180)
    var pieces: [TrackBlueprint.Piece] = []
    for pass in 0 ..< passes {
        var straight = pass < 2 ? TrackBlueprint.Piece.flex(halfWidth) : .straight(2 * leg, halfWidth)
        straight.raised = raised.contains(pass)
        pieces += [straight, .left(radius, turn, halfWidth)]
    }
    return TrackBlueprint(id: "custom_rose", name: "Rose", blurb: "Many ways through one spot.", pieces: pieces)
}

/// The sample on each straight nearest the shared middle, in lap order.
private func middles(_ track: TrackGeometry) -> [Int] {
    var low = SIMD2<Double>(repeating: .infinity), high = -low
    for index in track.pieceSpans.indices where index.isMultiple(of: 2) {
        let span = track.pieceSpans[index]
        let mid = track.sampleIndex(atArcLength: (span.lowerBound + span.upperBound) / 2)
        low = simd_min(low, track.samples[mid].point)
        high = simd_max(high, track.samples[mid].point)
    }
    return track.pieceSpans.indices.filter { $0.isMultiple(of: 2) }.map { index in
        let span = track.pieceSpans[index]
        return track.sampleIndex(atArcLength: (span.lowerBound + span.upperBound) / 2)
    }
}

private extension TrackEngine {
    mutating func drop(_ car: Int, at index: Int, speed: Double) {
        let sample = track.samples[index]
        state.cars[car] = CarState(
            position: sample.point,
            heading: atan2(sample.tangent.y, sample.tangent.x),
            velocity: sample.tangent * speed,
            sampleIndex: index,
            lapProgress: sample.arcLength / track.totalLength,
            lastProgress: sample.arcLength / track.totalLength
        )
        state.phase = .racing
    }
}

@Suite("Bridge tiers")
struct BridgeTierTests {
    // MARK: Reproduction (old API only: fails on main before tiers)

    @Test("Three roads through one spot with one bridge: no two pass on one level")
    func threeWayIsNotFlat() {
        let track = TrackGeometry(blueprint: rose(raised: [0]))
        let middle = middles(track)
        #expect(middle.count == 3)
        // All three straights really meet at one point.
        for a in middle { for b in middle { #expect(simd_distance(track.samples[a].point, track.samples[b].point) < 0.02) } }
        for a in 0 ..< 3 {
            for b in (a + 1) ..< 3 {
                #expect(!track.sameLevel(middle[a], middle[b]), "passes \(a) and \(b) cross on one level")
            }
        }
    }

    @Test("Three ships through a three-way crossing at once never touch or swap levels")
    func noCrossTierContact() {
        var configuration = TrackConfiguration()
        configuration.rivalCount = 2
        var race = TrackEngine(track: TrackGeometry(blueprint: rose(raised: [0])), configuration: configuration, laps: 2)
        let track = race.track
        let middle = middles(track)
        // Each a little way back from the middle so they meet in it together.
        for car in 0 ..< 3 {
            let back = track.sampleIndex(atArcLength: track.samples[middle[car]].arcLength - 0.25)
            race.drop(car, at: back, speed: 1.0)
        }
        let start = (0 ..< 3).map { track.tier(middle[$0]) }
        var touched = false
        for _ in 0 ..< 40 {
            race.step(input: PlayerInput(tick: race.state.tick, torque: 0, thrust: false))
            if race.lastEvents.contains(where: { if case .shipContact = $0 { return true }; return false }) { touched = true }
            for car in 0 ..< 3 {
                let index = race.state.cars[car].sampleIndex
                let along = abs(track.samples[index].arcLength - track.samples[middle[car]].arcLength)
                #expect(min(along, track.totalLength - along) < 0.8, "car \(car) snapped onto another pass")
            }
        }
        #expect(Set(start).count == 3)
        #expect(!touched)
        for car in 0 ..< 3 { #expect(race.state.cars[car].damage == 0, "car \(car) took damage") }
    }

    // MARK: Stacking

    @Test("A three-way overlap gets three distinct tiers", arguments: [Set<Int>(), [0], [1], [0, 2], [0, 1, 2]])
    func threeTiers(raised: Set<Int>) {
        let track = TrackGeometry(blueprint: rose(raised: raised))
        let middle = middles(track)
        #expect(track.crossings.count == 1)
        let crossing = track.crossings[0]
        #expect(crossing.passes.count == 3)
        #expect(crossing.problem == nil)
        #expect(Set(middle.map(track.tier)) .count == 3, "tiers \(middle.map(track.tier))")
        #expect(crossing.passes.map(\.tier) == crossing.passes.map(\.tier).sorted())
        // Over the overlap itself every level is flat, a whole tier apart.
        for index in middle { #expect(abs(track.deck[index] - track.deck[index].rounded()) < 1e-9) }
        // Never lowered below what the author asked for, unless every
        // stretch was a bridge and the stack had to start lower to fit.
        if raised.count < 3 { for pass in crossing.passes { #expect(pass.tier >= pass.authored) } }
        // An authored bridge stays over every road that was on the ground.
        if raised.count == 1, let up = raised.first {
            #expect(middle.allSatisfy { track.tier($0) <= track.tier(middle[up]) })
        }
    }

    @Test("Ramps up to a second tier are no steeper than an ordinary bridge")
    func rampsStayDrivable() {
        let reference = TrackCatalog.track(id: "crossover")
        func steepest(_ track: TrackGeometry) -> Double {
            var worst = 0.0
            for index in track.samples.indices {
                let next = (index + 1) % track.samples.count
                worst = max(worst, abs(track.deck[next] - track.deck[index]) / max(1e-9, track.segmentLength[index]))
            }
            return worst
        }
        let track = TrackGeometry(blueprint: rose(raised: [0]))
        #expect(track.topTier == 2)
        #expect(steepest(track) <= steepest(reference) * 1.05, "\(steepest(track)) vs \(steepest(reference))")
    }

    @Test("The same layout always stacks the same way")
    func deterministic() {
        let a = TrackGeometry(blueprint: rose(raised: [0]))
        let b = TrackGeometry(blueprint: rose(raised: [0]))
        #expect(a.deck == b.deck)
        #expect(a.crossings == b.crossings)
        // Through JSON, as a saved track comes back.
        let data = try! JSONEncoder().encode(rose(raised: [0]))
        let c = TrackGeometry(blueprint: try! JSONDecoder().decode(TrackBlueprint.self, from: data))
        #expect(a.deck == c.deck)
    }

    @Test("Too many roads through one spot is flagged, not stacked flat")
    func tooManyPasses() {
        let track = TrackGeometry(blueprint: rose(passes: 5, radius: 0.5))
        #expect(track.crossings.contains { $0.passes.count == 5 })
        #expect(track.unsafeCrossings.contains { $0.problem == .tooManyPasses })
        #expect(track.topTier == TrackGeometry.tierLimit - 1)
    }

    /// Three straights of `each` through the origin, 60° apart, end to end
    /// round a lap of `3 * each`: the ramps have that much road and no more.
    private static func packed(each: Double, halfWidth: Double = 0.2) -> (samples: [TrackGeometry.Sample], width: [Double], length: Double) {
        let spacing = 0.01
        let per = Int((each / spacing).rounded())
        var samples: [TrackGeometry.Sample] = []
        for pass in 0 ..< 3 {
            let angle = Double(pass) * .pi / 3
            let tangent = SIMD2(cos(angle), sin(angle))
            for k in 0 ..< per {
                let along = Double(k) * spacing - each / 2
                samples.append(.init(point: tangent * along, tangent: tangent, normal: SIMD2(-tangent.y, tangent.x), arcLength: Double(samples.count) * spacing))
            }
        }
        return (samples, Array(repeating: halfWidth, count: samples.count), Double(samples.count) * spacing)
    }

    @Test("Ramps with no room to climb are flagged; with room they are not")
    func tooLittleRunUp() {
        func stack(_ each: Double) -> [TrackGeometry.Crossing] {
            let lap = Self.packed(each: each)
            return TrackGeometry.stackTiers(height: Array(repeating: 0, count: lap.samples.count), samples: lap.samples, left: lap.width, right: lap.width, length: lap.length).crossings
        }
        let cramped = stack(1.3)
        #expect(cramped.count == 1)
        #expect(cramped.first?.problem == .tooLittleRunUp, "\(cramped)")
        let roomy = stack(4.0)
        #expect(roomy.count == 1)
        #expect(roomy.first?.problem == nil, "\(roomy)")
        #expect(roomy.first?.passes.map(\.tier) == [0, 1, 2])
    }

    @Test("The builder says why a crossing is unsafe, and when it stacked one")
    func builderNotice() {
        #expect(TrackGeometry(blueprint: rose(passes: 5, radius: 0.5)).crossingNotice?.unsafe == true)
        let stacked = TrackGeometry(blueprint: rose(raised: [0])).crossingNotice
        #expect(stacked?.unsafe == false)
        #expect(stacked?.text.contains("over the top") == true)
        #expect(TrackCatalog.track(id: "crossover").crossingNotice == nil)
    }

    @Test("Stacking costs less than building the track it stacks")
    func stackingCost() {
        let track = TrackCatalog.track(id: "koru")
        let clock = ContinuousClock()
        // Both measured in the same breath, so machine load cancels out.
        let stack = clock.measure {
            _ = TrackGeometry.stackTiers(height: track.height, samples: track.samples, left: track.leftWidth, right: track.rightWidth, length: track.totalLength)
        }
        let whole = clock.measure { _ = TrackGeometry(blueprint: track.blueprint) }
        #expect(stack < whole, "stack \(stack) vs whole build \(whole)")
    }

    // MARK: Compatibility

    /// Built-ins laid out for the third level on purpose.
    static let stackedBuiltIns: Set<String> = ["meollow"]

    @Test("Built-in tracks keep their levels exactly", arguments: TrackCatalog.blueprints.map(\.id).filter { !stackedBuiltIns.contains($0) })
    func builtInsUnchanged(id: String) {
        let track = TrackCatalog.track(id: id)
        #expect(track.crossings.allSatisfy { !$0.restacked }, "\(id) restacked")
        #expect(track.topTier <= 1)
        #expect(track.deck == track.height)
        #expect(track.unsafeCrossings.isEmpty, "\(id): \(track.unsafeCrossings)")
        for crossing in track.crossings {
            #expect(crossing.passes.allSatisfy { $0.tier == $0.authored }, "\(id): \(crossing)")
        }
        // Every built-in that crosses itself does so over a bridge.
        #expect(track.crossings.isEmpty || track.hasBridges)
    }

    @Test("Meollow's second deck goes over both roads below it, cleanly")
    func meollowStacksThree() {
        let track = TrackCatalog.track(id: "meollow")
        #expect(track.topTier == 2)
        #expect(track.unsafeCrossings.isEmpty, "\(track.unsafeCrossings)")
        #expect(track.crossings.contains { $0.restacked && $0.passes.map(\.tier) == [0, 1, 2] })
    }

    @Test("A two-way crossing with one bridge is left exactly as authored")
    func twoWayUnchanged() {
        // The figure eight as laid out in code: one bridge over the middle.
        let rebuilt = TrackGeometry(blueprint: TrackCatalog.templates.first { $0.id == "crossover" }!)
        #expect(rebuilt.deck == rebuilt.height)
        #expect(!rebuilt.crossings.isEmpty)
        for crossing in rebuilt.crossings {
            #expect(crossing.passes.map(\.tier) == [0, 1])
            #expect(crossing.passes.map(\.authored) == [0, 1])
            #expect(!crossing.restacked && crossing.problem == nil)
        }
    }

    @Test("A saved track from before tiers decodes and stacks")
    func oldSaveDecodes() throws {
        // Saved before tiers: pieces carry only `raised`.
        var json = "{\"id\":\"custom_rose\",\"name\":\"Rose\",\"blurb\":\"\",\"pieces\":["
        let leg = 0.6 * 3.0.squareRoot()
        let pieces = (0 ..< 3).map { pass -> String in
            let shape = pass < 2 ? "{\"flex\":{}}" : "{\"straight\":{\"_0\":\(2 * leg)}}"
            return "{\"halfWidth\":0.2,\"raised\":\(pass == 0),\"shape\":\(shape)},{\"halfWidth\":0.2,\"raised\":false,\"shape\":{\"arc\":{\"degrees\":240,\"radius\":0.6}}}"
        }
        json += pieces.joined(separator: ",") + "]}"
        let blueprint = try JSONDecoder().decode(TrackBlueprint.self, from: Data(json.utf8))
        let track = TrackGeometry(blueprint: blueprint)
        #expect(Set(middles(track).map(track.tier)).count == 3)
        // Nothing new is written back: the save format is unchanged.
        let written = String(decoding: try JSONEncoder().encode(blueprint), as: UTF8.self)
        #expect(!written.contains("tier"))
    }
}
