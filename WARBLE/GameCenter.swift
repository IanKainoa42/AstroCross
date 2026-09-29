import GameKit
import Observation
import UIKit
import WARBLECore
import os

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
            Task { @MainActor in
                guard let self else { return }
                if let viewController {
                    self.logger.info("Auth: showing sign-in")
                    OnlineMatchCoordinator.shared.log("AUTH: SIGN-IN SHEET SHOWN")
                    self.present(viewController)
                } else if GKLocalPlayer.local.isAuthenticated {
                    self.signedIn()
                } else if let error {
                    self.logger.error("Auth failed: \(error.localizedDescription, privacy: .public)")
                    OnlineMatchCoordinator.shared.log("AUTH FAILED: \(OnlineMatchCoordinator.shared.describe(error))")
                    self.status = .failed(message: "Game Center unavailable · \(error.localizedDescription)")
                    OnlineMatchCoordinator.shared.signInEnded(reason: .authFailed(detail: error.localizedDescription))
                } else {
                    self.logger.info("Auth: signed out")
                    OnlineMatchCoordinator.shared.log("AUTH: SIGNED OUT")
                    self.status = .signedOut
                    OnlineMatchCoordinator.shared.signInEnded(reason: .notSignedIn)
                }
            }
        }
    }

    private(set) var isRaceActive = false
    private var queuedSubmissions: [LeaderboardSubmission] = []
    private var pendingWinsSync = false

    func setRaceActive(_ active: Bool) {
        isRaceActive = active
        if !active {
            flushQueuedSubmissions()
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
                submit(hundredths, to: leaderboardID)
            case .raceWon:
                submit(wins, to: Leaderboards.winsID)
            }
        }
    }

    private func signedIn() {
        let name = GKLocalPlayer.local.displayName
        logger.info("Signed in: \(name, privacy: .private)")
        status = .signedIn(playerName: name)
        // Wins earned while signed out land on the board now, but never mid-race.
        if wins > 0 {
            if isRaceActive {
                pendingWinsSync = true
            } else {
                submit(wins, to: Leaderboards.winsID)
            }
        }
        OnlineMatchCoordinator.shared.signedIn()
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
    func openLeaderboard(forTrack trackID: String) {
        guard GKLocalPlayer.local.isAuthenticated else {
            authenticate()
            return
        }
        let leaderboardID = Leaderboards.bestLapID(trackID: trackID)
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
                if isRaceActive {
                    queuedSubmissions.append(.lap(leaderboardID: leaderboardID, hundredths: hundredths))
                } else {
                    submit(hundredths, to: leaderboardID)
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

    /// Fire and forget: a failed submit is logged, never surfaced mid-race.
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
