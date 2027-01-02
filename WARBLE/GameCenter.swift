import GameKit
import Observation
import UIKit
import WARBLECore
import os

/// One Game Center lap submit still in flight. The token lets every waiter
/// retire that attempt without clearing a newer one that replaced it.
private struct LapFlight: Sendable {
    let token: UUID
    let task: Task<Int?, Never>
}

/// Game Center sign-in, score submission and the leaderboards screen.
/// The app's only `authenticateHandler` lives here; online racing hears
/// about sign-in through `OnlineMatchCoordinator.signedIn()`.
@MainActor
@Observable
final class GameCenter: NSObject, GKGameCenterControllerDelegate {
    static let shared = GameCenter()

    enum Status: Equatable {
        case signedOut
        case authenticating
        case signedIn(playerName: String)
        case failed(message: String)

        var label: String {
            switch self {
            case .signedOut: "GAME CENTER OFFLINE"
            case .authenticating: "GAME CENTER · SIGNING IN"
            case let .signedIn(name): "GAME CENTER · \(name.uppercased())"
            // A GameKit error can contain opaque Apple or account-specific
            // details. This label is always part of the garage, so it needs
            // to tell a new player what they can do next rather than expose
            // a diagnostic as the app's first impression.
            case .failed: "GAME CENTER UNAVAILABLE · SOLO RACING IS READY"
            }
        }
    }

    private(set) var status: Status = .signedOut
    var isSignedIn: Bool {
        if case .signedIn = status { return true }
        return false
    }

    private static let winsKey = "astrocross.wins.count"
    private let logger = Logger(subsystem: "com.ianrichardson.ASTRORACER", category: "GameCenter")

    /// Races won on this device, all time. Counted signed in or not.
    private(set) var wins = UserDefaults.standard.integer(forKey: GameCenter.winsKey)

    /// Game Center calls the handler again whenever the app returns to the
    /// foreground, so this never resets state it did not just learn.
    func authenticate() {
        guard !GKLocalPlayer.local.isAuthenticated else {
            signedIn()
            return
        }
        status = .authenticating
        OnlineMatchCoordinator.shared.log("AUTH: ASKING GAME CENTER")
        GKLocalPlayer.local.authenticateHandler = { [weak self] viewController, error in
            // Nothing read or logged here: mid-race this runs on the main
            // thread between frames, so it only hands the result over.
            Task { @MainActor in
                self?.handleAuth(AuthEvent(viewController: viewController, error: error))
            }
        }
    }

    /// What the sign-in handler was called with.
    struct AuthEvent {
        var viewController: UIViewController?
        var error: Error?
    }

    /// Game Center can re-call the handler at any moment. During a race the
    /// newest call is held, with no GameKit property read, no log line and
    /// no state change, and handled a moment after the race ends.
    private var deferredAuth = DeferredWhileRacing<AuthEvent>()

    private func handleAuth(_ event: AuthEvent) {
        guard let event = deferredAuth.offer(event, raceActive: isRaceActive) else { return }
        if let viewController = event.viewController {
            logger.info("Auth: showing sign-in")
            OnlineMatchCoordinator.shared.log("AUTH: SIGN-IN SHEET SHOWN")
            present(viewController)
        } else if GKLocalPlayer.local.isAuthenticated {
            signedIn()
        } else if let error = event.error {
            logger.error("Auth failed: \(error.localizedDescription, privacy: .public)")
            OnlineMatchCoordinator.shared.log("AUTH FAILED: \(OnlineMatchCoordinator.shared.describe(error))")
            status = .failed(message: "Game Center unavailable · \(error.localizedDescription)")
            signInChange.noteSignedOut()
            OnlineMatchCoordinator.shared.signInEnded(reason: .authFailed(detail: error.localizedDescription))
        } else {
            logger.info("Auth: signed out")
            OnlineMatchCoordinator.shared.log("AUTH: SIGNED OUT")
            signInChange.noteSignedOut()
            status = .signedOut
            OnlineMatchCoordinator.shared.signInEnded(reason: .notSignedIn)
        }
    }

    /// The sign-in that arrived mid-race, taken up a second after the flag
    /// so the results card does not stutter under it.
    private func handleDeferredAuth() {
        guard let held = deferredAuth.takePending() else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, !self.isRaceActive else {
                // Another race began: hold it again.
                if let self { _ = self.deferredAuth.offer(held.event, raceActive: true) }
                return
            }
            OnlineMatchCoordinator.shared.log("AUTH: \(held.count) SIGN-IN CALL(S) HELD DURING RACE")
            self.handleAuth(held.event)
        }
    }

    private(set) var isRaceActive = false
    /// Who the last sign-in was for, so a repeat call for the same player
    /// does not reload the invitees and rematch opponents again.
    private var signInChange = SignInChange()
    private var queuedSubmissions: [LeaderboardSubmission] = []
    private var pendingWinsSync = false
    /// Best hundredths Game Center has accepted this launch, per board.
    /// Keeps a second send of the same lap from writing it back into the outbox.
    private var acceptedLaps: [String: Int] = [:]
    private var inFlightLaps: [String: LapFlight] = [:]

    func setRaceActive(_ active: Bool) {
        isRaceActive = active
        if !active {
            flushQueuedSubmissions()
            handleDeferredAuth()
        }
    }

    private func flushQueuedSubmissions() {
        if pendingWinsSync, wins > 0 {
            pendingWinsSync = false
            submit(wins, to: Leaderboards.winsID)
        }
        let pending = queuedSubmissions
        queuedSubmissions.removeAll()
        for submission in pending {
            switch submission {
            case let .lap(leaderboardID, hundredths):
                sendLapWithoutWaiting(leaderboardID: leaderboardID, hundredths: hundredths)
            case .raceWon:
                submit(wins, to: Leaderboards.winsID)
            }
        }
        // A lap staged on an earlier launch never entered this race's queue.
        flushPendingLaps()
    }

    private func flushPendingLaps() {
        for lap in PendingLapOutbox.shared.pending {
            sendLapWithoutWaiting(leaderboardID: lap.leaderboardID, hundredths: lap.hundredths)
        }
    }

    private func signedIn() {
        // Reached from a tap too: mid-race it waits like the handler's calls.
        if isRaceActive {
            _ = deferredAuth.offer(AuthEvent(viewController: nil, error: nil), raceActive: true)
            return
        }
        let name = GKLocalPlayer.local.displayName
        logger.info("Signed in: \(name, privacy: .private)")
        status = .signedIn(playerName: name)
        // Wins earned while signed out land on the board now, but never mid-race.
        // Laps still owed — a force-quit on the results card, or a submit Game
        // Center refused — ride the same rule.
        if wins > 0 {
            if isRaceActive {
                pendingWinsSync = true
            } else {
                submit(wins, to: Leaderboards.winsID)
            }
        }
        if !isRaceActive {
            flushPendingLaps()
        }
        let changed = signInChange.noteSignedIn(playerID: GKLocalPlayer.local.gamePlayerID)
        // A pilot waiting to start a match still needs the full sign-in.
        if changed || OnlineMatchCoordinator.shared.hasPendingMatchmaking {
            OnlineMatchCoordinator.shared.signedIn()
        } else {
            OnlineMatchCoordinator.shared.log("AUTH: STILL SIGNED IN AS \(name) · NO RELOAD")
        }
    }

    /// Leaderboards when signed in; otherwise the tap asks Game Center to sign in.
    func openLeaderboards() {
        guard GKLocalPlayer.local.isAuthenticated else {
            authenticate()
            return
        }
        let controller = GKGameCenterViewController(state: .leaderboards)
        controller.gameCenterDelegate = self
        present(controller)
    }

    /// Opens the leaderboard for a specific track, preferring friends scope.
    /// Falls back to global if friends scope isn't available.
    /// A lap still owed for this board is sent first. The board stays closed
    /// when that submit does not land — the list would be the one from before
    /// the lap the results card just announced.
    func openLeaderboard(forTrack trackID: String) {
        guard GKLocalPlayer.local.isAuthenticated else {
            authenticate()
            return
        }
        let leaderboardID = Leaderboards.bestLapID(trackID: trackID)
        guard let owed = PendingLapOutbox.shared.owedHundredths(leaderboardID: leaderboardID) else {
            presentTrackLeaderboard(leaderboardID)
            return
        }
        Task { @MainActor in
            guard let accepted = await self.sendLap(leaderboardID: leaderboardID, hundredths: owed),
                  PendingLapOutbox.mayOfferBoard(announcedHundredths: owed, acceptedHundredths: accepted) else {
                self.logger.error("Not opening \(leaderboardID, privacy: .public): the lap is not on the board yet")
                return
            }
            self.presentTrackLeaderboard(leaderboardID)
        }
    }

    private func presentTrackLeaderboard(_ leaderboardID: String) {
        let controller = GKGameCenterViewController(
            leaderboardID: leaderboardID,
            playerScope: .friendsOnly,
            timeScope: .allTime
        )
        controller.gameCenterDelegate = self
        logger.info("Opening leaderboard \(leaderboardID, privacy: .public) with friends scope")
        present(controller)
    }

    nonisolated func gameCenterViewControllerDidFinish(_ gameCenterViewController: GKGameCenterViewController) {
        MainActor.assumeIsolated {
            gameCenterViewController.dismiss(animated: true)
        }
    }

    // MARK: - Scores

    func record(_ submissions: [LeaderboardSubmission]) {
        for submission in submissions {
            switch submission {
            case let .lap(leaderboardID, hundredths):
                // On disk before the race view can go away. Game Center itself
                // waits until the race is over, so a lap crossing does not
                // do network work while the ship is still flying.
                PendingLapOutbox.shared.remember(leaderboardID: leaderboardID, hundredths: hundredths)
                if isRaceActive {
                    queuedSubmissions.append(.lap(leaderboardID: leaderboardID, hundredths: hundredths))
                } else {
                    sendLapWithoutWaiting(leaderboardID: leaderboardID, hundredths: hundredths)
                }
            case .raceWon:
                wins += 1
                UserDefaults.standard.set(wins, forKey: Self.winsKey)
                if isRaceActive {
                    queuedSubmissions.append(.raceWon)
                } else {
                    submit(wins, to: Leaderboards.winsID)
                }
            }
        }
    }

    /// Sends the announced lap while the results card is up. The race view is
    /// still active then (`stop` runs from `onDisappear`), so this is the one
    /// Game Center call that happens before the queue flushes. Returns the
    /// hundredths Game Center accepted, or nil when the lap is still owed.
    func submitAnnouncedLap(trackID: String, hundredths: Int) async -> Int? {
        let leaderboardID = Leaderboards.bestLapID(trackID: trackID)
        return await sendLap(leaderboardID: leaderboardID, hundredths: hundredths)
    }

    /// Fire and forget for the win count: a failed submit is logged.
    /// Laps do not use this — a failed lap stays in `PendingLapOutbox`.
    private func submit(_ score: Int, to leaderboardID: String) {
        guard GKLocalPlayer.local.isAuthenticated else { return }
        let logger = logger
        Task {
            do {
                try await GKLeaderboard.submitScore(score, context: 0, player: GKLocalPlayer.local, leaderboardIDs: [leaderboardID])
                logger.info("Submitted \(score) to \(leaderboardID, privacy: .public)")
            } catch {
                logger.error("Submit \(score) to \(leaderboardID, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func sendLapWithoutWaiting(leaderboardID: String, hundredths: Int) {
        Task { @MainActor in
            _ = await self.sendLap(leaderboardID: leaderboardID, hundredths: hundredths)
        }
    }

    /// Sends the fastest lap still owed for this board. Nil means it is still owed.
    private func sendLap(leaderboardID: String, hundredths: Int) async -> Int? {
        if PendingLapOutbox.shared.owedHundredths(leaderboardID: leaderboardID) == nil,
           let accepted = acceptedLaps[leaderboardID], accepted <= hundredths {
            return accepted
        }
        PendingLapOutbox.shared.remember(leaderboardID: leaderboardID, hundredths: hundredths)
        return await drainLap(leaderboardID: leaderboardID)
    }

    private func drainLap(leaderboardID: String) async -> Int? {
        if let existing = inFlightLaps[leaderboardID] {
            return await finish(existing, leaderboardID: leaderboardID)
        }
        guard let score = PendingLapOutbox.shared.owedHundredths(leaderboardID: leaderboardID) else {
            return acceptedLaps[leaderboardID]
        }
        let flight = LapFlight(token: UUID(), task: Task { @MainActor [weak self] in
            guard let self else { return nil }
            return await self.performLapSubmit(leaderboardID: leaderboardID, score: score)
        })
        inFlightLaps[leaderboardID] = flight
        return await finish(flight, leaderboardID: leaderboardID)
    }

    /// Waits out one attempt. Any waiter may retire it, so a results-card
    /// task ending early cannot leave the lap stuck in flight.
    private func finish(_ flight: LapFlight, leaderboardID: String) async -> Int? {
        let accepted = await flight.task.value
        if inFlightLaps[leaderboardID]?.token == flight.token {
            inFlightLaps[leaderboardID] = nil
        }
        guard let accepted else { return nil }
        dropQueuedLaps(leaderboardID: leaderboardID, coveredBy: accepted)
        if let stillOwed = PendingLapOutbox.shared.owedHundredths(leaderboardID: leaderboardID), stillOwed < accepted {
            return await drainLap(leaderboardID: leaderboardID)
        }
        return accepted
    }

    private func performLapSubmit(leaderboardID: String, score: Int) async -> Int? {
        guard GKLocalPlayer.local.isAuthenticated else {
            logger.info("Holding lap \(score) for \(leaderboardID, privacy: .public) until Game Center sign-in")
            return nil
        }
        do {
            try await GKLeaderboard.submitScore(score, context: 0, player: GKLocalPlayer.local, leaderboardIDs: [leaderboardID])
            PendingLapOutbox.shared.didSubmit(leaderboardID: leaderboardID, hundredths: score)
            // Recorded before this task's result is delivered, so a second
            // send sees the lap as landed and does not stage it again.
            let prior = acceptedLaps[leaderboardID] ?? score
            acceptedLaps[leaderboardID] = min(prior, score)
            logger.info("Submitted \(score) to \(leaderboardID, privacy: .public)")
            return score
        } catch {
            // Leave the outbox entry. The next sign-in, or the next time the
            // race view goes away, sends this lap again.
            logger.error("Submit \(score) to \(leaderboardID, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private func dropQueuedLaps(leaderboardID: String, coveredBy hundredths: Int) {
        queuedSubmissions.removeAll { submission in
            guard case let .lap(id, queued) = submission else { return false }
            return id == leaderboardID && queued >= hundredths
        }
    }

    @discardableResult
    func present(_ controller: UIViewController) -> Bool {
        guard let presenter = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?.rootViewController else {
            logger.error("No key window to present \(String(describing: type(of: controller)), privacy: .public)")
            status = .failed(message: "Couldn't open Game Center")
            OnlineMatchCoordinator.shared.log("NO KEY WINDOW TO PRESENT GAME CENTER")
            return false
        }
        var top = presenter
        while let presented = top.presentedViewController { top = presented }
        top.present(controller, animated: true)
        return true
    }
}
