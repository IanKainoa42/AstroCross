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

    /// Fields a race takes from the match: the voted track, the host's lap
    /// and series count, the field and the frame rate. Every other field is
    /// the locked online ruleset (the stock tuning) on every board, host
    /// included (Ian, 2026-12-15: "one online settings").
    static let sharedFromHost: Set<String> = [
        "trackID", "laps", "races", "sharedCourse", "glideMode", "glideStart", "glideBuildup",
        "openEdges", "edgeRim", "trailSpeed", "trailBoost", "raceSpeed",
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

    @Test func onlineStockRaceSpeedIsFullClock() {
        var host = TrackTuningSnapshot.defaults
        host.raceSpeed = TrackTuningSnapshot.defaultOnlineRaceSpeed
        let race = OnlineSeating.raceTuning(host, pilots: 2)
        #expect(race.raceSpeed == 1)
        #expect(race.configuration.baseSpeed == 1)
    }

    @Test func theHostsRaceTuningNeverReachesOnline() throws {
        var host = TrackTuningSnapshot.defaults
        host.jumpGuidance = 0.7
        host.jumpGuidanceReach = 0.6
        host.bermBowlCurve = 2
        host.bermBowlSpeed = 3
        host.bermSquish = 0.4
        host.bermBowlCarve = 9
        host.bermBowlReturn = 0.8
        host.bermPocketReturn = 0.6
        host.bermPump = 0.5
        host.bermBowlWidth = 1.8
        host.terminalSpeed = 0.8
        host.raceSpeed = 0.9
        host.shipScale = 1.4
        host.crashOutMode = !TrackTuningSnapshot.defaults.crashOutMode
        let race = OnlineSeating.raceTuning(host, pilots: 2)
        var stock = TrackTuningSnapshot.defaults
        stock.trackID = race.trackID
        stock.laps = race.laps
        stock.races = race.races
        stock.rivalCount = race.rivalCount
        stock.onlineFrameRate = race.onlineFrameRate
        stock.raceSpeed = race.raceSpeed
        #expect(race == stock)
        #expect(race.configuration == stock.configuration)
    }

    /// A guest locks whatever came off the wire: a host build that still
    /// sends its own sliders can't move the guest's race.
    @Test func aGuestLocksTheSetupItReceives() throws {
        var host = try Self.hostile()
        host.trackID = TrackCatalog.onlineTracks[0].id
        host.onlineFrameRate = 60
        let locked = OnlineSeating.locked(host)
        #expect(locked.trackID == host.trackID)
        #expect(locked.onlineFrameRate == OnlineFrameRate.clamped(60))
        #expect(locked.laps == host.laps)
        #expect(locked.rivalCount == host.rivalCount)
        var stock = TrackTuningSnapshot.defaults
        stock.trackID = locked.trackID
        stock.laps = locked.laps
        stock.races = locked.races
        stock.rivalCount = locked.rivalCount
        stock.onlineFrameRate = locked.onlineFrameRate
        stock.raceSpeed = locked.raceSpeed
        stock.openEdges = locked.openEdges
        stock.edgeRim = locked.edgeRim
        stock.trailSpeed = locked.trailSpeed
        stock.trailBoost = locked.trailBoost
        #expect(locked == stock)
        // And locking twice is the same race.
        #expect(OnlineSeating.locked(locked) == locked)
    }

    /// Invert steering, steering strength and auto-thrust are fixed online
    /// and the pilot's own in solo.
    @Test func inputPreferencesAreFixedOnline() throws {
        let online = OnlineInputRules.preferences(invertSteering: true, steeringStrength: 0.4, autoThrust: true, online: true)
        #expect(online.invertSteering == false)
        #expect(online.steeringStrength == 1)
        #expect(online.autoThrust == false)
        let solo = OnlineInputRules.preferences(invertSteering: true, steeringStrength: 0.4, autoThrust: true, online: false)
        #expect(solo.invertSteering == true)
        #expect(solo.steeringStrength == 0.4)
        #expect(solo.autoThrust == true)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let session = try String(contentsOf: root.appending(path: "WARBLE/TrackSession.swift"), encoding: .utf8)
        #expect(session.contains("OnlineInputRules.preferences("))
        #expect(session.contains("online: isOnline"))
        let table = try String(contentsOf: root.appending(path: "WARBLE/OnlineMatchTable.swift"), encoding: .utf8)
        #expect(!table.contains("hostTuning = tuning\n"), "a guest must lock the setup it receives")
        #expect(table.contains("hostTuning = OnlineSeating.locked(tuning)"))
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

@Suite("Shared online flight and custom tracks")
struct OnlineCourseTests {
    @Test(arguments: GlideMode.allCases)
    func guestFliesTheHostCourse(_ mode: GlideMode) throws {
        var bp = try #require(TrackCatalog.blueprint(id: "ladylamp")).migratingPieceBerms()
        #expect(!bp.berms.isEmpty, "Lady Lamp carries berm pieces the shared-course test can reshape")
        bp.id = "custom_berm_circuit"
        bp.name = "Shared circuit"
        bp.berms[0].slope = 2.25
        bp.berms[0].bowl = 0.6
        let local = TrackCatalog.blueprint(id: bp.id)
        var setup = TrackTuningSnapshot.defaults
        setup.trackID = bp.id
        setup.sharedCourse = try #require(OnlineCourse(bp))
        setup.glideMode = mode
        setup.glideStart = 0.45
        setup.glideBuildup = 1.8
        setup.friction = 2
        let host = OnlineSeating.raceTuning(setup, pilots: 2)
        var lobby = OnlineLobby(race: 1)
        lobby.preview(host, course: host.sharedCourse)
        #expect(lobby.courseName == bp.name)
        #expect(lobby.glideMode == mode)
        let packet = WireEnvelope(sequence: 3, payload: .go(race: 1, tuning: host,
            series: GrandPrix(rounds: 1, cars: 8), inputDelayTicks: 4))
        let data = try WireCodec().encode(packet)
        #expect(data.count < 87_000)
        guard case let .go(_, received, _, _) = try WireCodec().decode(data).payload else {
            Issue.record("Missing race setup")
            return
        }
        #expect(OnlineSeating.refusal(of: received, hostName: "Host") == nil)
        let guest = OnlineSeating.locked(received)
        #expect(guest == host)
        #expect(guest.glideStart == 0.45 && guest.glideBuildup == 1.8)
        #expect(guest.friction == TrackTuningSnapshot.defaults.friction)
        #expect(guest.configuration == host.configuration)
        #expect(guest.track == TrackGeometry(blueprint: bp))
        #expect(guest.racedLaps == host.racedLaps)
        var prediction = guest
        prediction.rivalCount = 0
        prediction.laps = 99
        _ = GuestParityTests.flyAlongside(prediction, trackID: bp.id)
        #expect(TrackCatalog.blueprint(id: bp.id) == local)
        var next = received
        next.trackID = "oval"
        #expect(OnlineSeating.refusal(of: next, hostName: "Host") != nil)
        next.sharedCourse = nil
        #expect(OnlineSeating.locked(next).track.id == "oval")
    }

    @Test func validatesAndRefreshesEditedTracks() throws {
        var bp = try #require(TrackCatalog.blueprint(id: "ladylamp")).migratingPieceBerms()
        #expect(OnlineCourse(bp) == nil)
        bp.id = "custom_revision"
        let first = try #require(OnlineCourse(bp))
        let original = TrackCatalog.matchTrack(first)
        #expect(!bp.berms.isEmpty)
        bp.berms[0].slope = 0
        let second = try #require(OnlineCourse(bp))
        #expect(TrackCatalog.matchTrack(second) != original)
        bp.blurb = String(repeating: "x", count: OnlineCourse.byteLimit)
        #expect(OnlineCourse(bp) == nil)
        bp.blurb = ""
        bp.pieces = [.flex(1), .flex(1), .straight(1, 1)]
        #expect(OnlineCourse(bp) == nil)
    }

    @Test func savedForksFitTheReliableSetup() throws {
        for var bp in TrackCatalog.builtInBlueprints {
            bp.id = "custom_" + bp.id
            let course = try #require(OnlineCourse(bp), "Cannot share \(bp.id)")
            var setup = TrackTuningSnapshot.defaults
            setup.trackID = bp.id
            setup.sharedCourse = course
            let plan = WireEnvelope(sequence: 2, payload: .seating(plan: ["host": 0, "guest": 1], tuning: setup))
            let bytes = try WireCodec().encode(plan)
            #expect(bytes.count < 87_000)
            #expect(try WireCodec().decode(bytes) == plan)
        }
    }

    @Test func sharedThrustLimits() {
        var setup = TrackTuningSnapshot.defaults
        setup.glideStart = -1
        setup.glideBuildup = 80
        #expect(OnlineSeating.locked(setup).glideStart == nil)
        setup.glideMode = .surge
        let race = OnlineSeating.locked(setup)
        #expect(race.glideStart == GlideMode.startRange.lowerBound)
        #expect(race.glideBuildup == GlideMode.buildupRange.upperBound)
    }
}
