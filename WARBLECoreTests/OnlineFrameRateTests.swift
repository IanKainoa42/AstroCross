import Foundation
import Testing
@testable import WARBLECore

@Suite("Online frame rate")
struct OnlineFrameRateTests {
    @Test func ratesClampToThirtySixtyOrOneTwenty() {
        #expect(OnlineFrameRate.choices == [30, 60, 120])
        #expect(OnlineFrameRate.defaultValue == 60)
        #expect(OnlineFrameRate.clamped(30) == 30)
        #expect(OnlineFrameRate.clamped(60) == 60)
        #expect(OnlineFrameRate.clamped(120) == 120)
        #expect(OnlineFrameRate.clamped(24) == 30)
        #expect(OnlineFrameRate.clamped(50) == 60)
        #expect(OnlineFrameRate.clamped(100) == 120)
        #expect(OnlineFrameRate.clamped(240) == 120)
        #expect(OnlineFrameRate.clamped(0) == 60)
        #expect(OnlineFrameRate.clamped(-5) == 60)
        #expect(TrackTuningSnapshot(onlineFrameRate: 7).onlineFrameRate == 30)
        #expect(OnlineFrameRate.defaultPick == 120)
        #expect(TrackTuningSnapshot.defaults.onlineFrameRate == 120)
    }

    @Test func lowPowerOnlyLowersAOneTwentyPick() {
        #expect(OnlineFrameRate.effective(chosen: 120, lowPowerMode: true) == 60)
        #expect(OnlineFrameRate.effective(chosen: 120, lowPowerMode: false) == 120)
        #expect(OnlineFrameRate.effective(chosen: 60, lowPowerMode: true) == 60)
        #expect(OnlineFrameRate.effective(chosen: 30, lowPowerMode: true) == 30)
        #expect(OnlineFrameRate.effective(chosen: 30, lowPowerMode: false) == 30)
    }

    /// Nobody picks the rate any more (wire 83): the race flies the agreed
    /// match rate, 120 unless told otherwise, whatever the host's saved
    /// `onlineFrameRate` says.
    @Test func theAgreedMatchRateIsTheRaceTuning() {
        for pick in [30, 60, 120] {
            var host = TrackTuningSnapshot.defaults
            host.onlineFrameRate = pick
            #expect(OnlineSeating.raceTuning(host, pilots: 2).onlineFrameRate == 120)
            for agreed in [30, 60, 120] {
                #expect(OnlineSeating.raceTuning(host, pilots: 2, matchRate: agreed).onlineFrameRate == agreed)
            }
        }
        var odd = TrackTuningSnapshot.defaults
        odd.onlineFrameRate = 100
        #expect(OnlineSeating.raceTuning(odd, pilots: 3).onlineFrameRate == 120)
        #expect(OnlineSeating.raceTuning(odd, pilots: 3, matchRate: 100).onlineFrameRate == 120)
    }

    /// Host to guest: the agreed rate rides GO and seating, so the guest's
    /// board draws at the match rate, not its own and not the host's old pick.
    @Test func goAndSeatingCarryTheAgreedRateToTheGuest() throws {
        let codec = WireCodec()
        var host = TrackTuningSnapshot.defaults
        host.onlineFrameRate = 120
        let race = OnlineSeating.raceTuning(host, pilots: 2, matchRate: 60)
        let series = GrandPrix(rounds: 1, cars: 8)
        let go = try codec.decode(codec.encode(WireEnvelope(sequence: 9, payload: .go(race: 2, tuning: race, series: series, inputDelayTicks: 0))))
        guard case let .go(_, tuning, _, delay) = go.payload else {
            Issue.record("go did not decode")
            return
        }
        #expect(tuning.onlineFrameRate == 60)
        #expect(delay == 0)
        let seating = try codec.decode(codec.encode(WireEnvelope(sequence: 10, payload: .seating(plan: ["a": 0, "b": 1], tuning: race))))
        guard case let .seating(_, seated) = seating.payload else {
            Issue.record("seating did not decode")
            return
        }
        #expect(seated.onlineFrameRate == 60)
    }

    @Test func thirtyHertzLeavesTheGuestRoomToStepAndReplay() {
        #expect(OnlineFrameRate.stepsPerFrame(at: 30) == 4)
        #expect(OnlineFrameRate.stepsPerFrame(at: 60) == 2)
        #expect(OnlineFrameRate.stepsPerFrame(at: 120) == 1)
        // A frame's worth twice over: a late 30 Hz frame (8 ticks) catches up.
        #expect(OnlineFrameRate.maximumGuestSteps(at: 30) == 8)
        #expect(OnlineFrameRate.maximumGuestSteps(at: 60) == 6)
        #expect(OnlineFrameRate.maximumGuestSteps(at: 120) == 6)
        let base = ShipPredictor.maximumReplayStepsPerFrame
        #expect(OnlineFrameRate.replayBudget(at: 30, base: base) == base * 2)
        #expect(OnlineFrameRate.replayBudget(at: 60, base: base) == base)
        #expect(OnlineFrameRate.replayBudget(at: 120, base: base) == base)
        // Replay per second never drops below the 60 Hz path's.
        for rate in OnlineFrameRate.choices {
            #expect(OnlineFrameRate.replayBudget(at: rate, base: base) * rate >= base * 60)
        }
    }

    /// Steps a 30 Hz guest runs over a second of 33 ms frames with one
    /// 66 ms hitch: the cap lets it reach the same tick as the host.
    @Test func aThirtyHertzGuestKeepsUpThroughAHitch() {
        let step = 1.0 / 120
        let cap = OnlineFrameRate.maximumGuestSteps(at: 30)
        var accumulator = 0.0
        var ticks = 0
        var frames = Array(repeating: 1.0 / 30, count: 30)
        frames[10] = 2.0 / 30
        for elapsed in frames {
            accumulator += elapsed
            var steps = 0
            while accumulator >= step - 1e-9, steps < cap {
                accumulator -= step
                ticks += 1
                steps += 1
            }
        }
        #expect(ticks >= 123, "guest flew \(ticks) ticks over 31 frame-times")
        #expect(accumulator < step)
    }

    /// The 30 Hz heartbeat holds at every display rate, 30 Hz included,
    /// even when a frame timestamp lands a hair early.
    @Test func theInputHeartbeatStaysThirtyHertzAtEveryRate() {
        for rate in OnlineFrameRate.choices {
            var sent = 0
            var last = 0.0
            for frame in 1 ... rate {
                let jitter = frame % 3 == 0 ? -0.0004 : 0.0002
                let now = 100 + Double(frame) / Double(rate) + jitter
                if GuestInputWindow.shouldSend(now: now, lastSentAt: last, edge: false, flush: false) {
                    sent += 1
                    last = now
                }
            }
            #expect(sent >= 29 && sent <= 31, "\(rate) FPS sent \(sent) heartbeats a second")
        }
    }

    @Test func sharedInputDelayDefaultsOff() throws {
        let suite = "OnlineFrameRateTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(SharedInputDelay.Policy.load(from: defaults) == .off)
        #expect(SharedInputDelay.resolvedTicks(policy: .load(from: defaults), rttMilliseconds: 90) == 0)
        // Build 127's saved auto does not carry over under the new key.
        defaults.set("auto", forKey: "sharedInputDelay")
        #expect(SharedInputDelay.Policy.load(from: defaults) == .off)
        defaults.set("auto", forKey: SharedInputDelay.policyDefaultsKey)
        #expect(SharedInputDelay.Policy.load(from: defaults) == .auto)
    }
}
