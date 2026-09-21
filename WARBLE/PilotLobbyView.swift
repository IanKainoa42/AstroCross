import GameKit
import SwiftUI
import WARBLECore

/// Who is at the track right now, and every ask either end of this pilot is
/// holding.
///
/// Game Center can say who your friends are. It cannot say which of them has
/// the app open at this moment, and that is the whole difference between
/// inviting into the dark and inviting somebody standing on the grid.
///
/// `LobbyView` is the pre-race track vote inside a match. This is the one
/// outside it.
struct PilotLobbyView: View {
    let lobby: LobbyService
    let online: OnlineMatchCoordinator

    @Environment(\.dismiss) private var dismiss
    @State private var now = Date.now

    private var localID: String { lobby.localID ?? "" }

    var body: some View {
        NavigationStack {
            List {
                statusSection
                invitesSection
                pilotsSection
                anytimeSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Pilots")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("lobby-done")
                }
            }
            .refreshable { await lobby.refresh() }
            .task {
                online.loadInvitees()
                await lobby.observe()
            }
            .task {
                // The KEEPS 6H captions are only honest if something moves
                // the clock; nothing else on this screen redraws on a timer.
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(30))
                    now = .now
                }
            }
        }
    }

    private var statusSection: some View {
        Section {
            HStack {
                Circle()
                    .fill(lobby.availability == .live ? .green : .orange)
                    .frame(width: 8, height: 8)
                Text(lobby.availability.label)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                Spacer()
                if lobby.isRefreshing { ProgressView().controlSize(.mini) }
            }
            if let notice = lobby.notice {
                Text(notice).font(.caption).foregroundStyle(.orange)
            }
        }
        .accessibilityIdentifier("lobby-status")
    }

    @ViewBuilder
    private var invitesSection: some View {
        let inbox = lobby.standingInviteInbox
        let outbox = lobby.standingInviteOutbox
        if !inbox.isEmpty || !outbox.isEmpty {
            Section("INVITES · \(inbox.count + outbox.count)") {
                ForEach(inbox) { invite in
                    StandingInviteRow(invite: invite, isWaitingOnMe: true) {
                        lobby.answerStandingInvite(invite, accept: true, using: online)
                        dismiss()
                    } decline: {
                        lobby.answerStandingInvite(invite, accept: false, using: online)
                    }
                }
                ForEach(outbox) { invite in
                    StandingInviteRow(invite: invite, isWaitingOnMe: false) {} decline: {
                        Task { await lobby.withdrawStandingInvite(invite) }
                    }
                }
            }
            .accessibilityIdentifier("lobby-invites")
        }
    }

    private var pilotsSection: some View {
        let pilots = lobby.snapshot.onlinePilots(at: now, friends: lobby.friends, excluding: localID)
        return Section("HERE NOW · \(pilots.count)") {
            if pilots.isEmpty {
                Text("Nobody else has the app open. Ask somebody below — the invite keeps for a day.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(pilots) { pilot in
                LobbyPilotRow(
                    pilot: pilot,
                    isFriend: lobby.friends.contains(pilot.id),
                    isInvited: lobby.hasStandingInvite(to: pilot.id)
                ) {
                    lobby.invite(pilotID: pilot.id, name: pilot.name, using: online)
                    dismiss()
                }
            }
        }
        .accessibilityIdentifier("lobby-pilots")
    }

    /// Everyone Game Center will let this pilot reach who is *not* here right
    /// now. Inviting one of these is the whole point of a standing invite:
    /// nobody has to already be at the track.
    @ViewBuilder
    private var anytimeSection: some View {
        let present = Set(lobby.snapshot.onlinePilots(at: now, friends: lobby.friends, excluding: localID).map(\.id))
        let pending = Set(lobby.standingInviteOutbox.map(\.guestID))
        let away = online.invitees.filter { !present.contains($0.gamePlayerID) && !pending.contains($0.gamePlayerID) }
        Section("INVITE ANYTIME · \(away.count)") {
            Text("They do not have to be here. The ask keeps for a day, and they join when they next open the app.")
                .font(.caption).foregroundStyle(.secondary)
            if away.isEmpty {
                Text(online.isLoadingInvitees ? "Loading friends…" : "No Game Center friends or recent opponents yet.")
                    .foregroundStyle(.secondary)
            }
            ForEach(away, id: \.gamePlayerID) { player in
                Button {
                    lobby.inviteAnytime(pilotID: player.gamePlayerID, name: player.displayName, using: online)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "person.crop.circle")
                            .font(.title3).foregroundStyle(.secondary)
                        Text(player.displayName).font(.headline)
                        Spacer()
                        Label("ASK", systemImage: "paperplane")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.cyan)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("lobby-anytime-\(player.gamePlayerID)")
            }
        }
        .accessibilityIdentifier("lobby-anytime")
    }
}

/// One pilot who is here right now.
private struct LobbyPilotRow: View {
    let pilot: PilotPresence
    let isFriend: Bool
    let isInvited: Bool
    let invite: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(CarSwatch.color(pilot.car))
                .frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(pilot.name).font(.headline)
                    if isFriend {
                        Image(systemName: "person.2.fill")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Text(pilot.activity.label)
                    .font(.caption2.monospaced()).foregroundStyle(.secondary)
            }
            Spacer()
            if isInvited {
                Text("WAITING")
                    .font(.caption2.monospaced().weight(.bold))
                    .foregroundStyle(.secondary)
            } else {
                Button(action: invite) {
                    Label("RACE", systemImage: "flag.checkered")
                        .font(.caption.weight(.bold))
                }
                .buttonStyle(.borderedProminent).tint(.cyan)
                .accessibilityIdentifier("lobby-invite-\(pilot.id)")
            }
        }
        .accessibilityElement(children: .contain)
    }
}

private struct StandingInviteRow: View {
    let invite: StandingInvite
    let isWaitingOnMe: Bool
    let accept: () -> Void
    let decline: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(CarSwatch.color(invite.hostCar))
                .frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(isWaitingOnMe ? invite.hostName : invite.guestName).font(.headline)
                Text(isWaitingOnMe ? "WANTS A RACE · \(remaining)" : "ASKED · \(remaining)")
                    .font(.caption2.monospaced()).foregroundStyle(.secondary)
            }
            Spacer()
            if isWaitingOnMe {
                Button(action: accept) {
                    Label("JOIN", systemImage: "flag.checkered")
                        .font(.caption.weight(.bold)).labelStyle(.titleAndIcon)
                }
                .buttonStyle(.borderedProminent).tint(.cyan)
                .accessibilityIdentifier("invite-join-\(invite.id)")
                Button(action: decline) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                }
                .buttonStyle(.bordered).tint(.secondary)
                .accessibilityLabel("Decline invite from \(invite.hostName)")
                .accessibilityIdentifier("invite-decline-\(invite.id)")
            } else {
                Button(action: decline) {
                    Text("WITHDRAW").font(.caption2.monospaced().weight(.bold))
                }
                .buttonStyle(.bordered).tint(.secondary)
                .accessibilityIdentifier("invite-withdraw-\(invite.id)")
            }
        }
        // Both buttons live here, so the row is a container rather than one
        // big tap target that would swallow whichever one it covered.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lobby-invite-\(invite.id)")
    }

    /// "KEEPS 6H" reads better than an expiry timestamp on a row somebody
    /// glances at, and it is the number that decides whether to answer now.
    private var remaining: String {
        let seconds = Int(invite.expiresAt.timeIntervalSinceNow)
        guard seconds > 0 else { return "EXPIRED" }
        if seconds >= 3600 { return "KEEPS \(seconds / 3600)H" }
        return "KEEPS \(max(1, seconds / 60))M"
    }
}

/// Another pilot's car colour, read straight from the palette.
///
/// `ShipPalette.color` substitutes the *local* player's colour preference for
/// car 0, which is right on the track and wrong here: it would paint every
/// other pilot who races Astro Cyan in whatever colour Ian happens to like.
private enum CarSwatch {
    static func color(_ car: Int) -> Color {
        let c = ShipPalette.rgb[max(0, car) % ShipPalette.rgb.count]
        return Color(red: c.red, green: c.green, blue: c.blue)
    }
}
