import Foundation
import Testing
@testable import WARBLECore

/// Ian, 2026-12-13: "Just make all online the same rules." Every board in an
/// online match draws at one agreed rate and flies one set of physics, the
/// host's, never its own sliders.
@Suite("Online same rules") struct OnlineSameRulesTests {
    // MARK: Frame rate

    @Test func everyBoardAt120AgreesOn120() {
        #expect(OnlineFrameRate.agreed(ceilings: [120, 120, 120]) == 120)
        #expect(OnlineFrameRate.agreed(ceilings: []) == 120)
    }

    @Test func oneBoardThatCannotDo120DropsEveryoneTo60() {
        #expect(OnlineFrameRate.agreed(ceilings: [120, 60, 120]) == 60)
        #expect(OnlineFrameRate.agreed(ceilings: [60]) == 60)
    }

    @Test func theAgreedRateIsTheSameOnEveryBoardWhateverTheOrder() {
        let ceilings = [120, 60, 120, 120]
        let host = OnlineFrameRate.agreed(ceilings: ceilings)
        for rotation in 0 ..< ceilings.count {
            let seen = Array(ceilings[rotation...] + ceilings[..<rotation])
            #expect(OnlineFrameRate.agreed(ceilings: seen) == host)
        }
    }

    @Test func aBoardsCeilingIsWhatItsDisplayCanShow() {
        // A 120 Hz panel, a 60 Hz iPad, a panel that reports 0, 90 Hz (60, not 120), 240 Hz.
        #expect(OnlineFrameRate.deviceCeiling(maximumFramesPerSecond: 120, lowPowerMode: false) == 120)
        #expect(OnlineFrameRate.deviceCeiling(maximumFramesPerSecond: 60, lowPowerMode: false) == 60)
        #expect(OnlineFrameRate.deviceCeiling(maximumFramesPerSecond: 0, lowPowerMode: false) == 60)
        #expect(OnlineFrameRate.deviceCeiling(maximumFramesPerSecond: 90, lowPowerMode: false) == 60)
        #expect(OnlineFrameRate.deviceCeiling(maximumFramesPerSecond: 240, lowPowerMode: false) == 120)
        // Low Power Mode holds a 120 panel to 60.
        #expect(OnlineFrameRate.deviceCeiling(maximumFramesPerSecond: 120, lowPowerMode: true) == 60)
    }

    /// The build 157 table: a 120 Hz phone host and an iPad that cannot show
    /// 120. The host's pick used to ride to the iPad, which logged 120 while
    /// drawing 60. Now the table agrees on 60 for both.
    @Test func aHostAt120AndAGuestAt60BothFlyAt60() throws {
        let hostCeiling = OnlineFrameRate.deviceCeiling(maximumFramesPerSecond: 120, lowPowerMode: false)
        let guestCeiling = OnlineFrameRate.deviceCeiling(maximumFramesPerSecond: 60, lowPowerMode: false)
        let rate = OnlineFrameRate.agreed(ceilings: [hostCeiling, guestCeiling])
        let sent = OnlineSeating.raceTuning(.defaults, pilots: 2, matchRate: rate)
        let envelope = WireEnvelope(sequence: 1, payload: .go(race: 1, tuning: sent, series: GrandPrix(rounds: 1, cars: 6)))
        let received = try WireCodec().decode(WireCodec().encode(envelope))
        guard case let .go(_, tuning, _, _) = received.payload else { Issue.record("not a go"); return }
        #expect(tuning.onlineFrameRate == 60)
        #expect(OnlineFrameRate.effective(chosen: tuning.onlineFrameRate, lowPowerMode: false) == 60)
    }

    @Test func theDisplayCeilingRidesTheWire() throws {
        let envelope = WireEnvelope(sequence: 3, payload: .display(maxFrameRate: 60))
        let received = try WireCodec().decode(WireCodec().encode(envelope))
        #expect(received.payload == .display(maxFrameRate: 60))
    }

    @Test func aHostsOwnFrameRatePickNeverReachesTheRace() {
        var host = TrackTuningSnapshot.defaults
        host.onlineFrameRate = 30
        #expect(OnlineSeating.raceTuning(host, pilots: 2).onlineFrameRate == 120)
        #expect(OnlineSeating.raceTuning(host, pilots: 2, matchRate: 60).onlineFrameRate == 60)
    }

    // MARK: One shared set of physics

    /// The host's tuning with every number moved off its default, found from
    /// the snapshot's own keys so a slider added later is covered.
    private static func fields(_ tuning: TrackTuningSnapshot) throws -> [String: JSONShape] {
        let data = try JSONEncoder().encode(tuning)
        guard case let .object(fields) = try JSONDecoder().decode(JSONShape.self, from: data) else {
            throw CocoaError(.coderInvalidValue)
        }
        return fields
    }

    /// The host's tuning with every number moved off its default, found from
    /// the snapshot's own keys so a slider added later is covered. Whole
    /// numbers (counts) move by one so they stay whole.
    private static func hostile() throws -> TrackTuningSnapshot {
        var fields = try fields(.defaults)
        for (key, value) in fields {
            switch value {
            case let .bool(flag): fields[key] = .bool(!flag)
            case let .number(number):
                fields[key] = .number(number == number.rounded() ? number + 1 : number * 0.5 + 0.01)
            default: break
            }
        }
        let data = try JSONEncoder().encode(JSONShape.object(fields))
        return try JSONDecoder().decode(TrackTuningSnapshot.self, from: data)
    }

    /// Fields a host's race may carry to every board. Anything else a host's
    /// sliders touch is the standard feel on every board, host included.
    static let sharedFromHost: Set<String> = [
        "trackID", "laps", "races", "shipScale", "terminalSpeed", "crashOutMode", "crashOutWallSpeed",
        "crashOutShipSpeed", "raceSpeed", "sprintStraights", "jumpGuidance", "jumpGuidanceReach",
        "bermBowlCurve", "bermBowlSpeed", "bermSquish", "bermBowlCarve", "bermBowlReturn", "bermPocketReturn",
        // Set by the match, never by the host's sliders.
        "rivalCount", "onlineFrameRate",
    ]

    @Test func everySliderOutsideTheSharedListIsTheStandardFeelOnline() throws {
        let host = try Self.hostile()
        let race = try Self.fields(OnlineSeating.raceTuning(host, pilots: 2))
        let standard = try Self.fields(.defaults)
        let moved = try Self.fields(host)
        #expect(!moved.isEmpty)
        var leaked: [String] = []
        for (key, value) in race where !Self.sharedFromHost.contains(key) {
            if value != standard[key] { leaked.append(key) }
        }
        #expect(leaked.isEmpty, "host-only settings reached the race: \(leaked.sorted())")
        // And the audit has teeth: the hostile host moved plenty of fields.
        let touched = moved.filter { $0.value != standard[$0.key] }.keys
        #expect(touched.count > 20)
    }

    @Test func theHostsSharedSettingsRideToEveryBoard() throws {
        var host = TrackTuningSnapshot.defaults
        host.jumpGuidance = 0.7
        host.jumpGuidanceReach = 0.6
        host.bermBowlCurve = 2
        host.bermBowlSpeed = 3
        host.bermSquish = 0.4
        host.bermBowlCarve = 9
        host.bermBowlReturn = 0.8
        host.bermPocketReturn = 0.6
        host.terminalSpeed = 0.8
        host.raceSpeed = 0.9
        let race = OnlineSeating.raceTuning(host, pilots: 2)
        #expect(race.jumpGuidance == 0.7)
        #expect(race.jumpGuidanceReach == 0.6)
        #expect(race.bermBowlCurve == 2)
        #expect(race.bermBowlSpeed == 3)
        #expect(race.bermSquish == 0.4)
        #expect(race.bermBowlCarve == 9)
        #expect(race.bermBowlReturn == 0.8)
        #expect(race.bermPocketReturn == 0.6)
        #expect(race.terminalSpeed == 0.8)
        #expect(race.raceSpeed == 0.9)
    }

    /// The guest predicts from the host's snapshot as it came off the wire,
    /// and gets the host's engine configuration from it, whatever its own
    /// sliders say.
    @Test func aGuestPredictsOnTheHostsConfigurationNotItsOwn() throws {
        var host = try Self.hostile()
        host.trackID = TrackCatalog.onlineTracks[0].id
        let race = OnlineSeating.raceTuning(host, pilots: 2, matchRate: 120)
        let envelope = WireEnvelope(sequence: 1, payload: .seating(plan: ["a": 0, "b": 1], tuning: race))
        let received = try WireCodec().decode(WireCodec().encode(envelope))
        guard case let .seating(_, tuning) = received.payload else { Issue.record("not seating"); return }
        #expect(tuning.configuration == race.configuration)
        var guest = try Self.hostile()
        guest.bermBowlCurve = 5
        guest.jumpGuidance = 0.1
        #expect(guest.configuration != race.configuration)
    }

    /// A player's own Race Tuning sliders (every one off the shared list) can
    /// be anywhere: the race that comes out is the same.
    @Test func localSlidersOutsideTheSharedListChangeNothingOnline() throws {
        let hostile = try Self.hostile()
        var fields = try Self.fields(hostile)
        let standard = try Self.fields(.defaults)
        for key in fields.keys where !Self.sharedFromHost.contains(key) { fields[key] = standard[key] }
        let tidy = try JSONDecoder().decode(TrackTuningSnapshot.self, from: JSONEncoder().encode(JSONShape.object(fields)))
        let fromHostile = OnlineSeating.raceTuning(hostile, pilots: 2, matchRate: 120)
        let fromTidy = OnlineSeating.raceTuning(tidy, pilots: 2, matchRate: 120)
        #expect(fromHostile == fromTidy)
        #expect(fromHostile.configuration == fromTidy.configuration)
        #expect(hostile.configuration != fromHostile.configuration)
    }

    /// The session builds the guest's predictor and scene from the host's
    /// snapshot (`online?.hostTuning ?? tuning`), never the local sliders.
    @Test func theSessionFliesTheHostsTuningOnline() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appending(path: "WARBLE/TrackSession.swift"), encoding: .utf8)
        #expect(source.contains("let tuning = online?.hostTuning ?? tuning"))
        #expect(source.contains("ShipPredictor(track: tuning.track, configuration: tuning.configuration"))
        #expect(!source.contains("TrackTuningStore"), "the session must not read local Race Tuning")
    }

    @Test func noRaceTuningPickerForTheFrameRateIsLeft() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        for file in ["WARBLE/LobbyView.swift", "WARBLE/RaceTuningView.swift"] {
            let source = try String(contentsOf: root.appending(path: file), encoding: .utf8)
            #expect(!source.contains("$tuning.onlineFrameRate"), "\(file) still lets a player pick the frame rate")
        }
    }
}
