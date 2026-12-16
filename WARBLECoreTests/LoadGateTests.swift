import Foundation
import Testing
@testable import WARBLECore

/// The online start waits for the whole track on every board (Ian,
/// 2026-12-16): the host gate, its timeout, the guest's reports, and the
/// cover rule for a scene built after the green.
@Suite("Load gate") struct LoadGateTests {
    @Test func longTracksQueueBeforeTimeoutEvenAtThirtyFPS() {
        // Itzakadoozie has 12,672 samples, 24 per chunk, three layers each.
        let layers = 528 * 3
        let budget = TrackReveal.paintBudget(initialLayers: layers, coverUp: true)
        let frames = (layers + budget - 1) / budget
        #expect(frames <= 120)
        #expect(Double(frames) / 30 < LoadGate.timeoutSeconds)
        #expect(TrackReveal.paintBudget(initialLayers: layers, coverUp: false) == 3)
        #expect(TrackReveal.paintBudget(initialLayers: 96, coverUp: true) == 3)
        #expect(TrackReveal.paintBudget(initialLayers: 10000, coverUp: true) == 18)
    }

    @Test func theHostHoldsUntilItHasPaintedAndEveryPilotHasLoaded() {
        var gate = LoadGate(startedAt: 100)
        let pilots: Set<String> = ["G:a", "G:b"]
        let r0 = gate.check(now: 101, hostPainted: false, waitingOn: pilots, loaded: [])
        #expect(r0 == nil)
        let r1 = gate.check(now: 102, hostPainted: true, waitingOn: pilots, loaded: ["G:a"])
        #expect(r1 == nil)
        let r2 = gate.check(now: 103, hostPainted: false, waitingOn: pilots, loaded: pilots)
        #expect(r2 == nil, "the host's own track counts too")
        #expect(!gate.isOpen)
        let r3 = gate.check(now: 104.5, hostPainted: true, waitingOn: pilots, loaded: pilots)
        #expect(r3 == .allLoaded(seconds: 4.5))
        #expect(gate.isOpen)
        let r4 = gate.check(now: 105, hostPainted: true, waitingOn: pilots, loaded: pilots)
        #expect(r4 == nil, "it opens once")
    }

    @Test func aPilotWhoNeverLoadsIsNamedAndTheRaceStartsAtTheTimeout() {
        var gate = LoadGate(startedAt: 0)
        let pilots: Set<String> = ["G:a", "G:b"]
        let r5 = gate.check(now: LoadGate.timeoutSeconds - 0.01, hostPainted: true, waitingOn: pilots, loaded: ["G:a"])
        #expect(r5 == nil)
        let r6 = gate.check(now: LoadGate.timeoutSeconds, hostPainted: true, waitingOn: pilots, loaded: ["G:a"])
        #expect(r6
            == .timedOut(missing: ["G:b"], hostPainted: true, seconds: LoadGate.timeoutSeconds))
        #expect(gate.isOpen)
        #expect((8 ... 10).contains(LoadGate.timeoutSeconds))
    }

    @Test func aPilotWhoDropsIsNotWaitedOn() {
        var gate = LoadGate(startedAt: 0)
        let r7 = gate.check(now: 1, hostPainted: true, waitingOn: ["G:a", "G:b"], loaded: ["G:a"])
        #expect(r7 == nil)
        let r8 = gate.check(now: 2, hostPainted: true, waitingOn: ["G:a"], loaded: ["G:a"])
        #expect(r8 == .allLoaded(seconds: 2))
    }

    @Test func aHostAloneWithBotsStartsOnceItHasPainted() {
        var gate = LoadGate(startedAt: 0)
        let r9 = gate.check(now: 0.5, hostPainted: false, waitingOn: [], loaded: [])
        #expect(r9 == nil)
        let r10 = gate.check(now: 0.8, hostPainted: true, waitingOn: [], loaded: [])
        #expect(r10 == .allLoaded(seconds: 0.8))
    }

    @Test func aGuestSaysLoadedAFrameAfterPaintingThenEverySecondUntilTheLights() {
        var report = LoadedReport()
        let r11 = report.due(now: 0, painted: false, lightsStarted: false)
        #expect(!r11)
        let r12 = report.due(now: 1, painted: true, lightsStarted: false)
        #expect(!r12, "the painted track is drawn first")
        let r13 = report.due(now: 1.016, painted: true, lightsStarted: false)
        #expect(r13)
        let r14 = report.due(now: 1.5, painted: true, lightsStarted: false)
        #expect(!r14)
        let r15 = report.due(now: 2.02, painted: true, lightsStarted: false)
        #expect(r15)
        let r16 = report.due(now: 3.5, painted: true, lightsStarted: true)
        #expect(!r16, "quiet once the lights run")
        #expect(report.sent == 2)
    }

    @Test func aSceneBuiltAfterTheGreenStaysHiddenUntilItHasPainted() {
        // A race's first build hides, racing or not.
        #expect(TrackReveal.hidesOnBuild(firstBuildOfRace: true, countdown: false))
        #expect(TrackReveal.hidesOnBuild(firstBuildOfRace: true, countdown: true))
        #expect(TrackReveal.hidesOnBuild(firstBuildOfRace: false, countdown: true))
        #expect(!TrackReveal.hidesOnBuild(firstBuildOfRace: false, countdown: false))
        // And shows only once painted, never under the cover.
        #expect(!TrackReveal.reveals(hidden: true, paintReady: false, coverUp: false))
        #expect(!TrackReveal.reveals(hidden: true, paintReady: true, coverUp: true))
        #expect(TrackReveal.reveals(hidden: true, paintReady: true, coverUp: false))
    }

    @Test func theCoverIsOnlineOnlyAndLiftsAtTheStartOncePainted() {
        #expect(!TrackReveal.coverUp(online: false, started: false, paintReady: false), "solo never covers")
        #expect(TrackReveal.coverUp(online: true, started: false, paintReady: true))
        #expect(TrackReveal.coverUp(online: true, started: true, paintReady: false))
        #expect(!TrackReveal.coverUp(online: true, started: true, paintReady: true))
    }

    @Test func theLoadedReportRidesTheWire() throws {
        let envelope = WireEnvelope(sequence: 7, payload: .loaded(race: 4))
        let received = try WireCodec().decode(WireCodec().encode(envelope))
        #expect(received.payload == .loaded(race: 4))
        #expect(OnlineVersions.formatVersion >= 89, "a new payload case is a format bump")
    }
}
