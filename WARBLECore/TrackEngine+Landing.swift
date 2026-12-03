import Foundation
import simd

extension TrackEngine {
    static func rivalReaction(car: Int, hold: Double) -> Double {
        let seed = sin(Double(car) * 12.9898 + hold * 78.233) * 43758.5453
        return 0.18 + 0.32 * (seed - seed.rounded(.down))
    }
    /// The lights go green: anyone already on the gas jumped it, everyone
    /// else is timed to their first press, and weapons stay cold a while.
    mutating func goGreen(inputs: [Int: PlayerInput], events: inout [TrackEvent]) {
        let dt = configuration.stepDuration
        weaponsColdTicks = Int((configuration.weaponsColdSeconds / dt).rounded())
        firstLapLock = true
        launches = state.cars.indices.map { index in
            var launch = Launch()
            if let input = inputs[index] {
                if input.thrust {
                    launch.flooded = true
                    events.append(.launch(car: index, grade: .jumped, reaction: 0))
                } else {
                    launch.watching = true
                }
            } else {
                launch.holdUntil = Self.rivalReaction(car: index, hold: startHold)
            }
            return launch
        }
    }

    /// The first seconds of a race: a flooded jump start burns nothing
    /// until it is pumped back to life, rivals wait out their reaction, and
    /// every ship's first press is timed and paid out along the nose.
    mutating func launch(inputs: [Int: PlayerInput], controls: inout [PlayerInput], events: inout [TrackEvent]) {
        guard !launches.isEmpty else { return }
        for index in controls.indices where index < launches.count {
            if launches[index].flooded {
                // Pumps are read off the raw pad: the burn below is cut.
                let gas = inputs[index]?.thrust ?? false
                if gas, !launches[index].gasWasOn { launches[index].pumps += 1 }
                launches[index].gasWasOn = gas
                let pumped = launches[index].pumps >= configuration.relightPumps
                    && state.elapsed >= configuration.jumpStartStallSeconds
                if pumped || state.elapsed >= configuration.relightAutoSeconds {
                    launches[index].flooded = false
                    events.append(.relit(car: index))
                } else {
                    controls[index].thrust = false
                }
                continue
            }
            if inputs[index] == nil, launches[index].holdUntil > 0 {
                // A rival goes on its reaction, and is paid for it like
                // anyone: the field strings out off the line.
                if state.elapsed < launches[index].holdUntil {
                    controls[index].thrust = false
                    continue
                }
                let reaction = launches[index].holdUntil
                launches[index].holdUntil = 0
                pay(launch: index, reaction: reaction, events: &events)
                continue
            }
            // A seat with no pads at the green that has them now (a late
            // guest) launches as a pilot would have: unpaid, and never later.
            launches[index].holdUntil = 0
            guard launches[index].watching, inputs[index] != nil else { continue }
            if controls[index].thrust {
                launches[index].watching = false
                pay(launch: index, reaction: Self.launchReaction(heard: state.elapsed, reported: inputs[index]?.launchReaction), events: &events)
            } else if state.elapsed > configuration.launchWindowSeconds {
                launches[index].watching = false
            }
        }
        if launches.allSatisfy({ !$0.flooded && !$0.watching && $0.holdUntil == 0 }) {
            launches = []
        }
    }

    /// A zapped holder's engine floods, timed from the zap.
    mutating func flood(_ car: Int) {
        zapFloods[car] = ZapFlood(since: state.elapsed)
        // Fried: no steering either until the engine is back.
        state.cars[car].stunSeconds = configuration.zapRelightSeconds
    }

    /// A zapped engine burns nothing until it is pumped back to life past
    /// `zapStallSeconds`, or catches on its own at `zapRelightSeconds` (a
    /// bot never pumps).
    mutating func relight(inputs: [Int: PlayerInput], controls: inout [PlayerInput], events: inout [TrackEvent]) {
        for (index, var flood) in zapFloods where controls.indices.contains(index) {
            let gas = inputs[index]?.thrust ?? false
            if gas, !flood.gasWasOn { flood.pumps += 1 }
            flood.gasWasOn = gas
            let out = state.elapsed - flood.since
            let pumped = flood.pumps >= configuration.relightPumps && out >= configuration.zapStallSeconds
            if pumped || out >= configuration.zapRelightSeconds {
                zapFloods[index] = nil
                state.cars[index].stunSeconds = 0
                events.append(.relit(car: index))
            } else {
                zapFloods[index] = flood
                controls[index].thrust = false
            }
        }
    }

    /// Most of a round trip a guest's own timing may take off the host's.
    public static let launchLatencyCredit = 0.3

    /// A launch timed as the pilot saw it: the guest's own reaction, taken
    /// off when its press reached the host by no more than
    /// `launchLatencyCredit`, so a claimed reaction never beats a round
    /// trip it did not have. No report (the host, solo) is the host's clock.
    public static func launchReaction(heard: Double, reported: Double?) -> Double {
        guard let reported, reported.isFinite else { return heard }
        return min(heard, max(reported, heard - launchLatencyCredit, 0))
    }

    mutating func pay(launch index: Int, reaction: Double, events: inout [TrackEvent]) {
        let boost = configuration.launchBoost(reaction: reaction)
        guard boost > 0 else { return }
        let car = state.cars[index]
        state.cars[index].velocity += SIMD2(cos(car.heading), sin(car.heading)) * boost
        let grade: LaunchGrade = reaction <= configuration.launchPerfectSeconds ? .perfect
            : reaction <= configuration.launchGoodSeconds ? .good : .late
        events.append(.launch(car: index, grade: grade, reaction: reaction))
    }
}
