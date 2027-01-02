import WARBLECore
import Observation
import QuartzCore
import SwiftUI
import UIKit
import simd

/// A fixed-step pump around `TrackEngine`: pads and keys in, 120 ticks a
/// second through the engine, one snapshot a frame out to the scene and HUD.
///
/// Online, the host pumps the one real engine with every pilot's input and
/// puts the race on the wire; a guest never steps an engine at all -- it
/// sends its pads and draws the host's snapshots, renumbered so its own car
/// is car zero and everything downstream reads it as "you".
@MainActor
@Observable
final class TrackSession {
    private(set) var state: TrackState
    /// `state` as the finish board, spectator bar and results card read it:
    /// republished only when a place, lap, finish, wreck, best lap or hull
    /// percent changes. `state` is set every frame, so a view reading it
    /// rebuilt at the display's rate -- after the flag that was the results
    /// card, the finish board and the whole of `TrackView` (through
    /// `everyPilotFinished`), at 120 Hz on an iPad, for as long as the
    /// field raced on.
    private(set) var board: TrackState
    private(set) var phase: RacePhase = .countdown
    private(set) var redLights = 0
    private(set) var weaponsLocked = false
    private(set) var weaponsColdSecondsRemaining = 0.0
    /// Weapons held cold until the leader starts lap two.
    private(set) var weaponsColdFirstLap = false
    private(set) var ropeAttached = false
    /// The pilot's bolts and lasso casts left this race.
    private(set) var boltAmmo = CarState.raceAmmo
    private(set) var lassoAmmo = CarState.raceAmmo
    /// The pilot's fuel (1 full), and whether this race limits fuel.
    private(set) var playerFuel = 1.0
    private(set) var limitedFuel = false
    private(set) var playerDamage = 0.0
    /// What the pit stop before this race did for the pilot's hull, for the
    /// "REPAIRED" readout; nil when nothing was carried in or nothing mended.
    private(set) var startRepair: HullRepair?
    /// How far round the pilot's counter-turn flip is wound (0...1, in
    /// twentieths), and whether a burst is charged waiting for a gas press.
    private(set) var flipCharge = 0.0
    private(set) var flipReady = false
    /// Ships the pilot has put out this race (solo; `TrackEngine.kills`).
    private(set) var playerKills = 0
    /// A guest's own record of who went over an open edge, from the host's
    /// `.carWrecked` (the snapshot only says wrecked): the speed it left
    /// with and how long it has been falling.
    private var fallen: [Int: (drift: SIMD2<Double>, seconds: Double)] = [:]
    private(set) var isPaused = false

    @ObservationIgnored var torque = 0.0
    @ObservationIgnored var thrust = false

    /// The bump bolt and gravity rope pads.
    @ObservationIgnored var fire = false
    @ObservationIgnored var rope = false
    /// Active engine tuning configuration for HUD readouts such as live gear RPM.
    var activeConfiguration: TrackConfiguration { engine.configuration }

    /// Sequential shifter position (1...4 = manual gears, 0 = direct drive).
    @ObservationIgnored var playerGear: Int = {
        #if targetEnvironment(macCatalyst)
        return Gearbox.low
        #else
        return 0
        #endif
    }()
    @ObservationIgnored private(set) var experimentalTouchActive = false
    @ObservationIgnored private var previousStalled = false
    @ObservationIgnored private var experimentalFirePulse = false
    @ObservationIgnored private var experimentalRopePulse = false
    @ObservationIgnored private var previousRope = false
    @ObservationIgnored private var previousFire = false
    @ObservationIgnored private var previewCooldownUntil: CFTimeInterval = 0
    @ObservationIgnored private var previousThrust = false
    /// The start light called last: the red lights lit (1, 2, 3) on the
    /// grid, 0 for the green. Worked out from the phase every frame, so a
    /// restart or the next round of a Grand Prix calls it again with
    /// nothing to reset.
    @ObservationIgnored private var startCall: Int?
    /// The pilot's launch off the green, on screen for a beat, and its
    /// reaction in seconds.
    private(set) var launchCall: LaunchGrade?
    private(set) var launchReaction = 0.0
    @ObservationIgnored private var launchShown = 0.0
    /// A jump start flooded the engine: pumps of the gas still owed before
    /// it catches. The engine decides when it relights (`.relit`); this
    /// count is only the HUD's, from this board's own pad.
    private(set) var flooded = false
    private(set) var pumpsLeft = 0
    @ObservationIgnored private var floodGas = true
    /// Seconds since the green on this board.
    @ObservationIgnored private var sinceGreen = 0.0
    /// The first frames after the green, for the link log (`StartupFrameWatch`).
    @ObservationIgnored private var startWatch = StartupFrameWatch()
    /// Where each frame's work goes, for the link log's PHASE figures.
    @ObservationIgnored private let phaseClock = FramePhaseClock()
    /// The worst of the first frames of a session, before the green.
    @ObservationIgnored private var loadWatch = LoadFrameWatch()
    /// Name tags and hulls change with a roster, not every frame.
    @ObservationIgnored private var tagGate = RefreshGate(interval: 0.5)
    @ObservationIgnored private var hullGate = RefreshGate(interval: 0.5)
    @ObservationIgnored private var pilotCountGate = RefreshGate(interval: 0.5)
    @ObservationIgnored private var cachedPilotCount = 0
    /// Auto-accelerate hands the burn over only once the pilot has launched
    /// (pressed and let go) or a beat after the green: holding the burn on
    /// through the lights would jump every start, and switching it on at
    /// the green would be a perfect launch every time.
    @ObservationIgnored private var autoLaunched = false
    @ObservationIgnored private var launchPressed = false
    /// A guest's launch as it saw it: `sinceGreen` at the first press made
    /// after the green reached this screen. Gas held through the green
    /// reports nothing, and the host times it by its own clock.
    @ObservationIgnored private var guestLaunchReaction: Double?
    @ObservationIgnored private var guestGasWasOn = true
    private static let autoLaunchSeconds = 0.8
    /// How long GO has stayed up after the lights.
    @ObservationIgnored private var goShown = 0.0
    /// GO on screen for a beat once the race is live.
    private(set) var showingGo = false
    /// FINAL LAP on screen for a beat as the pilot starts the last lap.
    private(set) var showingFinalLap = false
    @ObservationIgnored private var finalLapShown = 0.0
    /// WEAPONS FREE and the edge glow, for a beat as the weapons lock lifts.
    private(set) var showingWeaponsFree = false
    @ObservationIgnored private var weaponsFreeShown = 0.0

    let scene: TrackScene
    /// What this grid was built from. Sliders only bite on a fresh grid.
    private(set) var tuning: TrackTuningSnapshot
    /// Nil for a race against bots on this phone alone.
    let online: OnlineMatchCoordinator?
    @ObservationIgnored private var engine: TrackEngine
    @ObservationIgnored private var frameDriver: FrameDriver?
    @ObservationIgnored private var previousTimestamp: CFTimeInterval?
    @ObservationIgnored private var accumulator = 0.0
    /// Guest only: when the own ship flies (`GuestStepPacer`, build 155).
    @ObservationIgnored private var pacer = GuestStepPacer()
    #if DEBUG
    private(set) var debugFPS = 0
    @ObservationIgnored private var debugFrameTimes: [CFTimeInterval] = []
    #endif
    @ObservationIgnored private var tick: UInt64 = 0
    @ObservationIgnored private var scores = LeaderboardTracker()
    /// Solo: the Grand Prix this grid is a round of, cars as on this grid.
    /// Online the coordinator holds it, in host car indices.
    private(set) var soloSeries: GrandPrix
    /// True if a new personal best lap was set this race.
    private(set) var isNewPersonalBest = false
    /// The new PB time in seconds, if one was set.
    private(set) var newPersonalBestSeconds: Double?
    /// Hundredths behind `newPersonalBestSeconds`, so the results banner
    /// submits the exact lap it announced.
    private(set) var newPersonalBestHundredths: Int?

    // Host.
    @ObservationIgnored private var sentRailRevision: UInt64 = 0
    /// The rails as the guests have them: each packet is the dents since.
    @ObservationIgnored private var sentRails: RailDeformation?
    @ObservationIgnored private var railsSentAt: CFTimeInterval = 0
    private static let snapshotEveryTicks: UInt64 = LinkBudget.snapshotEveryTicks
    private static let railInterval: CFTimeInterval = LinkBudget.railInterval
    /// Ruts go as deltas against the map as last sent, about once a second:
    /// a guest's own ship is channelled by them on the host, so its
    /// prediction should be too, and it gets to see them.
    @ObservationIgnored private var sentRutRevision: UInt64 = 0
    @ObservationIgnored private var rutsSentAt: CFTimeInterval = 0
    @ObservationIgnored private var sentRuts: TrackRutMap?
    private static let rutInterval: CFTimeInterval = LinkBudget.rutInterval
    /// Reliable bytes a second for rails and ruts together (build 109): a
    /// delta over budget waits, and the next packet carries it.
    @ObservationIgnored private var wearBudget = WearBudget()
    /// Which tick of each guest's pads the engine has flown, sent in every
    /// snapshot so the guest can reconcile its predicted ship against it.
    @ObservationIgnored private var acknowledger = InputAcknowledger()
    @ObservationIgnored private var snapshotStream = SnapshotStream()
    /// Once every pilot is in, the rest of the field races on at speed so
    /// a pilot wrecked in the lead is passed by whoever would have passed
    /// them. The fast-forward takes this much of each frame -- a fixed 24
    /// ticks a frame dropped the host to 26 FPS and pushed its rut deltas
    /// past 100 KB/s (build 79's meter) -- in slices of this many ticks,
    /// and this many ticks in all before a stuck bot is left where it is.
    /// 3 ms (was 4): the Mac host still dipped to 30 FPS through the settle
    /// on top of a 60 Hz render that is already most of the frame.
    private static let settleFrameSeconds: CFTimeInterval = 0.003
    private static let settleSliceTicks = 8
    private static let settleMaxTicks = 120 * 180
    /// The rate this board is drawing at: the host's online pick (after
    /// any Low Power Mode cap). Only the guest step caps read it.
    @ObservationIgnored private var renderRate = OnlineFrameRate.defaultValue
    @ObservationIgnored private var renderRateNoted = false
    /// Caps guest prediction steps per display frame so a link spike cannot
    /// run an entire tick backlog inside one `guestFrame`: 6 at 60/120 Hz
    /// as before, 8 at 30 Hz where one frame is four ticks.
    private var maximumGuestStepsPerFrame: Int { OnlineFrameRate.maximumGuestSteps(at: renderRate) }
    @ObservationIgnored private var settleBudget = TrackSession.settleMaxTicks
    @ObservationIgnored private var lastReconciledHostTick: UInt64?
    @ObservationIgnored private var lastReconciledAck: UInt64?
    /// Snapshots keep their racing cadence through the settle; one a frame
    /// doubled the unreliable traffic for nothing.
    @ObservationIgnored private var settleSnapshotAt: CFTimeInterval = 0
    @ObservationIgnored private var snapshotSentAt: CFTimeInterval = 0
    /// Game seconds per real second: the engine's clock solo/host, the
    /// host's last snapshot on a guest.
    private var clockScale: Double {
        let scale = (online?.isAuthoritative == false ? hostState?.timeScale : engine.state.timeScale) ?? 1
        return scale.isFinite ? min(1, max(0.05, scale)) : 1
    }
    /// Round trip in game ticks: at 0.4× a 100 ms ping is 5 ticks, not 12.
    private var roundTripTicks: UInt64 {
        (online?.roundTrip ?? RoundTripEstimator()).ticks(stepsPerSecond: 120 * clockScale)
    }
    /// The pilot wrecked: their form waits for the settled place.
    @ObservationIgnored private var formPending = false
    /// Shared input delay, like Smash: every car, the host's included, is
    /// applied at sampleTick + D. Pads, newest last. Offline is a no-op.
    @ObservationIgnored private var padHistory: [PlayerInput] = []
    private(set) var sharedDelayTicks = 0
    @ObservationIgnored private var delayAdjustedAt: CFTimeInterval = 0
    @ObservationIgnored private var delayLastRaisedAt: CFTimeInterval = 0
    @ObservationIgnored private var skipNextFrameGap = false
    /// Counts each time the app goes inactive or comes back, so a frame (or
    /// a call inside it) that the app spent part of in the background can be
    /// told apart from a real hitch.
    @ObservationIgnored private var inactiveTransitions = 0
    @ObservationIgnored private var frameInactiveTransitions = 0
    /// This frame overlapped time the app was not active.
    private var frameCrossedInactivity: Bool {
        inactiveSince != nil || inactiveTransitions != frameInactiveTransitions || skipNextFrameGap
    }
    private var callCrossedInactivity: Bool {
        inactiveSince != nil || inactiveTransitions != frameInactiveTransitions
    }
    /// Never more than this, however bad the link: past it the race is
    /// unflyable for everyone.
    private static let maximumSharedDelayTicks = 24

    // Guest.
    private let seat: Int
    @ObservationIgnored private var rails: RailDeformation
    @ObservationIgnored private var ruts: TrackRutMap
    /// Our acknowledged tick when the host sent each: which of our own
    /// dents and wear its copies already show.
    @ObservationIgnored private var railsTick: UInt64 = 0
    @ObservationIgnored private var rutsTick: UInt64 = 0
    @ObservationIgnored private var hostState: TrackState?
    @ObservationIgnored private var smoothing = RaceSmoothing()
    /// On the host, smooths remote pilots between snapshots so their ships
    /// glide instead of stair-stepping when packets bunch up.
    @ObservationIgnored private var fieldSmoothing = RaceSmoothing()
    @ObservationIgnored private var lastInputTick: UInt64 = 0
    /// Wall clock of the last pad packet. Inputs go out at
    /// `LinkBudget.inputSendHz`, not once a display frame.
    @ObservationIgnored private var lastInputSentAt: CFTimeInterval = 0
    /// The launch reaction only needs to cross the wire once.
    @ObservationIgnored private var sentLaunchReaction = false
    /// 120 Hz pads waiting to go out, newest last, capped at the wire window.
    @ObservationIgnored private var outgoingPads: [PlayerInput] = []
    /// Next guest frame should send immediately, even without a new step
    /// or a button edge: set after an inactive→active transition.
    @ObservationIgnored private var inputFlushRequested = false
    @ObservationIgnored private var inactiveInputTimer: Timer?
    @ObservationIgnored private var inactiveBackgroundTask = UIBackgroundTaskIdentifier.invalid
    /// Buttons on the last packet, so a fire or gear change can go out at
    /// once instead of waiting for the heartbeat.
    @ObservationIgnored private var lastSentButtons: UInt8?
    /// Last snapshot's bolts, so a guest can flash a muzzle when a new one
    /// appears. Scrapes and other VFX already come from snapshot flags.
    @ObservationIgnored private var lastSeenBolts: [Bolt] = []
    @ObservationIgnored private var hasSeenBoltSnapshot = false
    /// Half the ping, in seconds, eased so a ping spike never jerks the field.
    @ObservationIgnored private var transit = 0.0
    private static let transitSlewPerSecond = 0.02
    /// This guest's own ship, flown here the instant the pads move and
    /// reconciled against every snapshot. Nil when hosting or solo.
    @ObservationIgnored private var predictor: ShipPredictor?
    /// The pads as last put on the wire. A guest sends every other tick and
    /// the host flies what it last heard between packets, so the prediction
    /// flies the same held pads on the ticks in between.
    @ObservationIgnored private var heldPads = PlayerInput.idle(tick: 0)
    @ObservationIgnored private var cachedInvertSteering = false
    @ObservationIgnored private var cachedSteeringStrength = 1.0
    @ObservationIgnored private var cachedAutoThrust = false
    @ObservationIgnored private var cachedSpeedUnit = "KM/H"
    @ObservationIgnored private var cachedPlaceTint = UIColor.cyan

    init(tuning: TrackTuningSnapshot = .defaults, online: OnlineMatchCoordinator? = nil) {
        self.online = online
        let tuning = online?.hostTuning ?? tuning
        self.tuning = tuning
        seat = online?.localCar ?? 0
        // A guest never steps its engine, so its lights' hold is the host's,
        // seen as the green arriving in a snapshot.
        let guest = online.map { !$0.isAuthoritative } ?? false
        let engine = Self.engine(
            for: tuning,
            pilots: online?.seating.count ?? 1,
            online: online != nil,
            grid: Self.grid(for: tuning, online: online, series: nil),
            startHold: guest ? 0 : TrackEngine.randomStartHold(),
            damage: online?.series.damage
        )
        self.engine = engine
        startRepair = HullRepair(carried: online?.series.damage, cars: engine.state.cars, seat: seat)
        soloSeries = GrandPrix(
            rounds: online == nil ? tuning.races : 1,
            cars: engine.state.cars.count,
            trackIDs: GrandPrix.schedule(first: tuning.trackID, rounds: tuning.races, catalog: TrackCatalog.all.map(\.id))
        )
        rails = engine.state.deformation
        ruts = engine.state.rutMap
        smoothing = RaceSmoothing(stepDuration: tuning.configuration.stepDuration)
        fieldSmoothing = RaceSmoothing(stepDuration: tuning.configuration.stepDuration)
        let localized = engine.state.localized(for: seat)
        state = localized
        board = localized
        if let online, !online.isAuthoritative {
            predictor = ShipPredictor(track: tuning.track, configuration: tuning.configuration, car: localized.cars[0])
        }
        scene = TrackScene(
            track: tuning.track,
            configuration: tuning.configuration,
            fieldSize: engine.state.cars.count
        )
        scene.colorSeat = seat
        scene.phases = phaseClock
        scene.hulls = Self.gridHulls(cars: engine.state.cars.count, seat: seat, online: online)
        scene.hullParts = Self.gridParts(seat: seat, online: online)
        // Online, the cover is up from the first frame (`LoadGate`).
        scene.coverUp = online != nil
        loadCoverUp = online != nil
        scene.snapshot = state
        refreshPreferences()
        syncViewState()
    }

    struct RosterEntry: Identifiable {
        let car: Int
        let name: String
        let place: Int
        var id: Int { car }
    }

    /// The pilots on the grid, as this board numbers them, leader first.
    var roster: [RosterEntry] {
        guard let online else { return [] }
        return online.pilotNames.map { hostCar, name in
            let car = OnlineSeating.localCar(hostCar, seat: seat)
            return RosterEntry(car: car, name: car == 0 ? "YOU" : name.uppercased(), place: board.place(of: car))
        }
        .sorted { $0.place < $1.place }
    }

    /// A ship's colour by this board's car number: the host's colour for it,
    /// so every phone at the table agrees.
    func color(ofCar car: Int) -> Color {
        ShipPalette.color(OnlineSeating.localCar(car, seat: seat))
    }

    /// The points table in this board's car indices, before this race is
    /// counted. Online it is the host's, with our car swapped into zero.
    var series: GrandPrix {
        guard let online else { return soloSeries }
        var table = online.series
        table.results = table.results.map { $0.map { OnlineSeating.localCar($0, seat: seat) } }
        table.previousRace = table.previousRace?.map { OnlineSeating.localCar($0, seat: seat) }
        return table
    }

    /// The table as the results card shows it: this race's order counted.
    var seriesAfterThisRace: GrandPrix { series.recording(board.standings, kills: isOnline ? nil : engine.kills) }

    /// This race's finishing order as the host sees it, for the host's
    /// table. Only meaningful on the host, where local is host order.
    var hostFinishingOrder: [Int] { state.standings }

    /// The host's ships at the flag, whose hull wear the series carries on.
    var hostCars: [CarState] { engine.state.cars }

    /// Solo: counts this race and drops onto the next round's grid, or, once
    /// the series is over, starts it again from round one.
    func nextRound() {
        guard !isOnline else { return }
        settleForm()
        soloSeries.record(state.standings, cars: engine.state.cars, kills: engine.kills)
        if soloSeries.isComplete { soloSeries = soloSeries.restarted() }
        if let next = soloSeries.nextTrackID { tuning.trackID = next }
        restart()
    }

    /// Host only: every pilot still at the table has taken the flag.
    var everyPilotFinished: Bool { pilotsStillRacing == 0 }

    /// Solo or host: every pilot is in, and so is the rest of the field --
    /// over the line, wrecked, or stuck past the settle budget. Results and
    /// the Grand Prix table are final only once this is true.
    var raceSettled: Bool {
        guard phase == .finished, pilotsIn else { return false }
        return engine.isSettled || settleBudget == 0
    }

    /// Whether the field is still racing on after every pilot is in.
    var fieldRacingOn: Bool { phase == .finished && pilotsIn && !raceSettled }

    private var pilotsIn: Bool { online == nil ? true : everyPilotFinished }

    /// Pilots at the table who have not crossed the line yet. Bots are never
    /// waited on; a pilot who drops is a bot.
    var pilotsStillRacing: Int {
        guard let online else { return 0 }
        return online.pilotNames.keys.filter { hostCar in
            let car = OnlineSeating.localCar(hostCar, seat: seat)
            guard car < board.cars.count else { return false }
            return board.cars[car].finishSeconds == nil && !board.cars[car].wrecked
        }.count
    }

    private func refreshTags() {
        guard let online, tagGate.due(at: CACurrentMediaTime()) else { return }
        var tags: [Int: String] = [:]
        for (hostCar, name) in online.pilotNames {
            let car = OnlineSeating.localCar(hostCar, seat: seat)
            tags[car] = car == 0 ? "YOU" : String(name.uppercased().prefix(12))
        }
        if scene.tags != tags { scene.tags = tags }
    }

    /// The hull each car is drawn as, in this board's car numbers: the local
    /// pilot's pick in car zero, every other pilot's as they said it on the
    /// wire, and the bots from whatever is left.
    private static func gridHulls(cars: Int, seat: Int, online: OnlineMatchCoordinator?) -> [Hull] {
        var pilots: [Int: Hull] = [:]
        if let online {
            for (hostCar, hull) in online.hulls { pilots[OnlineSeating.localCar(hostCar, seat: seat)] = hull }
        }
        pilots[0] = PilotProfileStore.shared.flownHull(allowedBy: HullEntitlements.shared)
        return Hull.grid(cars: cars, pilots: pilots)
    }

    /// Online, a guest's profile can land after the grid was drawn.
    private func refreshHulls() {
        guard online != nil, hullGate.due(at: CACurrentMediaTime()) else { return }
        let hulls = Self.gridHulls(cars: state.cars.count, seat: seat, online: online)
        if scene.hulls != hulls { scene.hulls = hulls }
        let parts = Self.gridParts(seat: seat, online: online)
        if scene.hullParts != parts { scene.hullParts = parts }
    }

    /// The workbench parts on every pilot's ship; bots fly stock.
    private static func gridParts(seat: Int, online: OnlineMatchCoordinator?) -> [Int: [String]] {
        var parts: [Int: [String]] = [:]
        for (hostCar, fitted) in online?.hullParts ?? [:] { parts[OnlineSeating.localCar(hostCar, seat: seat)] = fitted }
        // Solo the weapon mounts are real, so they are drawn; online they are not.
        parts[0] = (online == nil ? HullBuildStore.shared.equipped?.fitted : HullBuildStore.shared.equipped?.parts) ?? []
        return parts.filter { !$0.value.isEmpty }
    }

    /// How many pilots are seated, read a couple of times a second: it comes
    /// from GameKit and only changes when someone joins or drops.
    private func hostPilotCount(_ online: OnlineMatchCoordinator) -> Int {
        if pilotCountGate.due(at: CACurrentMediaTime()) { cachedPilotCount = online.pilotNames.count }
        return cachedPilotCount
    }

    var isOnline: Bool { online != nil }
    private var isGuest: Bool { online.map { !$0.isAuthoritative } ?? false }

    var player: CarState { state.player }
    var fieldSize: Int { board.cars.count }

    /// Publishes outer-view properties only when their values actually change,
    /// avoiding 120 Hz SwiftUI invalidation of `TrackView`, `TouchControls`,
    /// `KeyboardControls`, and `SpriteView`.
    /// Whether anything a results table shows has changed.
    private static func tableMoved(from old: TrackState, to new: TrackState) -> Bool {
        guard old.phase == new.phase, old.lapsToWin == new.lapsToWin,
              old.cars.count == new.cars.count, old.finishOrder == new.finishOrder,
              old.standings == new.standings else { return true }
        return zip(old.cars, new.cars).contains { a, b in
            a.finishSeconds != b.finishSeconds || a.wrecked != b.wrecked
                || a.lapsCompleted != b.lapsCompleted || a.bestLapSeconds != b.bestLapSeconds
                || (a.damage * 100).rounded() != (b.damage * 100).rounded()
        }
    }

    private func syncViewState() {
        if phase != state.phase { phase = state.phase }
        if Self.tableMoved(from: board, to: state) { board = state }
        let lights = TrackEngine.redLights(tick: state.tick, configuration: engine.configuration)
        if redLights != lights { redLights = lights }
        let rawCold = TrackEngine.weaponsColdSecondsRemaining(state: state, configuration: engine.configuration)
        let firstLap = state.phase == .racing && TrackEngine.firstLapCold(state)
        if weaponsColdFirstLap != firstLap { weaponsColdFirstLap = firstLap }
        let locked = state.phase != .finished && (rawCold > 0 || firstLap)
        if weaponsLocked != locked {
            if weaponsLocked, state.phase == .racing {
                showingWeaponsFree = true
                weaponsFreeShown = 0
                SpatialAudioCenter.shared.play(frequency: 990, duration: 0.12, positionX: 0)
                FeedbackCenter.shared.startLight(go: false)
            }
            weaponsLocked = locked
        }
        let quantizedCold = (rawCold * 10).rounded(.up) / 10
        if weaponsColdSecondsRemaining != quantizedCold { weaponsColdSecondsRemaining = quantizedCold }
        let attached = state.ropes.contains { $0.owner == 0 }
        if ropeAttached != attached { ropeAttached = attached }
        if boltAmmo != state.player.boltAmmo { boltAmmo = state.player.boltAmmo }
        if lassoAmmo != state.player.lassoAmmo { lassoAmmo = state.player.lassoAmmo }
        let fuelOn = engine.configuration.limitedFuel
        if limitedFuel != fuelOn { limitedFuel = fuelOn }
        let quantizedFuel = (state.player.fuel * 200).rounded() / 200
        if playerFuel != quantizedFuel { playerFuel = quantizedFuel }
        if TrackHUD.statsBehindTrack { showBackdropStats() }
        let quantizedDamage = (state.player.damage * 100).rounded() / 100
        if playerDamage != quantizedDamage { playerDamage = quantizedDamage }
        let player = state.player
        let wound = player.counterBurnArmed ? abs(player.counterTurnRadians) / max(0.001, engine.configuration.counterTurnRadians) : 0
        let quantizedFlip = (min(1, wound) * 20).rounded() / 20
        if flipCharge != quantizedFlip { flipCharge = quantizedFlip }
        if flipReady != player.counterBurnHeld { flipReady = player.counterBurnHeld }
        let kills = isOnline ? 0 : engine.kills.first ?? 0
        if playerKills != kills {
            if kills > playerKills { FeedbackCenter.shared.shipContact(severity: 1, positionX: 0) }
            playerKills = kills
        }
    }

    private func refreshPreferences() {
        let defaults = UserDefaults.standard
        // Online everyone steers and burns by the same rules.
        let input = OnlineInputRules.preferences(
            invertSteering: defaults.bool(forKey: "invertSteering"),
            steeringStrength: defaults.object(forKey: "steeringStrength") as? Double ?? 1.0,
            autoThrust: defaults.bool(forKey: "autoThrust"),
            online: isOnline
        )
        cachedInvertSteering = input.invertSteering
        cachedSteeringStrength = input.steeringStrength
        cachedAutoThrust = input.autoThrust
        cachedSpeedUnit = defaults.string(forKey: "speedUnit") ?? "KM/H"
        cachedPlaceTint = UIColor(color(ofCar: 0))
    }

    private func showBackdropStats() {
        let car = state.player
        let unit = cachedSpeedUnit
        let speed = unit == "MPH" ? Int((car.speed * 124.27).rounded()) : Int((car.speed * 200).rounded())
        let ratio = car.speed / max(tuning.terminalSpeed, 0.1)
        let speedTint: UIColor = ratio >= 1 ? UIColor(red: 1, green: 0.35, blue: 0.1, alpha: 1) : ratio >= 0.75 ? .yellow : .cyan
        scene.backdropStats.show(.init(
            place: fieldSize > 1 ? "P\(board.place(of: 0))" : nil,
            field: "/\(fieldSize)",
            placeTint: cachedPlaceTint,
            lap: "\(min(state.lapsToWin, car.lapsCompleted + 1))",
            laps: "/\(state.lapsToWin)",
            speed: "\(speed)",
            speedUnit: unit,
            speedTint: speedTint,
            // 0 below 60% of terminal, 1 at it; stepped so it repaints rarely.
            speedHeat: (min(max((ratio - 0.6) / 0.4, 0), 1) * 10).rounded() / 10,
            clock: String(format: "%.2f", car.lapClock),
            best: TrackHUD.clock(car.bestLapSeconds),
            bestSet: car.bestLapSeconds != nil
        ), size: scene.size, viewScale: scene.cameraNode.xScale, pan: scene.panOffset)
    }

    /// Who flies a car, as this board numbers them. Nil for a bot.
    func pilotName(ofCar car: Int) -> String? {
        guard let online else { return nil }
        return online.pilotNames[OnlineSeating.localCar(car, seat: seat)]
    }

    /// What the HUD calls a car: its pilot, or the bot who flies its hull.
    func racerName(ofCar car: Int) -> String {
        pilotName(ofCar: car)?.uppercased() ?? Hull.botName(ofCar: car, hulls: scene.hulls)
    }

    /// One line for the HUD: role, ping and the state of the link.
    var linkLine: String? {
        guard let online else { return nil }
        var parts = [online.isAuthoritative ? "HOST" : "GUEST"]
        if let ping = online.pingMilliseconds {
            parts.append("\(ping) MS")
        } else if !online.isAuthoritative {
            parts.append("RTT ~\(Int(RoundTripEstimator.bootstrapMilliseconds)) MS")
        }
        #if DEBUG
        if !online.isAuthoritative {
            let ingress = online.guestIngress
            parts.append(String(format: "BUF %d T", ingress.bufferDepthTicks))
            if ingress.snapshotRateHz > 0 {
                parts.append(String(format: "SNAP %.0f/S", ingress.snapshotRateHz))
            }
            if ingress.lastCorrection > 0 {
                parts.append(String(format: "FIX %.2f", ingress.lastCorrection))
            }
        }
        #endif
        if isOnline {
            let delay = online.inputDelayTicks
            parts.append("SHARED \(delay)T \(SharedInputDelay.milliseconds(forTicks: delay))MS")
        }
        if ProcessInfo.processInfo.isLowPowerModeEnabled { parts.append("LPM") }
        if let label = online.status.label { parts.append(label) }
        return parts.joined(separator: " · ")
    }

    /// The last five seconds of the link in numbers: frames, bytes,
    /// snapshots and corrections. Nil until the first window closes.
    var meterLine: String? {
        guard let online, let report = online.meterReport else { return nil }
        var line = report.line(role: online.isAuthoritative ? "HOST" : "GUEST")
        if isGuest { line += String(format: " · DELAY %.0f MS", smoothing.delay * 1000) }
        return line
    }

    func start() {
        guard frameDriver == nil else { return }
        // Hooked here, never in init. SwiftUI builds a throwaway session every
        // time the race's parent re-renders (each status or ping change does
        // it); a throwaway that hooks the coordinator leaves the guest's
        // callbacks pointing at an object already gone, and the race freezes.
        // Same bug ASTROSPIKE fixed on 2026-09-07.
        snapshotStream.reset()
        delayAdjustedAt = CACurrentMediaTime()
        delayLastRaisedAt = delayAdjustedAt
        syncSharedInputDelay()
        lastInputSentAt = 0
        inputFlushRequested = false
        sentLaunchReaction = false
        outgoingPads = []
        lastSentButtons = nil
        lastSeenBolts = []
        hasSeenBoltSnapshot = false
        fallen = [:]
        if let online, !online.isAuthoritative {
            online.onEvents = { [weak self] in self?.receive($0) }
            online.onRails = { [weak self] in self?.receive($0) }
            online.onRuts = { [weak self] in self?.receive($0) }
        }
        if let online, online.isAuthoritative {
            online.onKeyframeAck = { [weak self] tick in
                self?.snapshotStream.acknowledged(tick)
            }
        }
        SoundBank.shared.warm()
        GameCenter.shared.setRaceActive(true)
        let driver = FrameDriver { [weak self] timestamp in
            self?.frame(timestamp: timestamp)
        }
        if let rate = onlineFrameRate {
            driver.onRateApplied = { [weak self] applied, lowPowered in
                self?.noteRenderRate(applied, chosen: rate, lowPowered: lowPowered)
            }
            driver.onlineRate = rate
        }
        frameDriver = driver
        driver.start()
    }

    /// Online, the agreed match rate for every board (seating/GO carry it in
    /// the tuning). Solo keeps its own ProMotion behaviour.
    var onlineFrameRate: Int? {
        isOnline ? OnlineFrameRate.clamped(tuning.onlineFrameRate) : nil
    }

    private func noteRenderRate(_ applied: Int, chosen: Int, lowPowered: Bool) {
        guard applied != renderRate || !renderRateNoted else { return }
        renderRate = applied
        renderRateNoted = true
        online?.renderRateAsked = applied
        // What was asked of the display, never what it delivered: the 5-second
        // link line carries the achieved rate, and `meterFrame` warns when it
        // falls short of the agreed one.
        let agreed = OnlineFrameRate.clamped(chosen)
        online?.note(
            "FPS: AGREED \(agreed) · ASKED \(applied)\(lowPowered ? " (LOW POWER)" : "")"
                + " · THIS DEVICE MAX \(DisplayCapability.maximumFramesPerSecond)"
        )
    }

    func stop() {
        stopInactiveInputHeartbeat()
        frameDriver?.stop()
        frameDriver = nil
        scene.teardown()
        if FramePhaseClock.current === phaseClock { FramePhaseClock.current = nil }
        previousTimestamp = nil
        settleForm()
        SoundBank.shared.stopEverything()
        GameCenter.shared.setRaceActive(false)
    }

    func togglePause() {
        guard !isOnline else { return }
        isPaused.toggle()
        frameDriver?.racing = !isPaused
        if isPaused { SoundBank.shared.stopEverything() }
    }

    func resume() {
        refreshPreferences()
        isPaused = false
        frameDriver?.racing = true
    }

    /// Takes the sliders and drops back onto the grid, rails straight again.
    func apply(_ tuning: TrackTuningSnapshot) {
        guard !isOnline else { return }
        self.tuning = tuning
        soloSeries = GrandPrix(
            rounds: tuning.races,
            cars: max(1, tuning.configuration.rivalCount + 1),
            trackIDs: GrandPrix.schedule(first: tuning.trackID, rounds: tuning.races, catalog: TrackCatalog.all.map(\.id))
        )
        restart()
    }

    /// Updates live race tuning without resetting the race grid if track and field size are unchanged.
    func updateLiveTuning(_ newTuning: TrackTuningSnapshot) {
        guard !isOnline else { return }
        if newTuning.trackID != tuning.trackID || newTuning.laps != tuning.laps || newTuning.rivalCount != tuning.rivalCount || newTuning.races != tuning.races {
            apply(newTuning)
        } else {
            tuning = newTuning
            engine.updateConfiguration(newTuning.configuration)
            scene.updateConfiguration(newTuning.configuration)
            resume()
        }
    }

    func restart() {
        guard !isOnline else { return }
        refreshPreferences()
        startWatch = StartupFrameWatch()
        engine = Self.engine(
            for: tuning,
            pilots: 1,
            grid: Self.grid(for: tuning, online: nil, series: soloSeries),
            startHold: TrackEngine.randomStartHold(),
            damage: soloSeries.damage
        )
        startRepair = HullRepair(carried: soloSeries.damage, cars: engine.state.cars, seat: 0)
        scores = LeaderboardTracker()
        state = engine.state
        syncViewState()
        scene.reset(track: tuning.track, configuration: tuning.configuration, state: engine.state)
        accumulator = 0
        pacer.reset()
        paintWait = 0
        tick = 0
        settleBudget = Self.settleMaxTicks
        formPending = false
        isPaused = false
        lastReconciledHostTick = nil
        lastReconciledAck = nil
        isNewPersonalBest = false
        newPersonalBestSeconds = nil
        newPersonalBestHundredths = nil
        SoundBank.shared.stopEverything()
        playerGear = startingGear
        shiftGasUntil = 0
        previousStalled = false
    }

    /// Races start in 1st gear on Mac Catalyst or whenever gesture gears are on.
    private var startingGear: Int {
        #if targetEnvironment(macCatalyst)
        return Gearbox.low
        #else
        return experimentalTouchActive ? Gearbox.low : 0
        #endif
    }

    /// Solo races pause when the app goes to the background. An online race
    /// cannot: every other board is still flying.
    func setApplicationActive(_ active: Bool) {
        probe("audio.setAppActive") {
            SpatialAudioCenter.shared.setAppActive(active)
        }
        if !active {
            if !isOnline { isPaused = true }
            SoundBank.shared.stopEverything()
            if inactiveSince == nil {
                inactiveSince = CACurrentMediaTime()
                inactiveTransitions += 1
            }
            startInactiveInputHeartbeat()
        } else {
            SoundBank.shared.keepAlive()
            stopInactiveInputHeartbeat()
            if let inactiveSince {
                self.inactiveSince = nil
                skipNextFrameGap = true
                inactiveTransitions += 1
                online?.meterResumed(afterInactive: CACurrentMediaTime() - inactiveSince)
            }
            // Display-link time can stall across an inactive gap, and the
            // compact window may have been emptied by a clock jump: force
            // the next frame (and an immediate heartbeat) to sample and send.
            lastInputSentAt = 0
            inputFlushRequested = true
        }
    }

    /// Keeps sampling and sending pads for a short time while the display
    /// link is paused (Control Center, app switcher). Host input expires
    /// after 0.5 s; without this a 2–3 s glance left the host flying a bot.
    private func startInactiveInputHeartbeat() {
        guard isOnline, isGuest else { return }
        stopInactiveInputHeartbeat()
        let timer = Timer(timeInterval: LinkBudget.inputSendInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.inactiveInputPulse()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        inactiveInputTimer = timer
        inactiveBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "astrocross-input") { [weak self] in
            Task { @MainActor in
                self?.stopInactiveInputHeartbeat()
            }
        }
        // Do not wait a full interval before the first pulse: host input
        // expires in 0.5 s, and the display link may already have stopped.
        timer.fire()
    }

    private func inactiveInputPulse() {
        guard isOnline, isGuest, !isPaused else { return }
        let now = CACurrentMediaTime()
        if let previousTimestamp, now - previousTimestamp < LinkBudget.inputSendInterval * 0.8 {
            return
        }
        frame(timestamp: now)
    }

    private func stopInactiveInputHeartbeat() {
        inactiveInputTimer?.invalidate()
        inactiveInputTimer = nil
        if inactiveBackgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(inactiveBackgroundTask)
            inactiveBackgroundTask = .invalid
        }
    }
    @ObservationIgnored private var inactiveSince: CFTimeInterval?

    private func frame(timestamp: CFTimeInterval) {
        guard let previousTimestamp else {
            self.previousTimestamp = timestamp
            return
        }
        let gap = timestamp - previousTimestamp
        let crossedInactivity = frameCrossedInactivity
        frameInactiveTransitions = inactiveTransitions
        let elapsed = min(gap, 0.1)
        self.previousTimestamp = timestamp
        #if DEBUG
        recordDebugFPS(timestamp)
        #endif
        guard !isPaused else { return }
        if isOnline, let online {
            // Host too: a failed match (Game Center error, everyone gone)
            // stops the race instead of carrying on alone under the card.
            let failed = if case .failed = online.status { true } else { false }
            if GuestRaceLink.linkEnded(statusFailed: failed, lifecycle: online.lifecycle) {
                if frameDriver != nil { stop() }
                return
            }
            if !GuestRaceLink.shouldAdvanceRaceFrames(lifecycle: online.lifecycle) {
                return
            }
        }
        if crossedInactivity {
            skipNextFrameGap = false
        } else if FrameHitch.shouldLog(duration: gap) {
            online?.note(FrameHitch.betweenFramesMessage(milliseconds: Int((gap * 1000).rounded())))
        }

        FramePhaseClock.current = phaseClock
        let began = CACurrentMediaTime()
        if isGuest {
            probe("guestFrame") { guestFrame(timestamp: timestamp, elapsed: elapsed) }
        } else {
            probe("hostFrame") { hostFrame(timestamp: timestamp, elapsed: elapsed) }
        }
        let work = CACurrentMediaTime() - began
        let phases = phaseClock.finishFrame(work: work)
        let slowCalls = SlowCall.drain()
        // A frame the app spent in the background is not a hitch: its gap,
        // work and phases include the time away. The INACTIVE line says it.
        if crossedInactivity || callCrossedInactivity {
            online?.meterSkipInactiveFrame()
        } else {
            for line in slowCalls { online?.note(line) }
            online?.meterFrame(at: timestamp, work: work, phases: phases)
            if online != nil, !loadWatch.isDone, let line = loadWatch.record(work: work, phases: phases) { online?.note(line) }
            if state.phase != .countdown, !startWatch.isDone {
                if let line = startWatch.record(work: work, gap: gap) { online?.note(line) }
            }
        }

        if let online { updateLoadCover(online, now: timestamp) }
        callTheStart(elapsed: elapsed)

        // Show the beam's reach before the press. Both weapons share a
        // cooldown, so a recent press temporarily hides the cone.
        let attached = state.ropes.contains { $0.owner == 0 }
        if (rope && !previousRope && !attached) || (fire && !previousFire) {
            previewCooldownUntil = timestamp + engine.configuration.refireSeconds
        }
        previousRope = rope
        previousFire = fire
        // A beam held on and sweeping shows its cone through the delay.
        let rawCold = TrackEngine.weaponsColdSecondsRemaining(state: state, configuration: engine.configuration)
        // Local races know the actual trigger tick even in slow motion.
        let ready = isGuest ? timestamp >= previewCooldownUntil : engine.localTriggerReady
        scene.aimReady = state.phase == .racing && !attached
            && rawCold == 0 && !TrackEngine.firstLapCold(state) && (ready || rope)
        scene.beamOn = rope

        let stalledNow = state.player.engineStalled
        if stalledNow && !previousStalled {
            SoundBank.shared.play(.impactThud, positionX: 0, volume: 0.9)
            FeedbackCenter.shared.controlPressed()
        }
        previousStalled = stalledNow

        let isThrusting = (thrust || shiftGas) && state.phase == .racing && !stalledNow
        if previousThrust && !isThrusting {
            SoundBank.shared.triggerThrottleRelease(positionX: 0)
        }
        previousThrust = isThrusting

        let playerRPM = Gearbox.rpm(
            speed: state.player.speed,
            terminalSpeed: engine.configuration.terminalSpeed * engine.configuration.power(of: state.player),
            gear: state.player.gear,
            thrusting: isThrusting
        )
        SoundBank.shared.driveThrusters(
            pressed: isThrusting,
            positionX: 0,
            dt: elapsed,
            speed: state.player.speed / engine.configuration.terminalSpeed,
            gear: state.player.gear,
            rpm: playerRPM,
            stalled: stalledNow
        )
    }

    /// A beep and a tick in the hand as each red light comes on, then a
    /// higher, longer note on the green, so the start can be heard with eyes
    /// on the pads. The reds hold for a random beat before the green, so it
    /// is a reaction, not a count.
    private func callTheStart(elapsed: Double) {
        let call: Int? = switch state.phase {
        case .countdown: redLights
        case .racing: 0
        default: nil
        }
        if call != startCall {
            if let call, call > 0 {
                SpatialAudioCenter.shared.play(frequency: 660, duration: 0.16, positionX: 0)
                FeedbackCenter.shared.startLight(go: false)
            } else if call == 0, startCall == 3 {
                // Only off the back of the third red: a guest joining a race
                // already under way hears no green.
                SpatialAudioCenter.shared.play(frequency: 1320, duration: 0.45, positionX: 0)
                FeedbackCenter.shared.startLight(go: true)
                showingGo = true
                goShown = 0
            }
            startCall = call
        }
        if showingGo {
            goShown += elapsed
            if goShown > 0.8 || state.phase != .racing { showingGo = false }
        }
        if showingFinalLap {
            finalLapShown += elapsed
            if finalLapShown > 1.6 || state.phase != .racing { showingFinalLap = false }
        }
        if showingWeaponsFree {
            weaponsFreeShown += elapsed
            if weaponsFreeShown > 2.4 || state.phase != .racing { showingWeaponsFree = false }
        }
        if state.phase == .countdown {
            sinceGreen = 0
            autoLaunched = false
            launchPressed = false
            flooded = false
            guestLaunchReaction = nil
            guestGasWasOn = thrust
        } else if flooded {
            // Pumping: the pad is raw gas, and auto-accelerate waits.
            sinceGreen += elapsed * clockScale
            if thrust, !floodGas { pumpsLeft = max(0, pumpsLeft - 1) }
            floodGas = thrust
        } else {
            sinceGreen += elapsed * clockScale
            if !autoLaunched {
                if thrust {
                    launchPressed = true
                } else if launchPressed || sinceGreen > Self.autoLaunchSeconds {
                    autoLaunched = true
                }
            }
        }
        if launchCall != nil, !flooded {
            launchShown += elapsed
            if launchShown > 1.4 { launchCall = nil }
        }
    }

    /// Bound the wait for a network host or a detached view.
    private static let paintWaitSeconds = 4.0
    @ObservationIgnored private var paintWait = 0.0
    /// Online: the loading cover is up (`TrackReveal.coverUp`).
    var loadCoverUp = false
    /// Host: the lights wait on every board's track (`LoadGate`).
    @ObservationIgnored private var loadGate: LoadGate?
    /// Guest: when to say `.loaded` (`LoadedReport`).
    @ObservationIgnored private var loadedReport = LoadedReport()
    @ObservationIgnored private var loadStartedAt: CFTimeInterval?
    @ObservationIgnored private var ownPaintNoted = false

    /// Host: the grid holds at tick 0 until this board has painted and
    /// every pilot has said `.loaded`, or the gate's timeout has gone by.
    private func hostLoadGateOpen(_ online: OnlineMatchCoordinator) -> Bool {
        let now = CACurrentMediaTime()
        var gate = loadGate ?? LoadGate(startedAt: now)
        defer { loadGate = gate }
        if gate.isOpen { return true }
        guard let release = gate.check(
            now: now,
            hostPainted: scene.paintReady,
            waitingOn: online.pilotsToLoad,
            loaded: online.loadedPeers
        ) else { return false }
        switch release {
        case let .allLoaded(seconds):
            online.note("LOADED: ALL PILOTS IN \(Self.millis(seconds)) MS · LIGHTS GO")
        case let .timedOut(missing, hostPainted, seconds):
            // Only start without a pilot who is still connected and sending.
            // A stalled or vanished pilot means the link is gone: end the
            // match instead of racing on alone.
            let onLink = online.playersOnLink
            let linkFailed = if case .failed = online.status { true } else { !online.lifecycle.acceptsGameplayData }
            if linkFailed || (!missing.isEmpty && !OnlineLinkHold.loadTimeoutMayStart(
                missing: missing, stalled: online.stalledPeers, onLink: onLink
            )) {
                for id in missing { online.note("\(online.nameOf(id).uppercased()) NEVER LOADED · LINK STALLED OR GONE") }
                online.note("LOADED: GAVE UP AFTER \(Self.millis(seconds)) MS · LINK LOST, NOT STARTING")
                online.endMatchForLostLink()
                return false
            }
            for id in missing { online.note("\(online.nameOf(id).uppercased()) NEVER LOADED · STARTING") }
            if !hostPainted { online.note("HOST TRACK NOT PAINTED · STARTING") }
            online.note("LOADED: GAVE UP AFTER \(Self.millis(seconds)) MS · LIGHTS GO")
        }
        return true
    }

    /// Online, every frame: a guest says `.loaded` once painted, and the
    /// loading cover stays up until the start has been called and this
    /// board's track is on the glass.
    private func updateLoadCover(_ online: OnlineMatchCoordinator, now: CFTimeInterval) {
        let since = loadStartedAt ?? now
        loadStartedAt = since
        let painted = scene.paintReady
        let started: Bool
        if isGuest {
            let lightsStarted = (hostState?.tick ?? 0) > 0
            if loadedReport.due(now: now, painted: painted, lightsStarted: lightsStarted) {
                if loadedReport.sent == 1 {
                    online.note("LOADED: TRACK PAINTED IN \(Self.millis((loadedReport.paintedAt ?? now) - since)) MS · TOLD THE HOST")
                }
                online.sendLoaded()
            }
            started = lightsStarted
        } else {
            if painted, !ownPaintNoted {
                ownPaintNoted = true
                online.note("LOADED: HOST TRACK PAINTED IN \(Self.millis(now - since)) MS")
            }
            started = loadGate?.isOpen ?? false
        }
        let up = TrackReveal.coverUp(online: true, started: started, paintReady: painted)
        scene.coverUp = up
        if loadCoverUp != up { loadCoverUp = up }
    }

    private static func millis(_ seconds: Double) -> Int { Int((seconds * 1000).rounded()) }

    /// Solo, or hosting: step the engine, then tell the table.
    private func hostFrame(timestamp: CFTimeInterval, elapsed: Double) {
        let step = engine.configuration.stepDuration
        var events: [TrackEvent] = []
        var snapshotDue = false
        syncSharedInputDelay()
        adjustSharedDelay(timestamp: timestamp)
        // Each guest's road is read where their screen has them, not where
        // the host's copy lags (`TrackEngine.timeScaleTarget`).
        if let online, online.isAuthoritative {
            let leads = online.pilotLeads(cars: engine.state.cars.count)
            engine.pilotLeads = leads
            // A guest's bolts are judged against the field as they saw it.
            engine.pilotRewind = leads.map {
                TrackEngine.rewindTicks(lead: $0, timeScale: engine.state.timeScale, stepDuration: step)
            }
        }
        // Never start a solo race behind an unfinished track; online, never
        // before every board has its whole track painted (`LoadGate`).
        let holding: Bool
        if engine.state.phase != .countdown || engine.state.tick != 0 {
            holding = false
        } else if let online, online.isAuthoritative {
            holding = !hostLoadGateOpen(online)
        } else {
            holding = !scene.paintReady && (scene.view != nil || paintWait < Self.paintWaitSeconds)
        }
        if holding {
            paintWait += elapsed
        } else {
            // Slow motion: real time buys fewer game seconds, never a
            // different tick (`TrackState.timeScale`).
            accumulator += elapsed * engine.state.timeScale
        }
        var stepped = false
        phaseClock.begin(.sim)
        while accumulator >= step {
            accumulator -= step
            // Guest pads are stamped with the post-increment tick, which is
            // `state.tick + 1` at the start of this step.
            let flownTick = engine.state.tick &+ 1
            let sampleTick = SharedInputDelay.sampleTick(forApplyTick: flownTick, delay: sharedDelayTicks)
            let remote = online?.remoteInputs(forTick: sampleTick) ?? [:]
            var inputs = remote
            inputs[0] = delayedPads()
            engine.step(inputs: inputs)
            experimentalFirePulse = false
            experimentalRopePulse = false
            acknowledger.step(inputs: remote, hostTick: engine.state.tick, delay: sharedDelayTicks)
            online?.noteHostApplyTick(engine.state.tick)
            tick &+= 1
            events += engine.lastEvents
            stepped = true
        }
        phaseClock.end()
        // Snapshots keep their real-time cadence through slow motion; on
        // ticks they would drop to 21 Hz at 70%. Half a frame of
        // slack so 60 Hz frames land every second one.
        if stepped, timestamp - snapshotSentAt >= Double(Self.snapshotEveryTicks) * step - 0.008 {
            snapshotSentAt = timestamp
            snapshotDue = true
        }
        engine.driftFallen(elapsed * TrackEngine.fullClock)
        if fieldRacingOn {
            let began = CACurrentMediaTime()
            repeat {
                let ticks = min(Self.settleSliceTicks, settleBudget)
                events += engine.runToFinish(maxTicks: ticks)
                settleBudget -= ticks
            } while fieldRacingOn && CACurrentMediaTime() - began < Self.settleFrameSeconds
            if timestamp - settleSnapshotAt >= Double(Self.snapshotEveryTicks) * step {
                settleSnapshotAt = timestamp
                snapshotDue = true
            }
        }
        if formPending, raceSettled { settleForm() }
        // Published once a frame, not once a tick: the HUD redraws at the
        // display's rate, not the physics'.
        if let online, online.isAuthoritative, hostPilotCount(online) > 1 {
            let step = engine.configuration.stepDuration
            let simNow = engine.state.realSeconds(stepDuration: step) + accumulator / max(engine.state.timeScale, 0.05)
            fieldSmoothing.insert(engine.state, arrivedAt: simNow)
            let felt = Double(online.pingMilliseconds ?? Int(RoundTripEstimator.bootstrapMilliseconds))
            let remoteTransit = felt / 2 / 1000
            if var shown = fieldSmoothing.shown(at: simNow, transit: remoteTransit) {
                shown.cars[0] = engine.state.cars[0]
                shown.deformation = engine.state.deformation
                shown.rutMap = engine.state.rutMap
                state = shown
            } else {
                state = engine.state
            }
            fieldSmoothing.decay(dt: elapsed)
        } else {
            state = engine.state
        }
        phaseClock.measure(.view) { syncViewState() }
        if !events.isEmpty {
            scene.adriftCars = Set(state.cars.indices.filter { state.cars[$0].adrift != nil })
            scene.present(events)
            announce(events)
            recordScores(events)
        }
        phaseClock.measure(.view) {
            refreshTags()
            refreshHulls()
        }
        pushSceneSnapshot(state)

        guard let online else { return }
        if snapshotDue {
            let snapshot = RaceSnapshot(state, inputTicks: acknowledger.applied)
            // Nil: a keyframe is not due yet and no delta can be based, so this
            // snapshot is skipped rather than flooding the link (race 9, build 150).
            switch snapshotStream.nextWithinBudget(from: snapshot) {
            case .keyframe(let keyframe):
                online.sendSnapshot(keyframe)
            case .delta(let delta):
                online.sendSnapshotDelta(delta)
            case nil:
                break
            }
        }
        flushEvents(events, to: online)
        // Once every pilot is in, nobody flies the dents and wear any more:
        // the field's settle carves at 20x and its deltas were what drowned
        // the link at the flag. The next race starts from a clean track.
        guard !(state.phase == .finished && pilotsIn) else { return }
        if state.deformation.revision != sentRailRevision, timestamp - railsSentAt >= Self.railInterval,
           wearBudget.allows(at: timestamp) {
            let dented = RailSnapshot(state.deformation, since: sentRails, inputTicks: acknowledger.applied)
            let (packet, leftover) = dented.fitting()
            railsSentAt = timestamp
            if leftover {
                sentRails = packet.applied(to: sentRails ?? RailDeformation(sampleCount: packet.sampleCount))
            } else {
                sentRailRevision = state.deformation.revision
                sentRails = state.deformation
            }
            if !packet.isEmpty {
                let reserved = wearBudget.reserve(packet.reservedWireBytes, at: timestamp)
                online.sendRails(packet) { [weak self] bytes in
                    self?.wearBudget.reconcile(reserved: reserved, actual: bytes, at: timestamp)
                }
            }
        }
        if state.rutMap.revision != sentRutRevision, timestamp - rutsSentAt >= Self.rutInterval,
           wearBudget.allows(at: timestamp) {
            let carved = RutSnapshot(state.rutMap, since: sentRuts, inputTicks: acknowledger.applied)
            let (packet, leftover) = carved.fitting()
            rutsSentAt = timestamp
            if leftover {
                sentRuts = packet.applied(to: sentRuts ?? TrackRutMap(sampleCount: packet.sampleCount))
            } else {
                sentRutRevision = state.rutMap.revision
                sentRuts = state.rutMap
            }
            if !packet.isEmpty {
                let reserved = wearBudget.reserve(packet.reservedWireBytes, at: timestamp)
                online.sendRuts(packet) { [weak self] bytes in
                    self?.wearBudget.reconcile(reserved: reserved, actual: bytes, at: timestamp)
                }
            }
        }
    }

    /// Only racing and combat events go on the wire, and those stay
    /// reliable: laps, the flag, wrecks, launches, bolt hits, snaps and
    /// counters. Scrapes, glances, sparks, muzzle flashes and rope flicks
    /// are local VFX -- each phone already has them from its own engine or
    /// from snapshot flags, and guests can flash a new bolt when it appears
    /// in a snapshot. They are never sent.
    private func flushEvents(_ events: [TrackEvent], to online: OnlineMatchCoordinator) {
        let durable = events.filter(\.needsReliability)
        if !durable.isEmpty { online.sendEvents(durable) }
    }

    /// The host's pads as they were `sharedDelayTicks` ago. Solo, right now.
    private func delayedPads() -> PlayerInput {
        guard isOnline else { return pads }
        padHistory.append(pads)
        let keep = Self.maximumSharedDelayTicks + 1
        if padHistory.count > keep { padHistory.removeFirst(padHistory.count - keep) }
        let index = padHistory.count - 1 - sharedDelayTicks
        // The first D ticks have no past sample; fly idle, same as a guest
        // predictor and an empty remote buffer.
        if index < 0 { return PlayerInput.idle(tick: pads.tick) }
        return padHistory[index]
    }

    /// Copy the agreed D onto the session and the guest predictor.
    private func syncSharedInputDelay() {
        guard let online else { return }
        sharedDelayTicks = online.inputDelayTicks
        predictor?.inputDelayTicks = online.inputDelayTicks
        online.meter.noteInputDelay(online.inputDelayTicks)
        let late = online.takeLateInputs()
        if late > 0 { online.meter.noteLateInputs(late) }
    }

    /// Mid-race auto D only: one tick per second, and only when the target
    /// differs by more than the hysteresis. The host decides and tells every
    /// board. A fixed override stays put. Offline never walks D.
    private func adjustSharedDelay(timestamp: CFTimeInterval) {
        guard let online, online.isAuthoritative, isOnline else { return }
        guard SharedInputDelay.Policy.load() == .auto else { return }
        guard timestamp - delayAdjustedAt >= SharedInputDelay.adjustInterval else { return }
        delayAdjustedAt = timestamp
        let link = online.sharedDelayLink
        let target = SharedInputDelay.targetTicks(
            rttMilliseconds: link.milliseconds,
            jitterMilliseconds: link.jitterMilliseconds
        )
        let late = max(online.meter.lateInputsInWindow, online.meter.lastReportedLateInputs)
        let allowDown = !SharedInputDelay.shouldHoldDelay(lateInputs: late)
            && timestamp - delayLastRaisedAt >= SharedInputDelay.stepDownInterval
        guard let next = SharedInputDelay.stepped(
            from: sharedDelayTicks,
            toward: target,
            allowDown: allowDown
        ) else { return }
        if next > sharedDelayTicks { delayLastRaisedAt = timestamp }
        sharedDelayTicks = next
        online.sendInputDelay(next)
        predictor?.inputDelayTicks = next
        online.meter.noteInputDelay(next)
    }

    private var pads: PlayerInput {
        let invert = cachedInvertSteering
        // Preferences only ever shape the pads into something any pilot
        // could have pressed: a turn no harder than full lock, a burn that is
        // on or off. Nothing here reaches the physics, so it is fair online.
        let strength = cachedSteeringStrength
        let effectiveTorque = (invert ? -torque : torque) * max(0.3, min(1.0, strength))
        let clampedTorque = max(-1.0, min(1.0, effectiveTorque))
        // Auto-accelerate: the burn is on unless the pad is held to coast --
        // once the pilot has launched. Until then the pad is the gas, as it
        // is for everyone, and a pilot who never touches it is handed the
        // burn a beat after the green, too late for a graded launch.
        let burning: Bool
        if !cachedAutoThrust || flooded {
            burning = thrust
        } else if autoLaunched {
            burning = !thrust
        } else {
            burning = thrust || (state.phase != .countdown && sinceGreen > Self.autoLaunchSeconds)
        }
        // The beam pad sits under the gas thumb, so holding it burns too:
        // a pilot never has to choose between the gas and the beam (Ian,
        // 2026-10-17). A pad any pilot could press, so still fair online.
        let beamBurn = rope && state.phase == .racing && !flooded
        let fireNow = fire || experimentalFirePulse
        let ropeNow = rope || experimentalRopePulse
        return PlayerInput(
            tick: tick,
            torque: clampedTorque,
            thrust: burning || beamBurn || shiftGas,
            fire: fireNow,
            tractor: false,
            rope: ropeNow,
            gear: playerGear
        )
    }

    func setExperimentalTouchActive(_ active: Bool) {
        experimentalTouchActive = active
        if active && playerGear == 0 {
            playerGear = Gearbox.low
        } else if !active {
            #if !targetEnvironment(macCatalyst)
            playerGear = 0
            #endif
        }
    }

    /// The gas stays on this many ticks past a shift flicked on the gas pad,
    /// so a thumb that leaves the glass to flick again never cuts the burn.
    private static let shiftGasTicks: UInt64 = 30
    @ObservationIgnored private var shiftGasUntil: UInt64 = 0
    /// Only in a race with a lit engine: before the green it would be a jump
    /// start, and a flooded engine counts the pad's own presses.
    private var shiftGas: Bool { tick < shiftGasUntil && state.phase == .racing && !flooded }

    func shiftGear(by delta: Int, onGas: Bool = false) {
        guard delta != 0 else { return }
        if onGas { shiftGasUntil = tick &+ Self.shiftGasTicks }
        let next = Gearbox.shifted(playerGear, by: delta)
        if next != playerGear {
            let configuration = engine.configuration
            let grade = Gearbox.grade(state.player, to: next, terminalSpeed: configuration.terminalSpeed * configuration.power(of: state.player))
            playerGear = next
            scene.shiftCue = (next, grade)
            FeedbackCenter.shared.gearShift(to: next, grade: grade)
        }
    }

    func pulseExperimentalFire() { experimentalFirePulse = true }
    func pulseExperimentalRope() { experimentalRopePulse = true }

    /// A guest: pads out and into its own predicted ship at once, the host's
    /// race in for everything else.
    private func guestFrame(timestamp: CFTimeInterval, elapsed: Double) {
        syncSharedInputDelay()
        let step = engine.configuration.stepDuration
        // Held to a few steps a frame for the first moments after the green:
        // that is when frames run long and a backlog would land in one.
        var replayBudget = OnlineFrameRate.replayBudget(
            at: renderRate,
            base: ShipPredictor.maximumReplayStepsPerFrame,
            secondsSinceGo: (hostState?.phase ?? .countdown) == .countdown ? nil : sinceGreen
        )
        var replayStepsThisFrame = 0
        phaseClock.begin(.receive)
        let waiting = online?.drainPendingSnapshots() ?? []
        // Pending snapshots are in arrival order, and the last to arrive
        // need not carry the newest tick. Reconcile against the newest tick;
        // the rest only feed the interpolation buffer.
        let newestIndex = waiting.indices.max { a, b in
            let ta = waiting[a].snapshot.tick, tb = waiting[b].snapshot.tick
            return ta == tb ? a < b : ta < tb
        }
        if let newestIndex {
            let newest = waiting[newestIndex]
            for index in waiting.indices where index != newestIndex { absorb(waiting[index].snapshot, arrivedAt: waiting[index].arrivedAt) }
            probe("guestFrame.receive") {
                replayStepsThisFrame += receive(newest.snapshot, arrivedAt: newest.arrivedAt, replayBudget: &replayBudget)
            }
        }
        phaseClock.end()
        // Gentler correction on a longer link.
        predictor?.tuneCorrection(roundTripMilliseconds: online?.roundTrip.milliseconds ?? RoundTripEstimator.bootstrapMilliseconds)
        // The ceiling runs on in real time from the newest snapshot's
        // arrival (same clock: CACurrentMediaTime), so the ship no longer
        // waits on each packet to move.
        var pace = GuestStepPacer.Frame(steps: 0, capped: false)
        if ownShipFlying {
            pace = pacer.frame(
                tick: tick,
                elapsed: elapsed,
                clockScale: clockScale,
                now: CACurrentMediaTime(),
                roundTripTicks: roundTripTicks,
                maximumSteps: maximumGuestStepsPerFrame,
                stepDuration: step
            )
            online?.meterOwnShipSteps(pace.steps, capped: pace.capped, backlogSeconds: pacer.accumulator / clockScale, droppedSeconds: pace.dropped / clockScale, atStepLimit: pace.steps >= maximumGuestStepsPerFrame)
        }
        let phase = hostState?.phase ?? .countdown
        var predicted: [TrackEvent] = []
        var stepsThisFrame = 0
        // Finished or wrecked cars are the host's to fly; do not chase cap
        // or spray pads (build 119's end-of-race 28–47 KB/s outbound spike).
        phaseClock.begin(.sim)
        if ownShipFlying {
            heldPads = pads
            while stepsThisFrame < pace.steps {
                tick &+= 1
                stepsThisFrame += 1
                if state.phase != .countdown, heldPads.thrust, !guestGasWasOn, guestLaunchReaction == nil {
                    guestLaunchReaction = sinceGreen
                }
                guestGasWasOn = heldPads.thrust
                // Stamp the sample tick; the predictor flies it at +D so
                // this view matches the host.
                var flown = heldPads.quantized()
                flown.tick = tick
                // A flooded engine burns nothing on the host; the pumps still go
                // out on the wire, but the predicted ship must not fly on them.
                if flooded { flown.thrust = false }
                outgoingPads.append(flown)
                if outgoingPads.count > LinkBudget.inputWindowTicks {
                    outgoingPads.removeFirst(outgoingPads.count - LinkBudget.inputWindowTicks)
                }
                if let events = predictor?.advance(flown, phase: phase) {
                    predicted += events
                }
                experimentalFirePulse = false
                experimentalRopePulse = false
            }
            // Heartbeat at 30 Hz carries the last 200 ms of 120 Hz pads.
            // A fire, rope, gas or gear edge also goes out immediately so a
            // shot is not waiting on the next heartbeat. Torque-only changes
            // wait: they already sit in the window. After a resume or a
            // clock jump the window may be empty or gapped: seed a held
            // pad and sanitize so compact encode cannot refuse the send.
            outgoingPads = GuestInputWindow.prepared(
                outgoingPads,
                held: heldPads,
                tick: tick,
                acknowledgedTick: lastReconciledAck
            )
            let sentButtons = outgoingPads.last?.packedButtons ?? heldPads.quantized().packedButtons
            let edge = lastSentButtons.map { $0 != sentButtons } ?? true
            let flush = inputFlushRequested
            if GuestInputWindow.shouldSend(now: timestamp, lastSentAt: lastInputSentAt, edge: edge, flush: flush) {
                inputFlushRequested = false
                lastInputSentAt = timestamp
                var window = outgoingPads
                if sentLaunchReaction {
                    for i in window.indices { window[i].launchReaction = nil }
                } else if let guestLaunchReaction {
                    window[window.count - 1].launchReaction = guestLaunchReaction
                    sentLaunchReaction = true
                }
                lastInputTick = tick
                lastSentButtons = window.last?.packedButtons
                online?.sendInput(window)
            }
        }
        phaseClock.end()
        if ownShipFlying {
            probe("guestFrame.replay") {
                phaseClock.measure(.replay) {
                    replayStepsThisFrame += self.predictor?.continueReplay(phase: phase, budget: &replayBudget) ?? 0
                }
            }
        }
        if replayStepsThisFrame > 0 {
            online?.meterReplayed(steps: replayStepsThisFrame, inCarryover: predictor?.isReplaying ?? false)
        }
        predictor?.decay(dt: elapsed)
        // The ship hits the rail, fires and casts on this screen the moment
        // it happens here; the host's own word on those is dropped in
        // `receive(_:)`. Laps and the flag stay the host's call.
        let own = predicted.filter(Self.isPredicted)
        if !own.isEmpty {
            scene.present(own)
            announce(own)
        }
        guard let hostState else {
            // The host holds tick zero until we report ready. Keep baking
            // the initial grid in batches while no race snapshots arrive.
            if !scene.paintReady {
                phaseClock.measure(.scene) { scene.render() }
            }
            return
        }
        phaseClock.begin(.smooth)
        smoothing.decay(dt: elapsed)
        smoothing.renderDelay = RaceSmoothing.baseDelay(jitterMilliseconds: online?.roundTrip.jitterMilliseconds ?? 0)
        online?.meterRivalDelay(seconds: smoothing.delay)
        // The snapshot already describes a host that was this stale when it
        // was sent -- extrapolating only from arrival time renders the race
        // a constant one-way trip behind "now". The ping is one raw sample a
        // second, so walk towards it: fed in raw, every ping jump moved
        // every ship on screen.
        let feltPing = Double(online?.pingMilliseconds ?? Int(RoundTripEstimator.bootstrapMilliseconds))
        let targetTransit = feltPing / 2 / 1000
        let slew = Self.transitSlewPerSecond * elapsed
        transit += max(-slew, min(slew, targetTransit - transit))
        var shown = smoothing.shown(at: CACurrentMediaTime(), transit: transit) ?? hostState
        // Dents and wear arrive on their own packets, after the snapshots
        // they belong to.
        shown.deformation = hostState.deformation
        shown.rutMap = hostState.rutMap
        // Our own ship is ours to draw until the flag, on rails with the
        // dents it just made; after it the host's autopilot flies it, like
        // every other finished car.
        if let predictor, ownShipFlying {
            shown.cars[0] = predictor.displayed
            shown.deformation = predictor.deformation
            shown.ropes.removeAll { $0.owner == 0 }
            if let rope = predictor.rope { shown.ropes.append(rope) }
        }
        for (car, fall) in fallen where shown.cars.indices.contains(car) {
            var ship = shown.cars[car]
            ship.adrift = fall.drift
            ship.voidSeconds = fall.seconds
            let dt = elapsed * TrackEngine.fullClock
            ship.position += fall.drift * dt
            ship.heading += ship.spin * dt
            ship.voidSeconds += dt
            shown.cars[car] = ship
            fallen[car] = (fall.drift, ship.voidSeconds)
        }
        state = shown
        phaseClock.end()
        phaseClock.measure(.view) {
            syncViewState()
            refreshTags()
            refreshHulls()
        }
        pushSceneSnapshot(state)
    }

    /// A guest's own ship is predicted until the flag or a wreck; after that
    /// the host's autopilot flies it like every other finished car, and
    /// reconciling against it only fought the autopilot (19 snaps in the
    /// five seconds after a flag, build 79).
    private var ownShipFlying: Bool {
        guard let car = hostState?.cars.first else { return true }
        return car.finishSeconds == nil && !car.wrecked
    }

    /// What a guest's own ship does that its prediction shows first.
    private static func isPredicted(_ event: TrackEvent) -> Bool {
        switch event {
        case .railStrike(car: 0, _, _, _, _), .boltFired(car: 0, _), .ropeCast(car: 0, _, _, _), .ropeSnapped(car: 0, _):
            true
        default:
            false
        }
    }

    /// A snapshot that was not the newest at its frame: drawn from, not
    /// reconciled against.
    private func absorb(_ snapshot: RaceSnapshot, arrivedAt: CFTimeInterval) {
        guard snapshot.carCount == engine.state.cars.count else { return }
        let corrected = snapshot.state(deformation: rails, rutMap: ruts).localized(for: seat)
        smoothing.insert(corrected, arrivedAt: arrivedAt)
        online?.meterSnapshot(at: arrivedAt)
    }

    @discardableResult
    private func receive(_ snapshot: RaceSnapshot, arrivedAt arrived: CFTimeInterval, replayBudget: inout Int) -> Int {
        guard snapshot.carCount == engine.state.cars.count else {
            online?.reportGridMismatch(hostCars: snapshot.carCount, localCars: engine.state.cars.count)
            return 0
        }
        let corrected = snapshot.state(deformation: rails, rutMap: ruts).localized(for: seat)
        smoothing.insert(corrected, arrivedAt: arrived)
        online?.meterSnapshot(at: arrived)
        let note = pacer.noteSnapshot(tick: corrected.tick, arrivedAt: arrived)
        // A snapshot older than the newest landed late (pending snapshots
        // drain in arrival order): reconcile the ship against it, but do
        // not align the clock to a tick the pacer has already passed.
        let staleSnapshot = note == .stale
        let ack = snapshot.inputTick(forCar: seat) ?? 0
        hostState = corrected
        presentDerivedEffects(from: corrected)
        if let lastReconciledHostTick,
           let lastReconciledAck,
           corrected.tick == lastReconciledHostTick,
           ack == lastReconciledAck {
            return 0
        }
        let snapsBefore = predictor?.snapCount ?? 0
        guard ownShipFlying, !staleSnapshot else {
            if !staleSnapshot {
                lastReconciledHostTick = corrected.tick
                lastReconciledAck = ack
            }
            return 0
        }
        // Rewind our ship to the host's word and fly the pads it has not
        // seen yet through again. `inputTicks` is in the host's numbering.
        let replayed = phaseClock.measure(.replay) { predictor?.reconcile(
            authoritative: corrected.cars[0],
            acknowledgedTick: ack,
            phase: corrected.phase,
            rails: rails,
            railsTick: railsTick,
            ruts: ruts,
            rutsTick: rutsTick,
            field: corrected,
            replayBudget: &replayBudget
        ) ?? 0 }
        lastReconciledHostTick = corrected.tick
        lastReconciledAck = ack
        if let predictor {
            online?.meterCorrected(by: predictor.lastCorrection, snapped: predictor.snapCount > snapsBefore)
            #if DEBUG
            online?.recordGuestIngressSnapshot(
                authoritativeTick: corrected.tick,
                guestTick: tick,
                at: OnlineMatchCoordinator.now,
                correction: predictor.lastCorrection
            )
            #endif
            // Use the live clock, not a mid-replay cursor: a cursor a few
            // ticks past ack is always more than slack behind desired, so
            // target jumped to cap and the step/send loop never ran.
            let predicted = max(tick, predictor.tick)
            // No longer one tick under the cap: the pacer's ceiling runs on
            // from here, and that tick was flown again after every snapshot.
            let live = GuestStepPacer.aligned(
                predicted: predicted,
                authoritative: corrected.tick,
                roundTripTicks: roundTripTicks
            )
            if !predictor.isReplaying {
                self.predictor?.alignClock(to: live)
            }
            let jump = live > tick ? live - tick : tick - live
            tick = live
            outgoingPads.removeAll { $0.tick > live }
            if jump > 1 { inputFlushRequested = true }
        }
        return replayed
    }

    /// Cheap local VFX from snapshot state. Rail contact already heats
    /// under the hull in the scene; stun and damage already spit sparks
    /// from car flags; ropes and bolts are drawn from the snapshot.
    /// A newly appeared remote bolt gets a muzzle flash so a guest can
    /// see the shot leave, not just the projectile. Other cosmetics
    /// (scrapes, glances, kicker rings, missed-rope flicks) stay off
    /// the wire and are dropped here.
    private func presentDerivedEffects(from state: TrackState) {
        defer { lastSeenBolts = state.bolts }
        guard hasSeenBoltSnapshot else {
            hasSeenBoltSnapshot = true
            return
        }
        let previous = Dictionary(grouping: lastSeenBolts, by: \.owner)
        var flashes: [TrackEvent] = []
        for (owner, bolts) in Dictionary(grouping: state.bolts, by: \.owner) where owner != 0 {
            let grew = bolts.count - (previous[owner]?.count ?? 0)
            guard grew > 0 else { continue }
            for bolt in bolts.suffix(grew) {
                flashes.append(.boltFired(car: bolt.owner, position: bolt.position))
            }
        }
        if !flashes.isEmpty { scene.present(flashes) }
    }

    private func receive(_ events: [TrackEvent]) {
        var local = events.localized(for: seat)
        if predictor != nil {
            // Our own strikes, shots and casts already showed when the
            // prediction made them; the host's, a round trip later, would
            // show them twice.
            local.removeAll(where: Self.isPredicted)
        }
        guard !local.isEmpty else { return }
        for case let .carWrecked(car, position, velocity, _) in local
        where engine.configuration.openEdges && TrackEngine.pastEdge(
            position,
            track: engine.track,
            forkBranch: engine.state.cars.indices.contains(car) ? engine.state.cars[car].forkBranch : 0
        ) {
            fallen[car] = (velocity, 0)
        }
        scene.adriftCars = Set(fallen.keys)
        scene.present(local)
        announce(local)
        recordScores(local)
    }

    private func recordScores(_ events: [TrackEvent]) {
        var submissions = scores.consume(events, trackID: tuning.trackID, fieldSize: state.cars.count)
        // A match-only circuit has no Game Center lap board and its ID
        // may already belong to a different local best on this device.
        if tuning.sharedCourse != nil {
            submissions.removeAll { $0 != .raceWon }
        }
        // Persist the lap before showing the local best.
        GameCenter.shared.record(submissions)
        checkForPersonalBest(submissions)
    }

    private func receive(_ wire: RailSnapshot) {
        guard wire.revision > rails.revision, wire.sampleCount == rails.left.count else { return }
        rails = wire.applied(to: rails)
        railsTick = wire.inputTick(forCar: seat) ?? 0
        hostState?.deformation = rails
    }

    private func receive(_ wire: RutSnapshot) {
        guard wire.revision > ruts.revision, wire.sampleCount == ruts.sampleCount else { return }
        ruts = wire.applied(to: ruts)
        rutsTick = wire.inputTick(forCar: seat) ?? 0
        hostState?.rutMap = ruts
    }

    private func announce(_ events: [TrackEvent]) {
        for event in events {
            // Only a kicker's throw reports no angle: light the kicker up.
            if case let .railStrike(_, position, _, angle, _) = event, angle == 0 {
                scene.flashKicker(at: position)
            }
            switch event {
            case let .railStrike(car, position, severity, angle, _) where car == 0:
                FeedbackCenter.shared.railHit(severity: severity, angle: angle, positionX: scene.pan(at: position))
            case let .shipContact(first, second, position, severity) where first == 0 || second == 0:
                FeedbackCenter.shared.shipContact(severity: severity, positionX: scene.pan(at: position))
            // Reuse the hull-on-hull voice: a bolt landing on the pilot is a
            // hard knock, a rope either way a light one.
            case let .boltHit(car, target, position) where car == 0 || target == 0:
                FeedbackCenter.shared.shipContact(severity: target == 0 ? 1 : 0.65, positionX: scene.pan(at: position))
            case let .ropeCast(car, target, from, _):
                var hitsPlayer = car == 0
                if case .car(let t) = target, t == 0 { hitsPlayer = true }
                if hitsPlayer, target != nil {
                    FeedbackCenter.shared.shipContact(severity: 0.3, positionX: scene.pan(at: from))
                }
            case let .lapCompleted(car, lap, _) where car == 0:
                if state.lapsToWin > 1, lap == state.lapsToWin - 1, state.player.finishSeconds == nil {
                    // Two rising notes and a banner: one more lap.
                    SpatialAudioCenter.shared.play(frequency: 880, duration: 0.14, positionX: 0)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                        SpatialAudioCenter.shared.play(frequency: 1175, duration: 0.3, positionX: 0)
                    }
                    FeedbackCenter.shared.startLight(go: false)
                    showingFinalLap = true
                    finalLapShown = 0
                } else {
                    FeedbackCenter.shared.tap()
                }
            case let .launch(car, grade, reaction) where car == 0:
                launchCall = grade
                launchReaction = reaction
                launchShown = 0
                switch grade {
                case .perfect:
                    SpatialAudioCenter.shared.play(frequency: 1760, duration: 0.22, positionX: 0)
                    FeedbackCenter.shared.startLight(go: true)
                case .good:
                    SpatialAudioCenter.shared.play(frequency: 1175, duration: 0.14, positionX: 0)
                    FeedbackCenter.shared.tap()
                case .late:
                    SpatialAudioCenter.shared.play(frequency: 660, duration: 0.12, positionX: 0)
                case .jumped:
                    SpatialAudioCenter.shared.play(frequency: 220, duration: 0.35, positionX: 0)
                    FeedbackCenter.shared.startLight(go: false)
                    flooded = true
                    pumpsLeft = engine.configuration.relightPumps
                    floodGas = true
                }
            case let .countered(car, holder, zap, from, _) where car == 0 || holder == 0:
                FeedbackCenter.shared.shipContact(severity: zap || holder == 0 ? 0.9 : 0.5, positionX: scene.pan(at: from))
                if zap, holder == 0 {
                    // Zapped down our own beam: flooded, as a jump start is.
                    SpatialAudioCenter.shared.play(frequency: 220, duration: 0.35, positionX: 0)
                    launchCall = .jumped
                    launchShown = 0
                    flooded = true
                    pumpsLeft = engine.configuration.relightPumps
                    floodGas = true
                } else if car == 0 {
                    SpatialAudioCenter.shared.play(frequency: zap ? 1320 : 990, duration: 0.14, positionX: 0)
                }
            case .relit(0):
                flooded = false
                launchCall = nil
                SpatialAudioCenter.shared.play(frequency: 440, duration: 0.18, positionX: 0)
                FeedbackCenter.shared.startLight(go: true)
            case let .raceFinished(place):
                let wrecked = events.contains { if case .carWrecked(0, _, _, _) = $0 { return true }; return false }
                // Where the pilot finishes sets where they qualify next time.
                // A wreck's place is not known until the field has raced on.
                if state.cars.count > 1 {
                    if wrecked, online == nil || online?.isAuthoritative == true {
                        formPending = true
                    } else {
                        PilotFormStore.shared.record(place: place, field: state.cars.count)
                    }
                    Self.finishedThisLaunch = true
                }
                SoundBank.shared.stopEverything()
                if place == 1, !wrecked {
                    FeedbackCenter.shared.win()
                } else {
                    FeedbackCenter.shared.lose()
                }
            default:
                break
            }
        }
    }

    /// Records a wrecked pilot's form at the place they settled to -- or,
    /// leaving before the field is in, where they stand now.
    private func settleForm() {
        guard formPending else { return }
        formPending = false
        PilotFormStore.shared.record(place: state.place(of: 0), field: state.cars.count)
    }

    /// Whether the pilot has finished a race against a field since launch.
    private static var finishedThisLaunch = false

    private static func engine(
        for tuning: TrackTuningSnapshot,
        pilots: Int,
        online: Bool = false,
        grid: [Int]? = nil,
        startHold: Double = 0,
        damage: [Double]? = nil
    ) -> TrackEngine {
        var engine = TrackEngine(
            track: tuning.track, configuration: tuning.configuration, laps: tuning.racedLaps,
            pilots: pilots, grid: grid, startHold: startHold, damage: damage
        )
        // Solo, the pilot's weapon mounts are where their shots really start.
        if !online, let build = HullBuildStore.shared.equipped {
            engine.fit(0, gun: build.side(of: .gun), lasso: build.side(of: .lasso))
        }
        return engine
    }

    /// Who starts where. Online it comes from the host's table, which every
    /// board at the table holds, so a guest seats the very grid its host
    /// flies. Solo it is the pilot's own series, or on round one their form
    /// over their last few races; a pilot with no races yet starts mid-pack.
    /// Until they have finished a race since launch, though, round one drops
    /// them in a random slot, so the first grid of a sitting is never a
    /// foregone pole.
    private static func grid(for tuning: TrackTuningSnapshot, online: OnlineMatchCoordinator?, series: GrandPrix?) -> [Int] {
        let field = TrackEngine.field(for: tuning.configuration)
        if let online {
            return StartingGrid.order(field: field, pilots: online.seating.count, series: online.series)
        }
        if !finishedThisLaunch, series?.lastRace == nil {
            return StartingGrid.order(field: field, pilotSlot: Int.random(in: 0 ..< field))
        }
        return StartingGrid.order(field: field, pilots: 1, series: series, form: PilotFormStore.shared.form.rating ?? 0.5)
    }

    /// Pushes draw positions into SpriteKit. Host/solo advance ships by the
    /// time since the last fixed tick so motion looks smooth at ProMotion;
    /// guests already ease between snapshots in `RaceSmoothing`.
    private func probe(_ location: String, _ body: () -> Void) {
        let started = CACurrentMediaTime()
        body()
        let duration = CACurrentMediaTime() - started
        // Time suspended in the background is not this call running long.
        if callCrossedInactivity { return }
        if FrameHitch.shouldLog(duration: duration) {
            online?.note(FrameHitch.message(
                milliseconds: Int((duration * 1000).rounded()),
                location: location
            ))
        }
    }

    private func pushSceneSnapshot(_ state: TrackState) {
        probe("pushSceneSnapshot") {
            phaseClock.measure(.scene) {
                // Guest: the own ship is drawn the unflown part of a step
                // ahead, like the host's ships; drawing only, never fed back.
                scene.snapshot = isGuest
                    ? Self.advanceOwnShipForDisplay(state, lead: ownShipFlying ? pacer.accumulator : 0)
                    : Self.advanceForDisplay(state, lead: accumulator)
            }
        }
    }

    private static func advanceOwnShipForDisplay(_ state: TrackState, lead: Double) -> TrackState {
        guard lead > 0, let car = state.cars.first, !car.wrecked, car.finishSeconds == nil else { return state }
        var shown = state
        shown.cars[0].position += car.velocity * lead
        return shown
    }

    private static func advanceForDisplay(_ state: TrackState, lead: Double) -> TrackState {
        guard lead > 0 else { return state }
        var shown = state
        for index in shown.cars.indices where !shown.cars[index].wrecked && shown.cars[index].finishSeconds == nil {
            shown.cars[index].position += shown.cars[index].velocity * lead
        }
        for index in shown.bolts.indices {
            shown.bolts[index].position += shown.bolts[index].velocity * lead
        }
        return shown
    }

    #if DEBUG
    private func recordDebugFPS(_ timestamp: CFTimeInterval) {
        debugFrameTimes.append(timestamp)
        let window = 0.5
        while let first = debugFrameTimes.first, timestamp - first > window {
            debugFrameTimes.removeFirst()
        }
        guard debugFrameTimes.count >= 2,
              let first = debugFrameTimes.first,
              let last = debugFrameTimes.last
        else { return }
        let span = last - first
        guard span > 0 else { return }
        debugFPS = Int((Double(debugFrameTimes.count - 1) / span).rounded())
    }
    #endif

    /// Checks lap submissions for a new personal best and updates state.
    private func checkForPersonalBest(_ submissions: [LeaderboardSubmission]) {
        for submission in submissions {
            if case let .lap(_, hundredths) = submission {
                if PersonalBestStore.shared.record(hundredths: hundredths, forTrack: tuning.trackID) {
                    isNewPersonalBest = true
                    newPersonalBestHundredths = hundredths
                    newPersonalBestSeconds = Double(hundredths) / 100.0
                }
            }
        }
    }
}

/// A hull's wear going into a race and coming out of the pit stop: what the
/// pilot sees as "+25% REPAIRED" and the bar filling during the lights.
struct HullRepair: Equatable {
    /// Wear (0...1) the hull carried in, and the wear it started with.
    let before: Double
    let after: Double
    /// Hull restored, as a share of a full hull.
    var restored: Double { before - after }

    init?(carried: [Double]?, cars: [CarState], seat: Int) {
        guard let carried, carried.indices.contains(seat), cars.indices.contains(seat) else { return nil }
        let before = min(1, max(0, carried[seat]))
        let after = cars[seat].damage
        guard before - after >= 0.005 else { return nil }
        self.before = before
        self.after = after
    }
}
