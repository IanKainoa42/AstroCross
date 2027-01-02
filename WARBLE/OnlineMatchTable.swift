@preconcurrency import GameKit
import UIKit
import WARBLECore

extension OnlineMatchCoordinator {
    // MARK: - Seating

    func configure(_ match: GKMatch) {
        if !MatchDoor.shouldConfigure(
            players: match.players.count,
            expected: Int(match.expectedPlayerCount),
            holdingForPlayers: MatchDoor.isHoldingForPlayers(
                role: role,
                outstandingInvites: inviteRoster.isAnyoneComing
            )
        ) {
            note("MATCH FOUND EMPTY · BACK TO THE LOBBY")
            match.disconnect()
            status = .failed(reason: .emptyMatchFound)
            return
        }
        if let stale = self.match, stale !== match { disconnectTransport() }
        self.match = match
        resetTable()
        lifecycle.beginConfiguration()
        match.delegate = self
        status = .matching
        sayHello()
        updateLinkSession(opponent: match.players.map(\.displayName).joined(separator: ", "))
        note("TABLE: [\(match.players.map(\.displayName).joined(separator: ", "))] · EXPECTING \(match.expectedPlayerCount) · \(role)")
        beginDoorWatch()
        tryStartAsHost()
    }

    func resetTable() {
        hostID = nil
        hostTuning = .defaults
        selectedCourse = nil
        displayCeilings = [:]
        belowRateNoted = false
        racedTracks = []
        readyPeers = []
        seating = [:]
        mismatchedPeers = []
        unreadablePeers = []
        inputBuffers = [:]
        droppedCars = []
        hulls = [:]
        hullParts = [:]
        pendingEvents = []
        pendingRails = []
        pendingRuts = []
        liveness.reset()
        stalledPeers = []
        for pending in pendingDisconnects.values { pending.cancel() }
        pendingDisconnects = [:]
        snapshotGate.reset()
        eventGate.reset()
        resetWirePipeline()
        lobbyTask?.cancel()
        lobbyTask = nil
        stage = .none
        lobby = OnlineLobby(race: 1)
        series = GrandPrix(rounds: 1, cars: 1)
        race = 0
        localVote = nil
        isMatchReady = false
        isAuthoritative = false
        localCar = 0
        sendFailureNoted = false
        sendFailureCount = 0
        sendFailureLoggedAt = nil
        arrivals = []
        lateSeats = [:]
        toldJoinsNextRace = false
    }

    /// Holds the table open while somebody might still turn up, and says how
    /// long is left. Three different waits, deliberately not one number:
    ///
    /// - a pilot has connected → seat the grid after `seatWithWhoIsHere`
    ///   rather than waiting on someone who may never answer;
    /// - an invite is out → hold the seat for `inviteWait` (minutes), so a
    ///   friend who picks their phone up later still lands on this grid
    ///   without being asked again;
    /// - plain automatch with nobody coming → give up at `connect`.
    /// Apple's picker never says who it asked, so there are no tickets to
    /// count — but GameKit still reports a seat it expects to fill. That is
    /// enough to hold the table: an invite sent through the picker must not
    /// die on the plain-automatch clock the way it did for Ian, forty-five
    /// seconds after he sent it.
    /// GameKit often reports `expectedPlayerCount == 0` on an invite table
    /// until the first peer attaches. The roster, not that count, is what
    /// keeps the door open.
    private var isHoldingSeatsForInvitees: Bool {
        role == .inviter && (inviteRoster.isAnyoneComing || (match?.expectedPlayerCount ?? 0) > 0)
    }

    func beginDoorWatch() {
        doorTask?.cancel()
        waitingSince = waitingSince ?? Self.now
        let matchIdentifier = match.map(ObjectIdentifier.init)
        doorTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.match.map(ObjectIdentifier.init) == matchIdentifier,
                      self.lifecycle.phase == .configuring else { return }
                let now = Self.now
                let waited = Int(now - (self.waitingSince ?? now))
                let peersHere = !(self.match?.players.isEmpty ?? true)

                if peersHere {
                    // Said again every second: GameKit drops a message that
                    // lands before the peer's delegate is up.
                    self.sayHello()
                    self.doorSecondsRemaining = nil
                    if waited >= OnlineTimeouts.seatWithWhoIsHereSeconds {
                        self.note("SEATING WITH WHO IS HERE AFTER \(waited)s")
                        self.tryStartAsHost(seatingWithWhoIsHere: true)
                        return
                    }
                } else if self.inviteRoster.isAnyoneComing || self.isHoldingSeatsForInvitees {
                    let left = self.inviteRoster.secondsUntilDoorCloses(at: now)
                        ?? max(0, OnlineTimeouts.inviteWaitSeconds - waited)
                    self.doorSecondsRemaining = left
                    if left == 0 {
                        self.note("INVITE WINDOW CLOSED AFTER \(OnlineTimeouts.inviteWaitSeconds)s")
                        for ticket in self.inviteRoster.waiting {
                            self.inviteRoster.answer(id: ticket.id, with: .noAnswer)
                        }
                        let asked = self.inviteRoster.tickets.map(\.name).joined(separator: ", ")
                        let names = asked.isEmpty ? "The pilot you invited" : asked
                        let roster = self.inviteRoster
                        self.leaveMatch()
                        self.inviteRoster = roster
                        self.status = .failed(reason: .inviteWindowClosed(names: names))
                        return
                    }
                } else {
                    self.doorSecondsRemaining = nil
                    // A rematch invite can sit on `[] · EXPECTING 0` while
                    // tickets stay pending and no peer ever attaches.
                    let invitesExhausted = self.inviteRoster.tickets.allSatisfy { !$0.state.isWaiting }
                    if waited >= OnlineTimeouts.connectSeconds,
                       !self.isHoldingSeatsForInvitees || invitesExhausted {
                        self.note("CONNECT TIMED OUT AFTER \(waited)s")
                        self.leaveMatch()
                        self.status = .failed(reason: .connectTimeout)
                        return
                    }
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// An accepted invite connects in seconds. One that has not after
    /// `acceptedConnectSeconds` never will — a VPN, or Game Center holding a
    /// dead match — and both phones used to sit on JOINING for minutes
    /// with nothing said (10-03). Say who we are waiting on, then fail with
    /// what fixed it.
    func watchAcceptedConnect(to name: String) {
        acceptedConnectTask?.cancel()
        let generation = matchmakingGeneration
        let since = Self.now
        inviteNotice = .connecting(name: name)
        acceptedConnectTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, generation == self.matchmakingGeneration,
                      case .matching = self.status else { return }
                if !(self.match?.players.isEmpty ?? true) {
                    if self.inviteNotice == .connecting(name: name) {
                        self.inviteNotice = self.role == .invitee ? .joining(hostName: name) : .pilotJoining(name: name)
                    }
                    return
                }
                let waited = Int(Self.now - since)
                if waited >= OnlineTimeouts.acceptedConnectSeconds {
                    self.note("ACCEPTED BUT \(name) NEVER CONNECTED AFTER \(waited)s")
                    self.leaveMatch()
                    self.status = .failed(reason: .acceptedNeverConnected(name: name))
                    return
                }
            }
        }
    }

    /// Once every seat that will fill has filled, the host seats the grid:
    /// itself in car zero, guests behind it by player ID, bots in the rest.
    func tryStartAsHost(seatingWithWhoIsHere: Bool = false) {
        guard let match, lifecycle.phase == .configuring else { return }
        // `absentCount` is only the pilots who will not be coming. Someone
        // who simply has not answered keeps their seat, so the grid waits —
        // unless a pilot is already here and has waited long enough.
        guard seatingWithWhoIsHere || match.expectedPlayerCount <= inviteRoster.absentCount else {
            if let summary = inviteRoster.waitingSummary(at: Self.now) { note(summary) }
            return
        }
        // A pilot on another build never takes a seat.
        let peerIDs = match.players.map(\.gamePlayerID).filter { !mismatchedPeers.contains($0) }
        guard !peerIDs.isEmpty else {
            note("WAITING FOR A PILOT TO CONNECT")
            return
        }
        let localID = GKLocalPlayer.local.gamePlayerID
        guard OnlineSeating.localHosts(localID: localID, peerIDs: peerIDs, role: role) else {
            note("WAITING FOR HOST TO SEAT THE GRID")
            return
        }
        seating = OnlineSeating.plan(hostID: localID, peerIDs: peerIDs)
        hostID = localID
        hostTuning = OnlineSeating.raceTuning(preferredTuning, pilots: seating.count, matchRate: agreedFrameRate)
        isAuthoritative = true
        startConfiguredMatch()
    }

    private func startConfiguredMatch() {
        guard lifecycle.phase == .configuring, let car = seating[GKLocalPlayer.local.gamePlayerID] else { return }
        handshakeTask?.cancel()
        doorTask?.cancel()
        doorTask = nil
        doorSecondsRemaining = nil
        waitingSince = nil
        localCar = car
        if lastHost?.id == hostID { lastHost = nil }
        note("SEATED IN CAR \(car) · \(isAuthoritative ? "HOST" : "GUEST") · \(seating.count) PILOTS · \(hostTuning.trackID.uppercased())")
        lifecycle.beginMatch()
        snapshotGate.reset()
        eventGate.reset()
        isMatchReady = allPeersReady
        status = isMatchReady ? .connected : .matching
        sendHandshake()
        beginHandshake()
        beginHeartbeat()
        if isMatchReady, isAuthoritative { openLobby() }
    }

    /// The table is on once every seat still flying has shaken hands --
    /// checked on each hello back, and again whenever a seat goes to a bot,
    /// since that can leave nobody left to wait for.
    private func startIfEveryoneReady() {
        guard allPeersReady else { return }
        if !isMatchReady {
            isMatchReady = true
            if isAuthoritative { openLobby() }
        }
        if status != .connected, droppedCars.isEmpty { status = .connected }
    }

    private var allPeersReady: Bool {
        guard match != nil, lifecycle.phase == .active else { return false }
        // A seat that has dropped or was turned away is a bot: nobody waits on it.
        let flying = seating.filter { !droppedCars.contains($0.value) }
        return OnlineSeating.allPeersReady(seating: flying, localID: GKLocalPlayer.local.gamePlayerID, readyPeers: readyPeers)
    }

    /// GameKit drops a message sent before the peer's delegate is installed,
    /// so `.ready` goes out every second until everyone has answered.
    private func beginHandshake() {
        handshakeTask?.cancel()
        let matchIdentifier = match.map(ObjectIdentifier.init)
        handshakeTask = Task { @MainActor [weak self] in
            var elapsed = 0
            while !Task.isCancelled {
                guard let self, self.match.map(ObjectIdentifier.init) == matchIdentifier else { return }
                if self.allPeersReady { return }
                if elapsed >= Self.handshakeTimeoutSeconds {
                    self.note("HANDSHAKE TIMED OUT")
                    self.leaveMatch()
                    self.status = .failed(reason: .handshakeTimeout)
                    return
                }
                self.sendHandshake()
                try? await Task.sleep(for: .seconds(1))
                elapsed += 1
            }
        }
    }

    private func sendHandshake() {
        if isAuthoritative, !seating.isEmpty {
            send(.seating(plan: seating, tuning: hostTuning), mode: .reliable)
        }
        send(.ready, mode: .reliable)
        announceHull()
    }

    /// Tell the table which hull this board flies. Sent with the handshake
    /// once seated, and again whenever the hangar changes the pick, so a
    /// hull bought between races shows on every phone for the next one.
    func announceHull() {
        guard match != nil, let car = seating[GKLocalPlayer.local.gamePlayerID] else { return }
        let hull = PilotProfileStore.shared.flownHull(allowedBy: HullEntitlements.shared)
        let parts = HullBuildStore.shared.equipped?.parts ?? []
        hulls[car] = hull
        hullParts[car] = parts
        send(.profile(seat: car, hull: hull, parts: parts), mode: .reliable)
    }

    /// The hull a car on the host's grid is drawn as, on every board.
    func hull(forCar car: Int) -> Hull {
        guard car >= 0 else { return .default }
        return Hull.grid(cars: max(seating.count, car + 1), pilots: hulls)[car]
    }

    private func beginHeartbeat() {
        heartbeatTask?.cancel()
        let localID = GKLocalPlayer.local.gamePlayerID
        liveness.begin(peers: seating.keys.filter { $0 != localID }, at: Self.now)
        heartbeatTask = Task { @MainActor [weak self] in
            var lastBeat = Self.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled, self.match != nil else { return }
                let beat = Self.now
                let gap = beat - lastBeat
                lastBeat = beat
                self.sendPing()
                if gap > Self.localStallSeconds {
                    // This board was the one not running: its own gap is not
                    // the peers' silence, and their packets from that gap are
                    // still queued behind this wake-up. Re-seed the clock
                    // instead of calling them gone.
                    self.note("LOCAL STALL \(String(format: "%.1f", gap))s · SILENCE CLOCK RESET")
                    self.liveness.begin(peers: self.seating.keys.filter { $0 != GKLocalPlayer.local.gamePlayerID }, at: beat)
                } else {
                    self.checkPeerLiveness()
                }
                self.chaseLateSeats()
            }
        }
    }

    private func checkPeerLiveness() {
        guard isMatchReady, lifecycle.acceptsGameplayData else { return }
        let localID = GKLocalPlayer.local.gamePlayerID
        // A guest only needs the host; the host needs everyone.
        let watched = isAuthoritative
            ? seating.keys.filter { $0 != localID && !droppedCars.contains(seating[$0] ?? -1) }
            : [hostID].compactMap { $0 }
        for id in liveness.check(peers: watched, at: Self.now) {
            // GameKit's own player list is the truth about who is on the
            // link. A pilot it still lists is sitting right there — quiet,
            // maybe stalled, but not gone. Handing their car to a bot and
            // telling everyone they left is the worse of the two mistakes.
            guard match?.players.contains(where: { $0.gamePlayerID == id }) != true else {
                if stalledPeers.insert(id).inserted {
                    note("LINK STALLED: NOTHING FROM \(nameOf(id)) IN \(Int(Self.peerSilenceSeconds))s · STILL CONNECTED")
                }
                continue
            }
            note("SILENT LINK: \(nameOf(id)) GONE FROM THE MATCH")
            pilotLeft(id, name: nameOf(id))
        }
    }

    func nameOf(_ playerID: String) -> String {
        match?.players.first { $0.gamePlayerID == playerID }?.displayName ?? "PILOT"
    }

    /// Every board's build, said to everyone the moment it joins a table.
    /// Quiet: a hello that fails to send is said again next second, and must
    /// never end the table.
    private func sayHello() {
        sendQuietly(.hello, mode: .reliable)
        sendQuietly(.display(maxFrameRate: DisplayCapability.ceiling), mode: .reliable)
    }

    /// The match rate for the pilots seated now: the lowest ceiling among this
    /// board and every other seated pilot (a board not heard from counts as
    /// 60, never a guess at 120). 120 when every board can, 60 when one can't.
    var agreedFrameRate: Int {
        let localID = GKLocalPlayer.local.gamePlayerID
        let peers = seating.keys.filter { $0 != localID && !droppedCars.contains(seating[$0] ?? -1) }
        let peerCeilings = peers.map { displayCeilings[$0] ?? OnlineFrameRate.defaultValue }
        return OnlineFrameRate.agreed(ceilings: [DisplayCapability.ceiling] + peerCeilings)
    }

    /// One log line at GO: the agreed rate and every board's ceiling, so a
    /// guest stuck below it (or a board that dragged everyone down) is named.
    private func noteAgreedFrameRate() {
        let localID = GKLocalPlayer.local.gamePlayerID
        let boards = seating.keys.filter { $0 != localID && !droppedCars.contains(seating[$0] ?? -1) }.sorted()
            .map { "\(nameOf($0)) \(displayCeilings[$0].map(String.init) ?? "?")" }
        note("FPS: MATCH RATE \(hostTuning.onlineFrameRate) · HOST \(DisplayCapability.ceiling)"
            + (boards.isEmpty ? "" : " · " + boards.joined(separator: " · ")))
    }

    /// A race window that ran far under the agreed rate: said once, with the
    /// display's own maximum, because the "asked" line only says what was
    /// requested.
    func noteIfBelowAgreedRate(_ report: LinkMeter.Report) {
        guard !belowRateNoted, report.seconds > 0, stage == .racing else { return }
        let fps = Double(report.frames) / report.seconds
        let agreed = hostTuning.onlineFrameRate
        // Judged against what this display was asked for: a 100 Hz iPad
        // draws 100 for an agreed 60, and is only slow below that.
        let asked = renderRateAsked ?? agreed
        guard OnlineFrameRate.isBelowRate(measured: fps, asked: asked) else { return }
        belowRateNoted = true
        let askedNote = asked == agreed ? "" : " · ASKED \(asked)"
        note("FPS: DRAWING \(Int(fps.rounded())) AGAINST \(agreed) AGREED\(askedNote) · THIS DEVICE MAX \(DisplayCapability.maximumFramesPerSecond)"
            + (ProcessInfo.processInfo.isLowPowerModeEnabled ? " · LOW POWER" : ""))
    }

    /// A pilot on another build can't race this table. They are never
    /// seated, a seat they already hold goes to a bot, and every board --
    /// each hears the other build for itself -- says who needs the update.
    /// Only a host on another build ends the table for this phone.
    private func turnAway(_ playerID: String, version: UInt16) {
        guard mismatchedPeers.insert(playerID).inserted else { return }
        let name = nameOf(playerID)
        let local = WireEnvelope.currentVersion
        note("WIRE MISMATCH: \(name) ON WIRE \(version), WE ARE \(local) · NOT SEATED")
        if version > local {
            AppUpdateChecker.shared.noteRemoteWireVersion(version)
        }
        inviteNotice = .wireMismatch(name: name, theyNeedUpdate: version < local)
        readyPeers.remove(playerID)
        let failure = ConnectionFailureReason.wireMismatch(peerName: name, peerVersion: version, localVersion: local)
        let anyoneElse = match?.players.contains { !mismatchedPeers.contains($0.gamePlayerID) } ?? false
        switch lifecycle.phase {
        case .configuring:
            // The pilot who asked us is the one who would seat us.
            guard playerID == inviterID || (!anyoneElse && !inviteRoster.isAnyoneComing) else {
                tryStartAsHost()
                return
            }
            leaveMatch()
            status = .failed(reason: failure)
        case .active:
            if playerID == hostID {
                heartbeatTask?.cancel()
                lifecycle.finish()
                disconnectTransport()
                status = .failed(reason: failure)
                return
            }
            guard let car = seating[playerID], car != 0, droppedCars.insert(car).inserted else { return }
            inputBuffers[car] = nil
            if isAuthoritative, droppedCars.count >= seating.count - 1 {
                status = .failed(reason: failure)
            }
            startIfEveryoneReady()
        default:
            break
        }
    }

    /// Host gone: the guest's race is over. Guest gone: their car is a bot.
    private func pilotLeft(_ playerID: String, name: String) {
        guard lifecycle.acceptsGameplayData else { return }
        readyPeers.remove(playerID)
        if !isAuthoritative {
            guard playerID == hostID else {
                // A fellow guest: their car is the host's bot now. Said here
                // too, so the whole table knows, and not waited on.
                guard let car = seating[playerID], droppedCars.insert(car).inserted else { return }
                note("\(name) DROPPED · CAR \(car) TO A BOT")
                inviteNotice = .pilotDropped(name: name)
                startIfEveryoneReady()
                return
            }
            note("HOST \(name) LEFT")
            heartbeatTask?.cancel()
            terminateLink(.hostLeft(name: name))
            return
        }
        arrivals.remove(playerID)
        lateSeats[playerID] = nil
        guard let car = seating[playerID], car != 0, !droppedCars.contains(car) else { return }
        droppedCars.insert(car)
        inputBuffers[car] = nil
        if lobby.votes.removeValue(forKey: playerID) != nil, stage == .lobby {
            send(.lobby(lobby), mode: .reliable)
        }
        inviteNotice = .pilotDropped(name: name)
        note("\(name) DROPPED · CAR \(car) TO A BOT")
        if droppedCars.count >= seating.count - 1 {
            // Nobody left to race: end the table rather than leave the host
            // in a lobby or race on their own.
            note("EVERYONE LEFT · MATCH OVER")
            terminateLink(.everyoneLeft)
            return
        }
        startIfEveryoneReady()
    }

    // MARK: - Lobby

    /// The host opens the vote: once every pilot has shaken hands, and again
    /// after each race.
    /// `finishingOrder` is the race just run, host car indices, for the
    /// points table; nil before the first race.
    func openLobby(recording finishingOrder: [Int]? = nil, cars: [CarState]? = nil) {
        guard isAuthoritative, lifecycle.acceptsGameplayData, stage != .lobby else { return }
        selectedCourse = nil
        // Late arrivals should never be sent the last race's custom track.
        hostTuning = OnlineSeating.raceTuning(preferredTuning, pilots: seating.count, matchRate: agreedFrameRate)
        let onLink = Set(match?.players.map(\.gamePlayerID) ?? [])
        for id in arrivals.sorted() where onLink.contains(id) { seatLate(id, name: nameOf(id)) }
        arrivals = []
        if race == 0 { series = freshSeries() }
        if let finishingOrder, stage == .racing { series.record(finishingOrder, cars: cars) }
        lobby = OnlineLobby(race: race + 1, series: series)
        lobby.preview(preferredTuning, course: nil)
        localVote = nil
        stage = .lobby
        note("LOBBY OPEN · VOTING FOR RACE \(lobby.race)" + (series.isComplete ? " · SERIES OVER" : " · ROUND \(series.nextRound)/\(series.rounds)"))
        send(.lobby(lobby), mode: .reliable)
        beginLobbyClock()
    }

    /// Once a second: count down, say the vote to the table (which also
    /// covers a guest that missed the last one), and go at zero.
    private func beginLobbyClock() {
        lobbyTask?.cancel()
        let matchIdentifier = match.map(ObjectIdentifier.init)
        let votingFor = lobby.race
        lobbyTask = Task { @MainActor [weak self] in
            var elapsed = 0
            var allVotedAt: Int?
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled, self.match.map(ObjectIdentifier.init) == matchIdentifier,
                      self.stage == .lobby, self.lobby.race == votingFor else { return }
                elapsed += 1
                if allVotedAt == nil, OnlineLobby.everyoneVoted(votes: self.lobby.votes, pilots: self.seatedPilotIDs) {
                    allVotedAt = elapsed
                }
                self.lobby.secondsLeft = OnlineLobby.secondsLeft(elapsed: elapsed, allVotedAt: allVotedAt)
                if self.lobby.secondsLeft == 0 {
                    // A stalled pilot holds the vote open: GO would start a
                    // race they cannot join. It goes when their link is back.
                    if self.holdLobbyForStalledLink() {
                        self.send(.lobby(self.lobby), mode: .reliable)
                        continue
                    }
                    self.startRace()
                    return
                }
                self.send(.lobby(self.lobby), mode: .reliable)
            }
        }
    }

    // MARK: - Late arrivals

    /// Host only: a pilot came onto a table whose grid is already set — a
    /// newcomer someone added, or a pilot who left and was pulled back in.
    /// In the vote they are seated now; mid-race, at the next vote, so no
    /// grid changes under a race being flown.
    private func admit(_ playerID: String, name: String) {
        guard isAuthoritative, lifecycle.phase == .active, !mismatchedPeers.contains(playerID) else { return }
        if let car = seating[playerID], !droppedCars.contains(car) { return }
        guard stage == .lobby else {
            if arrivals.insert(playerID).inserted {
                note("\(name) ARRIVED MID-RACE · SEATED AT THE NEXT VOTE")
                inviteNotice = .pilotSeatedLate(name: name, nextRace: true)
            }
            return
        }
        guard seatLate(playerID, name: name) else { return }
        lobby.series = series
        send(.lobby(lobby), mode: .reliable)
        // A fresh count, so the newcomer has the whole vote to shake hands
        // and pick a track rather than landing with two seconds left.
        beginLobbyClock()
    }

    /// Puts a late pilot in a car and tells the table. Their old car if they
    /// had one; the series table grows when the field does.
    @discardableResult
    private func seatLate(_ playerID: String, name: String) -> Bool {
        guard let plan = OnlineSeating.lateSeat(for: playerID, seating: seating, dropped: droppedCars),
              let car = plan[playerID] else {
            note("TABLE FULL · \(name) NOT SEATED")
            inviteNotice = .tableFull(name: name)
            return false
        }
        let returning = seating[playerID] == car
        seating = plan
        droppedCars.remove(car)
        readyPeers.remove(playerID)
        inputBuffers[car] = nil
        if !returning { hulls[car] = nil; hullParts[car] = nil }
        liveness.heard(playerID, at: Self.now)
        lateSeats[playerID] = Self.now
        let cars = OnlineSeating.raceTuning(preferredTuning, pilots: seating.count).rivalCount + 1
        if series.cars < cars { series.cars = cars }
        note("\(name) \(returning ? "BACK" : "SEATED LATE") IN CAR \(car) · \(seatedPilotIDs.count) PILOTS")
        inviteNotice = returning ? .pilotBack(name: name) : .pilotSeatedLate(name: name, nextRace: false)
        if status == .failed(reason: .everyoneLeft) { status = .connected }
        send(.seating(plan: seating, tuning: hostTuning), mode: .reliable)
        return true
    }

    /// Once a second on the host: say the seating again to anyone seated
    /// late who has not shaken hands (GameKit drops what lands before their
    /// delegate is up), and hand the car to a bot if they never do. Never
    /// the handshake timeout — that one ends the whole table.
    private func chaseLateSeats() {
        guard isAuthoritative, !lateSeats.isEmpty else { return }
        let now = Self.now
        var chasing = false
        for (id, since) in lateSeats {
            guard !readyPeers.contains(id), let car = seating[id], !droppedCars.contains(car) else {
                lateSeats[id] = nil
                continue
            }
            if now - since >= TimeInterval(Self.handshakeTimeoutSeconds) {
                lateSeats[id] = nil
                droppedCars.insert(car)
                let name = nameOf(id)
                note("\(name) NEVER SHOOK HANDS · CAR \(car) TO A BOT")
                inviteNotice = .lateJoinFailed(name: name)
                continue
            }
            chasing = true
        }
        if chasing { send(.seating(plan: seating, tuning: hostTuning), mode: .reliable) }
    }

    /// Pilots still at the table.
    private var seatedPilotIDs: [String] {
        seating.filter { !droppedCars.contains($0.value) }.map(\.key)
    }

    func chooseCourse(_ course: OnlineCourse?) {
        guard isAuthoritative, stage == .lobby, lifecycle.acceptsGameplayData else { return }
        selectedCourse = course
        // Preload the layout on the same reliable plan that seats late joiners.
        // GO repeats the final setup so an early start needs no preview.
        hostTuning = raceSetup(course: course, fallback: preferredTuning.trackID)
        send(.seating(plan: seating, tuning: hostTuning), mode: .reliable)
        lobby.preview(preferredTuning, course: course)
        lobby.votes = [:]
        localVote = nil
        lobby.secondsLeft = OnlineLobby.waitSeconds
        send(.lobby(lobby), mode: .reliable)
        beginLobbyClock()
    }

    func vote(for trackID: String) {
        guard lobby.courseName == nil else { return }
        guard stage == .lobby, lifecycle.acceptsGameplayData, TrackCatalog.racesOnline(trackID) else { return }
        localVote = trackID
        if isAuthoritative {
            lobby.votes[GKLocalPlayer.local.gamePlayerID] = trackID
            send(.lobby(lobby), mode: .reliable)
        } else {
            send(.vote(trackID: trackID), mode: .reliable)
        }
    }

    /// The host changed the field or the race count in the lobby before a
    /// series' first race: the table it shows is rebuilt to match. Mid-series
    /// the lobby locks both, since points are kept per car.
    func reformatUnstartedSeries(from old: TrackTuningSnapshot) {
        guard isAuthoritative, stage == .lobby, series.roundsDone == 0,
              old.races != preferredTuning.races || old.rivalCount != preferredTuning.rivalCount else { return }
        series = freshSeries()
        lobby.series = series
        send(.lobby(lobby), mode: .reliable)
    }

    /// Whether the lobby may change the field size and race count now.
    var formatIsOpen: Bool { series.roundsDone == 0 || series.isComplete }

    /// The series the host's garage asks for, on the grid the host will fly.
    private func freshSeries() -> GrandPrix {
        let grid = OnlineSeating.raceTuning(preferredTuning, pilots: seating.count)
        return GrandPrix(rounds: preferredTuning.races, cars: grid.rivalCount + 1)
    }

    private func raceSetup(course: OnlineCourse?, fallback: @autoclosure () -> String) -> TrackTuningSnapshot {
        var setup = preferredTuning
        setup.sharedCourse = course
        setup.trackID = course?.blueprint.id ?? fallback()
        return OnlineSeating.raceTuning(setup, pilots: seating.count, matchRate: agreedFrameRate)
    }

    /// Seated pilots, still flying, whose link is stalled.
    var stalledSeatedPeers: [String] {
        let seated = Set(seatedPilotIDs)
        return stalledPeers.filter { seated.contains($0) }.sorted()
    }

    /// True while the vote must wait on a stalled link. Said once per hold.
    private func holdLobbyForStalledLink() -> Bool {
        let stalled = stalledSeatedPeers
        guard !OnlineLinkHold.lobbyMayStart(stalledSeatedPeers: stalled.count) else {
            lobbyHoldNoted = false
            return false
        }
        if !lobbyHoldNoted {
            lobbyHoldNoted = true
            let names = stalled.map { nameOf($0).uppercased() }.joined(separator: ", ")
            note("LOBBY HELD: LINK TO " + names + " STALLED · NO GO UNTIL IT IS BACK")
        }
        return true
    }

    /// The host ends the vote: the winning track, the host's own laps and
    /// field, to every board.
    func startRace() {
        guard isAuthoritative, stage == .lobby, lifecycle.acceptsGameplayData else { return }
        guard !holdLobbyForStalledLink() else { return }
        lobbyTask?.cancel()
        lobbyTask = nil
        // A finished series stays on the lobby to be read; the next go
        // starts a new one.
        if series.isComplete {
            let last = series.lastRace
            series = freshSeries()
            series.previousRace = last
        }
        hostTuning = raceSetup(course: selectedCourse,
                               fallback: lobby.winner(raced: racedTracks, roll: Int.random(in: 0 ..< 1_000_000)))
        noteAgreedFrameRate()
        racedTracks.append(hostTuning.trackID)
        // Sized for the slowest guest at the table, not whoever answered first.
        let link = sharedDelayLink
        let delay = SharedInputDelay.resolvedTicks(
            policy: SharedInputDelay.Policy.load(),
            rttMilliseconds: link.milliseconds,
            jitterMilliseconds: link.jitterMilliseconds
        )
        inputDelayTicks = delay
        lateInputCount = 0
        hostApplyTick = 0
        let delayMs = SharedInputDelay.milliseconds(forTicks: delay)
        note("GO · RACE \(lobby.race) · \(hostTuning.trackID.uppercased()) · \(lobby.votes.count) VOTES · SHARED \(delay)T \(delayMs)MS")
        send(.go(race: lobby.race, tuning: hostTuning, series: series, inputDelayTicks: delay), mode: .reliable)
        beginRace(lobby.race)
    }

    func sendInputDelay(_ ticks: Int) {
        guard isAuthoritative, stage == .racing, lifecycle.acceptsGameplayData else { return }
        inputDelayTicks = ticks
        let delayMs = SharedInputDelay.milliseconds(forTicks: ticks)
        note("SHARED \(ticks)T \(delayMs)MS")
        send(.inputDelay(ticks: ticks), mode: .reliable)
    }

    private func beginRace(_ number: Int) {
        race = number
        belowRateNoted = false
        inputBuffers = [:]
        snapshotGate.reset()
        eventGate.reset()
        pendingAuthoritativeSnapshots.reset()
        roundTrip.reset()
        peerLatency.reset()
        resetGuestIngress()
        resetWirePipeline()
        pendingEvents = []
        pendingRails = []
        pendingRuts = []
        // The last race's session is gone; the next one hooks itself on start.
        onSnapshot = nil
        onEvents = nil
        onRails = nil
        onRuts = nil
        onKeyframeAck = nil
        localVote = nil
        meter = LinkMeter()
        sendFailureNoted = false
        sendFailureCount = 0
        sendFailureLoggedAt = nil
        loadedPeers = []
        raceBeganAt = Self.now
        stage = .racing
    }

    /// Guest: this board's track is painted; the host may start the lights.
    func sendLoaded() {
        guard lifecycle.acceptsGameplayData, stage == .racing, !isAuthoritative else { return }
        send(.loaded(race: race), mode: .reliable)
    }

    /// Host: every seated, still-flying pilot but this board, the ones the
    /// lights wait on. A pilot who drops leaves the set, so nobody waits on
    /// a bot.
    var pilotsToLoad: Set<String> {
        let localID = GKLocalPlayer.local.gamePlayerID
        return Set(seatedPilotIDs.filter { $0 != localID })
    }

    // MARK: - Sending

    func sendInput(_ inputs: [PlayerInput]) {
        guard lifecycle.acceptsGameplayData, stage == .racing, !isAuthoritative, !inputs.isEmpty else { return }
        sendQuietly(.input(seat: localCar, race: race, values: inputs), mode: .unreliable)
    }

    func sendSnapshot(_ snapshot: RaceSnapshot) {
        guard lifecycle.acceptsGameplayData, stage == .racing, isAuthoritative else { return }
        var snapshot = snapshot
        snapshot.race = race
        sendQuietly(.snapshot(snapshot), mode: .unreliable)
    }

    func sendSnapshotDelta(_ delta: SnapshotDelta) {
        guard lifecycle.acceptsGameplayData, stage == .racing, isAuthoritative else { return }
        var delta = delta
        delta.race = race
        sendQuietly(.snapshotDelta(delta), mode: .unreliable)
    }

    func sendSnapshotAck(_ tick: UInt64) {
        guard lifecycle.acceptsGameplayData, stage == .racing, !isAuthoritative else { return }
        sendQuietly(.snapshotAck(tick: tick), mode: .unreliable)
    }

    func sendEvents(_ events: [TrackEvent]) {
        guard lifecycle.acceptsGameplayData, stage == .racing, isAuthoritative else { return }
        send(.events(events), mode: .reliable)
    }

    /// Both return the bytes put on the wire, for the host's `WearBudget`.
    func sendRails(_ rails: RailSnapshot, onSpent: (@MainActor (Int) -> Void)? = nil) {
        guard lifecycle.acceptsGameplayData, stage == .racing, isAuthoritative else {
            onSpent?(0)
            return
        }
        send(.rails(rails), mode: .reliable, onSpent: onSpent)
    }

    func sendRuts(_ ruts: RutSnapshot, onSpent: (@MainActor (Int) -> Void)? = nil) {
        guard lifecycle.acceptsGameplayData, stage == .racing, isAuthoritative else {
            onSpent?(0)
            return
        }
        send(.ruts(ruts), mode: .reliable, onSpent: onSpent)
    }

    private func sendPing() {
        let sentAt = DispatchTime.now().uptimeNanoseconds
        pendingPing = sentAt
        lastPingSentAt = sentAt
        sendQuietly(.ping(nanoseconds: sentAt), to: nil, mode: .unreliable)
    }

    private func resetWirePipeline() {
        Task {
            await wireIngress.reset()
            await wireEgress.reset()
        }
    }

    /// Reliable sends carry real state, so a throw ends in a visible status.
    private func send(
        _ payload: WirePayload,
        mode: GKMatch.SendDataMode,
        onSpent: (@MainActor (Int) -> Void)? = nil
    ) {
        guard let match, !match.players.isEmpty else {
            onSpent?(0)
            return
        }
        sequence &+= 1
        let envelope = WireEnvelope(sequence: sequence, payload: payload)
        Task {
            let outcome = await wireEgress.encodeEnvelope(envelope)
            await MainActor.run { [weak self] in
                guard let self, self.match === match else { return }
                let bytes = self.deliverReliable(outcome, mode: mode)
                onSpent?(bytes)
            }
        }
    }

    /// Unreliable traffic: noted once, never fatal. Silence detection is what
    /// decides a link is gone.
    private func sendQuietly(_ payload: WirePayload, to playerID: String? = nil, mode: GKMatch.SendDataMode) {
        guard match != nil else { return }
        sequence &+= 1
        let wireSequence = sequence
        if case .snapshot(let snapshot) = payload {
            Task {
                let outcome = await wireEgress.encodeUnreliableSnapshot(sequence: wireSequence, snapshot: snapshot)
                await MainActor.run { [weak self] in
                    self?.deliverUnreliableSnapshot(outcome, to: playerID, mode: mode)
                }
            }
        } else {
            let envelope = WireEnvelope(sequence: wireSequence, payload: payload)
            Task {
                let outcome = await wireEgress.encodeEnvelope(envelope)
                await MainActor.run { [weak self] in
                    self?.deliverQuiet(outcome, to: playerID, mode: mode)
                }
            }
        }
    }

    @discardableResult
    private func deliverReliable(_ outcome: WireEncodeOutcome, mode: GKMatch.SendDataMode) -> Int {
        meter.recordEncode(milliseconds: outcome.encodeMilliseconds)
        guard let match, !match.players.isEmpty else { return 0 }
        guard let product = outcome.product, case .envelope(let data) = product else {
            let detail = outcome.error ?? "encode"
            note("SEND FAILED: \(detail)")
            status = .failed(reason: .sendFailed(detail: detail))
            return 0
        }
        do {
            try match.sendData(toAllPlayers: data, with: mode)
            meter.sent(bytes: data.count, reliable: mode == .reliable)
            return data.count
        } catch {
            note("SEND FAILED: \(describe(error))")
            status = .failed(reason: .sendFailed(detail: describe(error)))
            return 0
        }
    }

    private func deliverQuiet(_ outcome: WireEncodeOutcome, to playerID: String?, mode: GKMatch.SendDataMode) {
        meter.recordEncode(milliseconds: outcome.encodeMilliseconds)
        guard let match else { return }
        guard let product = outcome.product, case .envelope(let data) = product else {
            noteUnreliableSendFailure(outcome.error ?? "encode")
            return
        }
        do {
            if let playerID {
                guard let player = match.players.first(where: { $0.gamePlayerID == playerID }) else { return }
                try match.send(data, to: [player], dataMode: mode)
            } else {
                guard !match.players.isEmpty else { return }
                try match.sendData(toAllPlayers: data, with: mode)
            }
            meter.sent(bytes: data.count, reliable: mode == .reliable)
            if var packet = outcome.snapshotAccounting {
                packet.wireBytes = data.count
                meter.recordSnapshotSent(packet)
            }
            noteUnreliableSendRecovered()
        } catch {
            noteUnreliableSendFailure(describe(error))
        }
    }

    private func deliverUnreliableSnapshot(_ outcome: WireEncodeOutcome, to playerID: String?, mode: GKMatch.SendDataMode) {
        meter.recordEncode(milliseconds: outcome.encodeMilliseconds)
        guard let match else { return }
        guard let product = outcome.product, case .unreliableSnapshot(let encoded) = product else {
            noteUnreliableSendFailure(outcome.error ?? "encode")
            return
        }
        guard encoded.fitsUnreliable else {
            meter.recordSnapshotDropped()
            note("SNAPSHOT DROPPED \(encoded.data.count)B · TRIM \(encoded.trim.rawValue)")
            return
        }
        let data = encoded.data
        meter.recordSnapshotOutbound(bytes: data.count, trimmed: encoded.trim != .full)
        do {
            if let playerID {
                guard let player = match.players.first(where: { $0.gamePlayerID == playerID }) else { return }
                try match.send(data, to: [player], dataMode: mode)
            } else {
                guard !match.players.isEmpty else { return }
                try match.sendData(toAllPlayers: data, with: mode)
            }
            meter.sent(bytes: data.count, reliable: false)
            if var packet = encoded.accounting {
                packet.wireBytes = data.count
                meter.recordSnapshotSent(packet)
            }
            noteUnreliableSendRecovered()
        } catch {
            noteUnreliableSendFailure(describe(error))
        }
    }

    /// Build 126 logged this once (`sendFailureNoted`) and then stayed quiet
    /// while every compact input encode failed as "malformed" and guest
    /// pads never left the phone. Say it every time for the first few, then
    /// every 30th, so a stuck send cannot hide.
    private func noteUnreliableSendFailure(_ detail: String) {
        sendFailureCount += 1
        sendFailureNoted = true
        let now = Self.now
        if GuestInputWindow.shouldLogFailure(count: sendFailureCount, now: now, lastLoggedAt: sendFailureLoggedAt) {
            sendFailureLoggedAt = now
            note("UNRELIABLE SEND FAILED: \(detail) · \(sendFailureCount)x")
        }
    }

    private func noteUnreliableSendRecovered() {
        guard sendFailureCount > 0 else { return }
        note("UNRELIABLE SEND RECOVERED AFTER \(sendFailureCount)x")
        sendFailureCount = 0
        sendFailureNoted = false
        sendFailureLoggedAt = nil
    }

    // MARK: - Receiving

    private func heardPacket(bytes: Int, from playerID: String) {
        liveness.heard(playerID, at: Self.now)
        meter.received(bytes: bytes)
        if stalledPeers.remove(playerID) != nil { note("LINK BACK: \(nameOf(playerID))") }
    }

    private func enqueueDecode(_ data: Data, from playerID: String) {
        Task {
            let outcome = await wireIngress.decode(data: data, playerID: playerID)
            await MainActor.run { [weak self] in
                self?.applyDecoded(outcome, from: playerID)
            }
        }
    }

    private func applyDecoded(_ outcome: WireDecodeOutcome, from playerID: String) {
        meter.recordDecode(milliseconds: outcome.decodeMilliseconds)
        if let issue = outcome.issue {
            switch issue {
            case .unsupportedVersion(let version):
                turnAway(playerID, version: version)
            case .malformed:
                if unreadablePeers.insert(playerID).inserted {
                    let name = nameOf(playerID)
                    note("UNREADABLE PACKET FROM \(name)")
                    inviteNotice = .unreadablePacket(name: name)
                }
            }
            return
        }
        guard let envelope = outcome.envelope else { return }
        applyEnvelope(envelope, from: playerID)
    }

    private func applyEnvelope(_ envelope: WireEnvelope, from playerID: String) {
        if lifecycle.phase == .configuring, role == .invitee, !toldJoinsNextRace {
            switch envelope.payload {
            case .snapshot, .snapshotDelta:
                // Someone on this table is already flying a race: the host seats
                // this phone at the next vote, and the warm-up fills the wait.
                toldJoinsNextRace = true
                note("RACE ALREADY ON · SEATED AT THE NEXT VOTE")
                inviteNotice = .joinsNextRace(hostName: nameOf(playerID))
            default:
                break
            }
        }
        switch envelope.payload {
        case let .input(seat, raceNumber, values):
            guard lifecycle.acceptsGameplayData, isAuthoritative, stage == .racing, raceNumber == race,
                  seat != 0, seating[playerID] == seat else { return }
            guard reclaimIfBack(playerID, car: seat) else { return }
            var buffer = inputBuffers[seat] ?? RemoteInputBuffer()
            countLateInputs(values, skipping: buffer.storedTicks)
            if buffer.accept(values, at: Self.now) { inputBuffers[seat] = buffer }
        case let .vote(trackID):
            guard lifecycle.acceptsGameplayData, isAuthoritative, stage == .lobby,
                  let car = seating[playerID], reclaimIfBack(playerID, car: car),
                  selectedCourse == nil, TrackCatalog.racesOnline(trackID) else { return }
            lobby.votes[playerID] = trackID
            send(.lobby(lobby), mode: .reliable)
        case let .lobby(update):
            guard lifecycle.acceptsGameplayData, !isAuthoritative, playerID == hostID, update.race > race else { return }
            if stage != .lobby || lobby.race != update.race {
                localVote = nil
                note("LOBBY · VOTING FOR RACE \(update.race)")
            }
            if update.courseName != nil { localVote = nil }
            lobby = update
            series = update.series
            stage = .lobby
        case let .go(number, tuning, table, delay):
            guard lifecycle.acceptsGameplayData, !isAuthoritative, playerID == hostID, number > race,
                  !refuses(tuning, from: playerID) else { return }
            hostTuning = OnlineSeating.locked(tuning)
            series = table
            inputDelayTicks = max(0, delay)
            lateInputCount = 0
            hostApplyTick = 0
            let delayMs = SharedInputDelay.milliseconds(forTicks: inputDelayTicks)
            note("GO · RACE \(number) · \(tuning.trackID.uppercased()) · SHARED \(inputDelayTicks)T \(delayMs)MS")
            beginRace(number)
        case let .seating(plan, tuning):
            let localID = GKLocalPlayer.local.gamePlayerID
            let onLink = Set(match?.players.map(\.gamePlayerID) ?? [])
            if lifecycle.phase == .active {
                // The host seated somebody late. Same car for this board, or
                // it is not this table's plan.
                // A pilot coming back keeps their car, so the plan can be
                // unchanged while who is flying it is not.
                guard !isAuthoritative, playerID == hostID, plan[localID] == localCar else { return }
                if stage != .racing {
                    guard !refuses(tuning, from: playerID) else { return }
                    selectedCourse = tuning.sharedCourse
                }
                let flying = droppedCars
                for (id, car) in plan where id != localID && id != playerID {
                    if onLink.contains(id) { droppedCars.remove(car) } else { droppedCars.insert(car) }
                }
                if plan != seating || flying != droppedCars {
                    note("TABLE NOW \(plan.count) SEATS · \(plan.count - droppedCars.count) PILOTS")
                }
                seating = plan
                return
            }
            guard lifecycle.phase == .configuring, plan[localID] != nil,
                  !refuses(tuning, from: playerID) else { return }
            seating = plan
            hostID = playerID
            selectedCourse = tuning.sharedCourse
            hostTuning = OnlineSeating.locked(tuning)
            isAuthoritative = false
            // Joining late: a seat whose pilot has already left is a bot, not
            // somebody to wait on, or this board's handshake never finishes.
            for (id, car) in plan where id != localID && id != playerID && !onLink.contains(id) {
                droppedCars.insert(car)
            }
            startConfiguredMatch()
        case let .snapshot(snapshot):
            guard lifecycle.acceptsGameplayData, !isAuthoritative, playerID == hostID, stage == .racing,
                  snapshot.race == race else { return }
            guard snapshotGate.accept(tick: snapshot.tick) else {
                meter.recordSnapshotStale()
                return
            }
            meter.recordSnapshotApplied(keyframe: true)
            pendingAuthoritativeSnapshots.append(snapshotInbox.receiveKeyframe(snapshot), arrivedAt: CACurrentMediaTime())
            sendSnapshotAck(snapshot.tick)
        case let .snapshotDelta(delta):
            guard lifecycle.acceptsGameplayData, !isAuthoritative, playerID == hostID, stage == .racing,
                  delta.race == race else { return }
            guard let applied = snapshotInbox.receiveDelta(delta) else {
                meter.recordDeltaWithoutBase()
                return
            }
            guard snapshotGate.accept(tick: applied.tick) else {
                meter.recordSnapshotStale()
                return
            }
            meter.recordSnapshotApplied(keyframe: false)
            pendingAuthoritativeSnapshots.append(applied, arrivedAt: CACurrentMediaTime())
        case let .snapshotAck(tick):
            guard lifecycle.acceptsGameplayData, isAuthoritative, stage == .racing else { return }
            onKeyframeAck?(tick)
        case let .events(events):
            guard lifecycle.acceptsGameplayData, !isAuthoritative, playerID == hostID, stage == .racing,
                  eventGate.accept(sequence: envelope.sequence) else { return }
            if let onEvents { onEvents(events) } else { pendingEvents += events }
        case let .rails(rails):
            guard lifecycle.acceptsGameplayData, !isAuthoritative, playerID == hostID, stage == .racing else { return }
            if let onRails { onRails(rails) } else { pendingRails.append(rails) }
        case let .ruts(ruts):
            guard lifecycle.acceptsGameplayData, !isAuthoritative, playerID == hostID, stage == .racing else { return }
            if let onRuts { onRuts(ruts) } else { pendingRuts.append(ruts) }
        case .hello:
            // The envelope decoding is the whole message: same build.
            break
        case let .display(maxFrameRate):
            guard lifecycle.acceptsNetworkMessages else { return }
            displayCeilings[playerID] = OnlineFrameRate.floorChoice(maxFrameRate)
        case let .loaded(number):
            guard lifecycle.acceptsGameplayData, isAuthoritative, stage == .racing, number == race,
                  let car = seating[playerID], !droppedCars.contains(car) else { return }
            if loadedPeers.insert(playerID).inserted {
                let ms = Int(((Self.now - raceBeganAt) * 1000).rounded())
                note("LOADED: \(nameOf(playerID).uppercased()) IN \(ms) MS (\(loadedPeers.count)/\(pilotsToLoad.count))")
            }
        case .ready:
            guard lifecycle.acceptsNetworkMessages else { return }
            let firstHearing = readyPeers.insert(playerID).inserted
            guard lifecycle.phase == .active else { return }
            // A guest seated before this board could see them is flying after
            // all. The host decides its own bots.
            if !isAuthoritative, let car = seating[playerID], car != 0 { droppedCars.remove(car) }
            if firstHearing {
                note("HANDSHAKE: \(nameOf(playerID)) READY (\(readyPeers.count)/\(max(1, seating.count - 1)))")
                sendHandshake()
            }
            startIfEveryoneReady()
        case let .inputDelay(ticks):
            guard lifecycle.acceptsGameplayData, !isAuthoritative, playerID == hostID, stage == .racing else { return }
            inputDelayTicks = max(0, ticks)
            let delayMs = SharedInputDelay.milliseconds(forTicks: inputDelayTicks)
            note("SHARED \(inputDelayTicks)T \(delayMs)MS")
        case let .profile(seat, hull, parts):
            // Only a seated pilot can name a car, and only their own; a
            // profile that lands before the seating plan is dropped and
            // comes round again with the next handshake.
            guard lifecycle.acceptsNetworkMessages, seating[playerID] == seat else { return }
            hullParts[seat] = HullBuild(hull: hull, parts: parts).parts
            if hulls[seat] != hull {
                hulls[seat] = hull
                note("\((pilotNames[seat] ?? "A PILOT").uppercased()) FLIES THE \(hull.spec.name.uppercased())")
            }
        case let .ping(sentAt):
            guard lifecycle.acceptsNetworkMessages else { return }
            sendQuietly(.pong(nanoseconds: sentAt), to: playerID, mode: .unreliable)
        case let .pong(sentAt):
            guard lifecycle.acceptsNetworkMessages else { return }
            // Every board answers the broadcast: score each one on its own.
            if sentAt == lastPingSentAt {
                let elapsed = Double(DispatchTime.now().uptimeNanoseconds &- sentAt) / 1_000_000
                if elapsed.isFinite, elapsed >= 0, elapsed < 10_000 { peerLatency.record(elapsed, from: playerID) }
            }
            guard pendingPing == sentAt else { return }
            pingMilliseconds = Int((DispatchTime.now().uptimeNanoseconds - sentAt) / 1_000_000)
            pendingPing = nil
        }
    }

    /// Host only. A pilot whose car went to a bot but who is still flying
    /// it -- inputs for this race, a vote in this lobby, both of which only a
    /// board seated at this table sends -- and whom GameKit lists again gets
    /// the car back with no re-invite. False when the packet should be
    /// dropped: the car is a bot and its pilot is not on the link.
    private func reclaimIfBack(_ playerID: String, car: Int) -> Bool {
        guard droppedCars.contains(car) else { return true }
        guard match?.players.contains(where: { $0.gamePlayerID == playerID }) == true else { return false }
        droppedCars.remove(car)
        let name = nameOf(playerID)
        note("\(name) BACK · CAR \(car)")
        inviteNotice = .pilotBack(name: name)
        if case .failed = status { status = .connected }
        return true
    }

    // MARK: - GameKit delegates

    func matchmakerViewControllerWasCancelled(_ viewController: GKMatchmakerViewController) {
        note("MATCHMAKER: CANCELLED")
        closePicker(viewController)
        if lifecycle.phase == .idle { status = .idle }
    }

    func matchmakerViewController(_ viewController: GKMatchmakerViewController, didFailWithError error: Error) {
        let reason = failureReason(from: error)
        note("MATCHMAKER FAILED: \(reason.userMessage)")
        closePicker(viewController)
        status = .failed(reason: reason)
    }

    func matchmakerViewController(_ viewController: GKMatchmakerViewController, didFind match: GKMatch) {
        note("PICKER MATCH: [\(match.players.map(\.displayName).joined(separator: ", "))]")
        closePicker(viewController)
        configure(match)
    }

    /// The warm-up may only start once the picker is fully off the screen.
    private func closePicker(_ viewController: GKMatchmakerViewController) {
        viewController.matchmakerDelegate = nil
        guard viewController.presentingViewController != nil else {
            isPresentingMatchmaker = false
            return
        }
        viewController.dismiss(animated: true) { [weak self] in
            self?.isPresentingMatchmaker = false
        }
    }

    nonisolated func match(_ match: GKMatch, didReceive data: Data, fromRemotePlayer player: GKPlayer) {
        let playerID = player.gamePlayerID
        nonisolated(unsafe) let matchRef = match
        let bytes = data
        Task { @MainActor [weak self] in
            guard let self, self.match === matchRef else { return }
            self.heardPacket(bytes: bytes.count, from: playerID)
            self.enqueueDecode(bytes, from: playerID)
        }
    }

    nonisolated func match(_ match: GKMatch, player: GKPlayer, didChange state: GKPlayerConnectionState) {
        let displayName = player.displayName
        let playerID = player.gamePlayerID
        nonisolated(unsafe) let match = match
        Task { @MainActor [weak self] in
            guard let self, self.match === match else { return }
            let word = state == .connected ? "CONNECTED" : state == .disconnected ? "DISCONNECTED" : "UNKNOWN"
            self.note("PEER \(displayName): \(word) · \(match.players.count) IN · EXPECTING \(match.expectedPlayerCount)")
            switch state {
            case .connected:
                if let pending = self.pendingDisconnects.removeValue(forKey: playerID) {
                    pending.cancel()
                    self.note("\(displayName) BACK WITHIN GRACE · NOTHING DROPPED")
                }
                // On the link, not merely invited: a table that collapses
                // before anyone arrives has raced nobody.
                PilotDirectory.shared.recordRaced(id: playerID)
                self.sayHello()
                if self.inviteRoster.ticket(id: playerID)?.state.isWaiting == true {
                    self.inviteRoster.answer(id: playerID, with: .accepted)
                    self.inviteNotice = .pilotJoining(name: displayName)
                }
                if self.lifecycle.phase == .configuring {
                    self.tryStartAsHost()
                } else if self.lifecycle.phase == .active {
                    if self.isAuthoritative {
                        self.admit(playerID, name: displayName)
                    } else if self.seating[playerID] == nil {
                        self.note("\(displayName) ARRIVED · THE HOST SEATS THEM")
                    }
                }
            case .disconnected:
                if self.lifecycle.phase == .configuring {
                    self.readyPeers.remove(playerID)
                    if match.players.isEmpty {
                        if self.inviteRoster.isAnyoneComing {
                            // Someone else was asked and may still turn up.
                            self.note("\(displayName) LEFT · STILL HOLDING A SEAT")
                            self.waitingSince = Self.now
                            self.beginDoorWatch()
                        } else {
                            self.leaveMatch()
                            self.status = .failed(reason: .peerLeftBeforeStart(name: displayName))
                        }
                    }
                } else {
                    self.disconnectedMidRace(playerID, name: displayName)
                }
            default:
                break
            }
        }
    }

    /// GameKit's mid-race `.disconnected` is not proof the pilot left: a
    /// notification on either phone can report a peer gone for a moment.
    /// Acting on it at once tore a guest's race down ("HOST LEFT · RACE
    /// OVER", transport gone, no way back) and handed a guest's car to a
    /// bot. Give it a grace first, and only call the pilot gone if they are
    /// off GameKit's list and silent when it runs out.
    private func disconnectedMidRace(_ playerID: String, name: String) {
        guard lifecycle.acceptsGameplayData, pendingDisconnects[playerID] == nil else { return }
        let watched = playerID == hostID || (seating[playerID].map { !droppedCars.contains($0) } ?? false)
        guard watched else {
            pilotLeft(playerID, name: name)
            return
        }
        note("GAMEKIT: \(name) DISCONNECTED · \(Int(Self.disconnectGraceSeconds))s GRACE")
        let matchIdentifier = match.map(ObjectIdentifier.init)
        pendingDisconnects[playerID] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.disconnectGraceSeconds))
            guard let self, !Task.isCancelled, self.pendingDisconnects[playerID] != nil,
                  self.match.map(ObjectIdentifier.init) == matchIdentifier else { return }
            self.pendingDisconnects[playerID] = nil
            guard self.lifecycle.acceptsGameplayData else { return }
            let stillListed = self.match?.players.contains { $0.gamePlayerID == playerID } ?? false
            let heard = self.liveness.heard(within: Self.recentlyHeardSeconds, at: Self.now).contains(playerID)
            if stillListed || heard {
                self.note("\(name) STILL ON THE LINK · DISCONNECT IGNORED")
                return
            }
            self.pilotLeft(playerID, name: name)
        }
    }

    nonisolated func match(_ match: GKMatch, shouldReinviteDisconnectedPlayer player: GKPlayer) -> Bool {
        false
    }

    nonisolated func match(_ match: GKMatch, didFailWithError error: Error?) {
        let reason: ConnectionFailureReason = error.map { failureReason(from: $0) } ?? .matchEnded(detail: nil)
        nonisolated(unsafe) let match = match
        Task { @MainActor [weak self] in
            guard let self, self.match === match else { return }
            self.note("MATCH FAILED: \(reason.userMessage)")
            self.terminateLink(reason)
        }
    }

    /// GameKit said the transport is dead, or the host left: stop treating the
    /// table as live so guests do not sit in a race view pumping empty frames.
    func terminateLink(_ reason: ConnectionFailureReason) {
        guard lifecycle.acceptsNetworkMessages || lifecycle.acceptsGameplayData else { return }
        // Kept for REMATCH on the link-lost card, before the match goes.
        saveLastMatchOpponents()
        status = .failed(reason: reason)
        lobbyTask?.cancel()
        lobbyTask = nil
        acceptedConnectTask?.cancel()
        doorTask?.cancel()
        handshakeTask?.cancel()
        for pending in pendingDisconnects.values { pending.cancel() }
        pendingDisconnects = [:]
        if lifecycle.phase != .terminal { lifecycle.finish() }
        disconnectTransport()
    }

    nonisolated func player(_ player: GKPlayer, didAccept invite: GKInvite) {
        let displayName = invite.sender.displayName
        nonisolated(unsafe) let safeInvite = invite
        Task { @MainActor [weak self] in
            self?.handleInviteAccepted(senderDisplayName: displayName, invite: safeInvite)
        }
    }

    private func handleInviteAccepted(senderDisplayName: String, invite: GKInvite) {
        if lifecycle.acceptsGameplayData, MatchDoor.seatMidRaceInviteAtNextVote(hasOpenTable: match != nil) {
            note("INVITE FROM \(senderDisplayName) · SEATED AT THE NEXT VOTE")
            inviteNotice = .pilotSeatedLate(name: senderDisplayName, nextRace: true)
            self.invite([invite.sender])
            return
        }
        guard !lifecycle.acceptsGameplayData else {
            note("INVITE FROM \(senderDisplayName) IGNORED: RACE IN PROGRESS")
            inviteNotice = .inviteWhileRacing(name: senderDisplayName)
            return
        }
        // A pilot this board asked, answering from an older build by
        // inviting us back while we already sit at a table: keep the table
        // and add them to it instead of abandoning everyone else here.
        if match != nil, inviteRoster.tickets.contains(where: { $0.id == invite.sender.gamePlayerID }) {
            note("INVITE BACK FROM \(senderDisplayName) · ADDING THEM HERE INSTEAD")
            self.invite([invite.sender])
            return
        }
        beginLinkSession(opponent: senderDisplayName)
        note("INVITE ACCEPTED FROM \(senderDisplayName)")
        // Tear the old table down completely before arming the new join.
        // Accepting an invite while waiting on one of your own used to cancel
        // the search and drop the transport but leave the old match's
        // delegate live: its disconnect landed a moment later, flipped the
        // status to a failure, and the join below — guarded on `.matching` —
        // returned without a word. Ian was dropped on the main menu with
        // nothing said and nothing happening.
        leaveMatch()
        matchmakingGeneration += 1
        let generation = matchmakingGeneration
        role = .invitee
        inviterID = invite.sender.gamePlayerID
        status = .matching
        watchAcceptedConnect(to: senderDisplayName)
        GKMatchmaker.shared().match(for: invite) { [weak self] match, error in
            nonisolated(unsafe) let match = match
            let failureReason = error.map { self?.failureReason(from: $0) ?? .inviteOpenFailed }
            Task { @MainActor in
                // Only a newer intent may cancel this one. Status is not a
                // gate here: a stale failure from the table we just left must
                // not swallow a join the player asked for.
                guard let self, generation == self.matchmakingGeneration else { return }
                if let failureReason {
                    self.note("INVITE JOIN FAILED: \(failureReason.userMessage)")
                    self.status = .failed(reason: failureReason)
                    return
                }
                guard let match else {
                    self.status = .failed(reason: .inviteOpenFailed)
                    return
                }
                self.configure(match)
            }
        }
    }

    /// The Game Center app / Messages "Play together" route.
    nonisolated func player(_ player: GKPlayer, didRequestMatchWithRecipients recipientPlayers: [GKPlayer]) {
        nonisolated(unsafe) let players = recipientPlayers
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.note("SYSTEM MATCH REQUEST WITH \(players.map(\.displayName).joined(separator: ", "))")
            self.invite(players)
        }
    }

    // MARK: - Leaving

    /// Leaves whatever is going on. A failure already on screen stays there.
    func leaveMatch() {
        if !isAuthoritative, lifecycle.phase == .active, let hostID {
            lastHost = (hostID, nameOf(hostID))
        }
        voidOutstandingInvites()
        saveLastMatchOpponents()
        disconnectTransport()
        handshakeTask?.cancel()
        handshakeTask = nil
        doorTask?.cancel()
        doorTask = nil
        acceptedConnectTask?.cancel()
        acceptedConnectTask = nil
        doorSecondsRemaining = nil
        waitingSince = nil
        openRequest = nil
        inviteRoster.removeAll()
        inviterID = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
        lifecycle.reset()
        resetTable()
        role = .automatch
        pingMilliseconds = nil
        roundTrip.reset()
        peerLatency.reset()
        pendingAuthoritativeSnapshots.reset()
        resetGuestIngress()
        pendingPing = nil
        onSnapshot = nil
        onEvents = nil
        onRails = nil
        onRuts = nil
        onKeyframeAck = nil
        if case .failed = status { return }
        status = .idle
    }

    func clearFailure() {
        if case .failed = status { status = .idle }
        inviteNotice = nil
    }

    func disconnectTransport() {
        match?.delegate = nil
        match?.disconnect()
        match = nil
    }
}
