import Foundation
import simd

public struct TrackEngine: Sendable {
    public let track: TrackGeometry
    public internal(set) var configuration: TrackConfiguration
    public internal(set) var state: TrackState
    // Output of the most recent player tick, never an input to prediction.
    var lastTakeoff: RailSide?
    public private(set) var lastEvents: [TrackEvent] = []
    private var countdownRemaining: Double
    var triggers: [Trigger] = []
    private var botDrivers: [BotDriver] = []
    var humanSeats = 1
    /// Host only: ships each car has put out this race (`credit`), and who
    /// last bumped, shot or slung each car, at which tick. A point each in
    /// the series (`GrandPrix.record(_:cars:kills:)`). Never on the wire.
    public internal(set) var kills: [Int] = []
    var lastTouch: [Int: (by: Int, tick: Int)] = [:]
    /// How long after a touch a wreck is still that ship's doing.
    static let killSeconds = 3.0

    mutating func touch(_ victim: Int, by car: Int) {
        guard victim != car else { return }
        lastTouch[victim] = (car, Int(state.tick))
    }
    /// Host only: real seconds of network lag per human seat, so the shared
    /// clock reads each guest's road where the guest's screen has them
    /// (`timeScaleTarget`). Empty is no lag; never part of the snapshot.
    public var pilotLeads: [Double] = []
    /// Host only: per car, ticks of the field its shooter was looking at
    /// behind the host's present -- a guest sees rivals one way's lag and a
    /// playout delay late -- so its bolts are judged against the cars where
    /// they were then (`flyBolts`). Zero is the host's own present.
    public var pilotRewind: [Int] = []
    /// Positions of every car at the end of each recent tick, newest last,
    /// kept only while some seat has a rewind.
    var carTrail: [[SIMD2<Double>]] = []
    public static let maximumRewindTicks = 30
    /// Seconds the lights stay on red after the third one, rolled by whoever
    /// builds the host's engine. A guest never steps an engine, so it only
    /// ever sees the green arrive in a snapshot.
    public let startHold: Double
    /// Racing ticks left before weapons are live; set at the green.
    var weaponsColdTicks = 0
    /// Armed by the green: weapons also stay cold until the leader starts
    /// lap two (`firstLapCold`).
    var firstLapLock = false
    /// Whether this tick's field still flies with weapons cold.
    var weaponsCold: Bool { weaponsColdTicks > 0 || firstLapLock && Self.firstLapCold(state) }
    struct Launch: Sendable {
        /// A jump start: the engine is flooded until it relights.
        var flooded = false
        /// Pumps of the gas since the jump; the gas as it stood last tick.
        var pumps = 0
        var gasWasOn = true
        /// A pilot who was off the gas at the green and has not pressed yet.
        var watching = false
        /// A rival's reaction: no burn before this many seconds of racing.
        var holdUntil = 0.0
    }
    /// One per car from the green on; empty on the grid, and in a race a
    /// test dropped straight into `.racing`.
    var launches: [Launch] = []
    /// Engines a beam's target zapped, by car: when, and pumps since, as a
    /// jump start counts them.
    struct ZapFlood: Sendable {
        var since: Double
        var pumps = 0
        var gasWasOn = true
    }
    var zapFloods: [Int: ZapFlood] = [:]

    public static let maximumRivals = 10
    static let damageThreshold = 0.35
    /// Harder hits cost more than their speed alone: 1 at a unit closing
    /// speed, three quarters at half of it, capped at double.
    static func impactWeight(_ closing: Double) -> Double { min(2, 0.5 + 0.5 * closing) }
    static let headOnDamageLow = 0.75
    static let headOnDamageHigh = 0.95
    static let strikeThreshold = 0.12
    static let contactDamageThreshold = 0.45

    /// How far out along the wing a side mount sits, in hull radii.
    public static let mountReach = 0.7

    /// Where a weapon on `side` leaves this hull.
    public static func mount(_ car: CarState, side: Double, configuration: TrackConfiguration) -> SIMD2<Double> {
        car.position + SIMD2(-sin(car.heading), cos(car.heading)) * (side * mountReach * configuration.shipRadius)
    }

    /// Bolts a pilot's weapon mounts on (solo; see `CarState.gunSide`).
    public mutating func fit(_ car: Int, gun: Double, lasso: Double) {
        guard state.cars.indices.contains(car) else { return }
        state.cars[car].gunSide = max(-1, min(1, gun))
        state.cars[car].lassoSide = max(-1, min(1, lasso))
    }

    /// - grid: car indices pole first (`StartingGrid.order`). Nil, or one
    ///   that does not seat this field, is the default grid.
    /// - startHold: seconds the red lights hold before the green.
    public init(
        track: TrackGeometry,
        configuration: TrackConfiguration = TrackConfiguration(),
        laps: Int = 3,
        pilots: Int = 1,
        grid: [Int]? = nil,
        startHold: Double = 0,
        damage: [Double]? = nil
    ) {
        self.track = track
        self.configuration = configuration
        self.startHold = max(0, startHold)
        countdownRemaining = configuration.stagingSeconds + configuration.countdownSeconds + max(0, startHold)
        let field = Self.field(for: configuration)
        let people = max(1, min(field, pilots))
        // `pilots: 0` is a field of bots alone (the Style Sampler's loop).
        humanSeats = max(0, min(field, pilots))
        botDrivers = (0..<field).map { BotDriver(seed: $0) }
        let order = grid.flatMap { StartingGrid.seats($0, field: field) ? $0 : nil }
            ?? StartingGrid.order(field: field, pilots: people)
        var cars: [CarState] = []
        for index in 0 ..< field {
            let slot = order.firstIndex(of: index) ?? index
            let grid = track.gridSlot(slot, shipRadius: configuration.shipRadius)
            let placement = track.placement(of: grid.position, near: grid.sampleIndex)
            let progress = placement.progress
            cars.append(CarState(
                position: grid.position,
                heading: grid.heading,
                sampleIndex: placement.sampleIndex,
                lapProgress: progress > 0.5 ? progress - 1 : progress,
                lastProgress: progress
            ))
        }
        // A Grand Prix hands each hull's wear on to the next round, less the
        // pit stop: every ship (pilots, rivals, a guest's copy) goes through
        // the same repair, so no one starts a race a touch from a wreck.
        if let damage {
            for index in cars.indices where index < damage.count {
                cars[index].damage = configuration.repairedForRace(damage: damage[index])
                cars[index].damageSeen = cars[index].damage
            }
        }
        state = TrackState(
            cars: cars,
            lapsToWin: max(1, laps),
            deformation: RailDeformation(sampleCount: track.samples.count),
            rutMap: TrackRutMap(sampleCount: track.samples.count)
        )
        // The lights run at full speed: the grid starts on the countdown
        // clock (1), never the slow-motion `baseSpeed`. The clock eases down
        // to the race's clock only after the green (`timeScaleTarget`).
        state.timeScale = Self.countdownClock
    }
    /// Ships on a grid built from `configuration`: the pilot and the rivals.
    public static func field(for configuration: TrackConfiguration) -> Int {
        1 + max(0, min(maximumRivals, configuration.rivalCount))
    }

    public mutating func updateConfiguration(_ newConfig: TrackConfiguration) {
        self.configuration = newConfig
    }

    public var countdownSecondsRemaining: Double { max(0, countdownRemaining) }

    public static func countdownSecondsRemaining(tick: UInt64, configuration: TrackConfiguration) -> Double {
        max(0, configuration.stagingSeconds + configuration.countdownSeconds - Double(tick) * configuration.stepDuration)
    }

    /// Red lights lit on the grid at `tick`: none while staging, then one
    /// to three. All three stay
    /// lit through the random hold, until the race goes green. Worked out
    /// from the tick alone, so a guest's lights match the host's.
    public static func redLights(tick: UInt64, configuration: TrackConfiguration) -> Int {
        let interval = max(configuration.stepDuration, configuration.countdownSeconds / 3)
        let seconds = Double(tick) * configuration.stepDuration - configuration.stagingSeconds
        guard seconds >= 0 else { return 0 }
        return max(1, min(3, Int(seconds / interval) + 1))
    }

    /// A fresh hold for the lights: long enough that nobody can count it.
    public static func randomStartHold() -> Double {
        Double.random(in: 0.25 ... 1.75)
    }

    /// Seconds until bolts and ropes are live, from what any board can see.
    public static func weaponsColdSecondsRemaining(state: TrackState, configuration: TrackConfiguration) -> Double {
        state.phase == .countdown
            ? configuration.weaponsColdSeconds
            : max(0, configuration.weaponsColdSeconds - state.elapsed)
    }

    /// No bolt or beam on the opening lap (Ian, 2026-10-28): the field gets
    /// a clean lap to sort itself out, and weapons arm for everyone the
    /// moment the leader starts lap two. A one-lap race keeps only the
    /// short `weaponsColdSeconds` lock. Read from laps alone, so a guest
    /// sees the same lock from any snapshot.
    public static func firstLapCold(_ state: TrackState) -> Bool {
        state.lapsToWin > 1 && state.phase != .finished && !state.cars.contains { $0.lapsCompleted >= 1 }
    }

    /// How long a rival takes to see the green: a fixed scatter per car and
    /// start, so a sharp pilot can beat most of the grid off the line.
    public mutating func step(input: PlayerInput) {
        step(inputs: [0: input])
    }

    mutating func step(input: PlayerInput, rivalInputs: [PlayerInput]?) {
        var inputs = [0: input]
        for (offset, rival) in (rivalInputs ?? []).enumerated() { inputs[offset + 1] = rival }
        step(inputs: inputs)
    }

    public mutating func step(inputs: [Int: PlayerInput]) {
        lastTakeoff = nil
        let dt = configuration.stepDuration
        if state.phase == .countdown {
            var events: [TrackEvent] = []
            countdownRemaining -= dt
            if countdownRemaining <= 0 {
                countdownRemaining = 0
                state.phase = .racing
                goGreen(inputs: inputs, events: &events)
            }
            advanceClock()
            state.tick &+= 1
            lastEvents = events
            return
        }

        var events: [TrackEvent] = []
        state.elapsed += dt
        if weaponsColdTicks > 0 { weaponsColdTicks -= 1 }
        handicap()
        var controls: [PlayerInput] = []
        let snapshot = state
        for index in state.cars.indices {
            if let input = inputs[index], state.cars[index].finishSeconds == nil {
                controls.append(input)
            } else if index >= humanSeats, !state.cars[index].wrecked, state.cars[index].finishSeconds == nil {
                let trigger = triggers.indices.contains(index) ? triggers[index] : Trigger()
                let second = Self.bySecondRoad(snapshot, car: index, track: track)
                let context = BotContext(track: second?.road ?? track, configuration: configuration, state: second?.state ?? snapshot,
                    carIndex: index, weaponCooldownTicks: trigger.cooldown, weaponsCold: weaponsCold)
                let decision = botDrivers[index].decide(context)
                controls.append(decision.input)
            } else {
                botDrivers[index].reset()
                controls.append(state.cars[index].wrecked ? .idle(tick: state.tick) : Self.paceCommand(
                    track: track, car: state.cars[index], configuration: configuration,
                    pace: configuration.rivalPace, tick: state.tick))
            }
        }
        launch(inputs: inputs, controls: &controls, events: &events)
        relight(inputs: inputs, controls: &controls, events: &events)
        for index in state.cars.indices {
            integrate(car: index, control: controls[index])
        }
        // Every shooter still flying fires, even once the host's own race is
        // over: a guest's pads must not go dead because car 0 finished or
        // blew up. The autopilot holds its own fire off the flag.
        fireWeapons(controls: controls, events: &events)
        haulRopes(events: &events)
        flyBolts(events: &events)
        resolveShipContacts(events: &events)
        for index in state.cars.indices {
            settle(car: index, events: &events)
        }
        for index in state.cars.indices where Self.wornOut(state.cars[index], configuration: configuration) {
            wreck(index, at: state.cars[index].position, events: &events)
        }
        for event in events {
            if case let .impact(car, share) = event, share >= 0.5, botDrivers.indices.contains(car) {
                botDrivers[car].noteImpact(at: state.elapsed)
            }
        }
        recordTrail()
        advanceClock()
        state.tick &+= 1
        lastEvents = events
    }

    /// Ticks to look back for a shooter `lead` real seconds of one-way lag
    /// away, who also draws the field `playoutDelay` late. Zero for no
    /// measured lag. Game ticks: the clock is `timeScale` game seconds a
    /// real second. Capped, so a bad link buys a bounded edge, never a veto.
    public static func rewindTicks(lead: Double, playoutDelay: Double = 0.05, timeScale: Double, stepDuration: Double) -> Int {
        guard lead.isFinite, lead > 0, stepDuration > 0 else { return 0 }
        let seconds = min(lead + max(0, playoutDelay), maximumPilotLead) * min(1, max(0.05, timeScale.isFinite ? timeScale : 1))
        return min(maximumRewindTicks, Int((seconds / stepDuration).rounded()))
    }

    private mutating func recordTrail() {
        guard pilotRewind.contains(where: { $0 > 0 }) else {
            if !carTrail.isEmpty { carTrail.removeAll() }
            return
        }
        carTrail.append(state.cars.map(\.position))
        if carTrail.count > Self.maximumRewindTicks { carTrail.removeFirst(carTrail.count - Self.maximumRewindTicks) }
    }

    /// Where `car` was `ticksAgo` ticks before this one's flight, or where it
    /// is now when the trail does not reach back that far.
    func position(of car: Int, ticksAgo: Int) -> SIMD2<Double> {
        guard ticksAgo > 0, carTrail.count >= ticksAgo else { return state.cars[car].position }
        let row = carTrail[carTrail.count - ticksAgo]
        return row.indices.contains(car) ? row[car] : state.cars[car].position
    }

    /// Ticks the shooter in `seat` was looking back; zero for none.
    func rewind(of seat: Int) -> Int {
        pilotRewind.indices.contains(seat) ? max(0, pilotRewind[seat]) : 0
    }

    /// The field as the pilot in `shooter` saw it: every other car where it
    /// was `rewind(of:)` ticks ago, the shooter's own ship where it is now
    /// (a guest flies its own ship ahead, so the host's present is what its
    /// screen had). Only positions move back; the rest is the present, so a
    /// catch made on the rewound field holds and hauls in the present.
    func field(seenBy shooter: Int) -> [CarState] {
        let looked = rewind(of: shooter)
        guard looked > 0, carTrail.count >= looked else { return state.cars }
        var cars = state.cars
        for index in cars.indices where index != shooter {
            cars[index].position = position(of: index, ticksAgo: looked)
        }
        return cars
    }

    /// The handicap: writes each ship's place into it, leader 0 to last 1.
    /// The host's word every tick; a guest reads it off the snapshot.
    public mutating func handicap() {
        guard configuration.trailSpeed > 0, state.cars.count > 1 else { return }
        for (place, car) in state.standings.enumerated() where state.cars.indices.contains(car) {
            state.cars[car].trail = (Double(place) / Double(state.cars.count - 1) * 15).rounded() / 15
        }
    }

    /// Every ship is in: over the line or wrecked. Nothing left to race.
    public var isSettled: Bool {
        state.cars.allSatisfy { $0.finishSeconds != nil || $0.wrecked }
    }

    /// Races the rest of the field with nobody on the pads -- bots on their
    /// line, any pilot's car on autopilot -- until every ship is in or
    /// `maxTicks` are spent. A pilot who wrecked in the lead is passed by
    /// everyone who would have passed them, and takes whatever is left.
    /// Returns the finishes and wrecks it produced, in order; laps, strikes
    /// and shots along the way are not worth announcing at this speed.
    @discardableResult
    public mutating func runToFinish(maxTicks: Int) -> [TrackEvent] {
        var produced: [TrackEvent] = []
        var spent = 0
        while state.phase != .countdown, !isSettled, spent < maxTicks {
            step(inputs: [:])
            spent += 1
            for event in lastEvents {
                switch event {
                case .carFinished, .carWrecked: produced.append(event)
                default: break
                }
            }
        }
        return produced
    }
}
