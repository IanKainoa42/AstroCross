import GameKit
import WARBLECore
import SwiftUI

/// Everyone asked to this table, what each of them said, and how long the
/// seat is held. Shown wherever a pilot can be waiting: the garage, and the
/// warm-up race flown while an invite is out.
struct InviteRosterView: View {
    let online: OnlineMatchCoordinator
    /// Re-read once a second so the elapsed clocks actually tick.
    @State private var now = ProcessInfo.processInfo.systemUptime

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let door = online.doorSecondsRemaining {
                Label("SEAT HELD · \(clock(door)) LEFT", systemImage: "hourglass")
                    .font(.system(size: 10, weight: .heavy, design: .monospaced))
                    .foregroundStyle(.yellow)
                    .accessibilityIdentifier("invite-door-clock")
            }
            ForEach(online.inviteRoster.tickets) { ticket in
                row(ticket)
            }
        }
        .task {
            while !Task.isCancelled {
                now = ProcessInfo.processInfo.systemUptime
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .accessibilityIdentifier("invite-roster")
    }

    private func row(_ ticket: InviteTicket) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon(ticket.state))
                .foregroundStyle(tint(ticket.state))
                .font(.system(size: 11))
            Text(ticket.line(at: now))
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(tint(ticket.state))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 4)
            if let player = online.invitees.first(where: { $0.gamePlayerID == ticket.id }) {
                if ticket.state.isWaiting {
                    action("WITHDRAW", .white.opacity(0.5)) { online.cancelInvite(to: player) }
                } else if ticket.state.canResend {
                    action("ASK AGAIN", .cyan) { online.resendInvite(to: player) }
                }
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 8)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("invite-\(ticket.id)")
    }

    private func action(_ title: String, _ tint: Color, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Text(title)
                .font(.system(size: 9, weight: .heavy, design: .rounded))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(tint.opacity(0.22), in: Capsule())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(tint)
        .accessibilityLabel(title)
    }

    private func clock(_ seconds: Int) -> String {
        "\(seconds / 60):\(String(format: "%02d", seconds % 60))"
    }

    private func icon(_ state: InviteState) -> String {
        switch state {
        case .pending: "paperplane.fill"
        case .accepted: "checkmark.circle.fill"
        case .declined: "xmark.circle.fill"
        case .noAnswer: "clock.badge.questionmark.fill"
        case .unableToConnect: "wifi.slash"
        case .failedToDeliver: "exclamationmark.triangle.fill"
        case .incompatible: "arrow.down.app.fill"
        case .cancelled: "minus.circle.fill"
        }
    }

    private func tint(_ state: InviteState) -> Color {
        switch state {
        case .pending: .yellow
        case .accepted: .green
        case .noAnswer, .unableToConnect: .orange
        case .declined, .failedToDeliver, .incompatible, .cancelled: .white.opacity(0.55)
        }
    }
}

/// The rolling Game Center log, shown wherever the pilot asks for it.
struct ConnectionLogView: View {
    let lines: [String]
    var limit = 18

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(lines.suffix(limit).enumerated()), id: \.offset) { _, line in
                    Text(line)
                }
                if lines.isEmpty {
                    Text("Nothing yet.")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 9, weight: .medium, design: .monospaced))
        .foregroundStyle(.white.opacity(0.6))
        .textSelection(.enabled)
        .accessibilityIdentifier("connection-log")
    }
}
