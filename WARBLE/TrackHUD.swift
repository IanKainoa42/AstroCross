import WARBLECore
import SwiftUI

/// The invite's state over a warm-up race: who was asked, what each of them
/// said, and how long their seat is held. This is the screen Ian is actually
/// looking at while an invite is out, so it says everything the garage would.
struct WarmupBanner: View {
    let online: OnlineMatchCoordinator
    @State private var now = ProcessInfo.processInfo.systemUptime

    var body: some View {
        VStack(spacing: 2) {
            Text(bannerTitle)
                .foregroundStyle(isFailed ? .orange : .yellow)
            if let summary = online.inviteRoster.waitingSummary(at: now) {
                Text(summary).foregroundStyle(.white.opacity(0.85))
            }
            ForEach(answered) { ticket in
                Text(ticket.line(at: now)).foregroundStyle(.white.opacity(0.6))
            }
            if let door = online.doorSecondsRemaining {
                Text("SEAT HELD · \(door / 60):\(String(format: "%02d", door % 60)) LEFT")
                    .foregroundStyle(.yellow.opacity(0.9))
            }
            if let notice = online.inviteNotice, online.inviteRoster.isEmpty {
                Text(notice.message).foregroundStyle(.white.opacity(0.85))
            }
        }
        .font(.figure(10, weight: 700))
        .lineLimit(1)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 14))
        .padding(.top, 8)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("warmup-banner")
        .task {
            while !Task.isCancelled {
                now = ProcessInfo.processInfo.systemUptime
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// Pilots who have said something final, so the banner is not silent
    /// about a decline just because someone else is still thinking.
    private var answered: [InviteTicket] {
        online.inviteRoster.tickets.filter { !$0.state.isWaiting }
    }

    private var isFailed: Bool {
        if case .failed = online.status { return true }
        return false
    }

    private var bannerTitle: String {
        switch online.status {
        case .matching: "WARM-UP · WAITING FOR PILOT"
        case .connected: "WARM-UP · PILOT JOINED"
        case let .failed(reason): "WARM-UP · \(reason.userMessage.uppercased())"
        case .idle: "WARM-UP"
        }
    }
}

struct TrackHUD: View {
    let session: TrackSession
    let pause: () -> Void
    /// Set on a test drive.
    let reRace: (() -> Void)?
    let leave: () -> Void

    var body: some View {
        let state = Self.statsBehindTrack ? session.board : session.state
        let car = state.player
        HStack(alignment: .top, spacing: 16) {
            roundButton(
                "pause.fill",
                label: session.isOnline ? "Race menu" : "Pause and open race settings",
                id: "pause-race",
                action: session.isOnline ? leave : pause
            )
            if let reRace {
                roundButton(
                    "arrow.counterclockwise",
                    label: "Re-race from the grid",
                    id: "re-race",
                    action: reRace
                )
            }

            if Self.statsBehindTrack {
                // Still holds the row's height: the play area (and with it the
                // race camera's zoom) is framed from the HUD's bottom edge.
                stats(state: state, car: car)
                    .hidden()
                    .accessibilityHidden(true)
            } else {
                stats(state: state, car: car)
            }
            Spacer(minLength: 0)
        }
        // The link column hangs over the row rather than sizing it: the
        // HUD's bottom edge frames the play area, and every change there
        // rebuilds the whole track. The meter line turning up a few seconds
        // in (right about the green) used to grow the row and repaint the
        // host's track mid-launch.
        .overlay(alignment: .topTrailing) {
            if let line = session.linkLine {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(line)
                    if let meter = session.meterLine {
                        Text(meter).foregroundStyle(.white.opacity(0.7))
                    }
                    if let notice = session.online?.inviteNotice {
                        Text(notice.message).foregroundStyle(.orange)
                    }
                    // Who is who: each pilot in their ship's colour, in race order.
                    HStack(spacing: 8) {
                        ForEach(session.roster) { entry in
                            HStack(spacing: 3) {
                                Circle().fill(session.color(ofCar: entry.car)).frame(width: 8, height: 8)
                                Text("P\(entry.place) \(entry.name.prefix(10))")
                                    .foregroundStyle(session.color(ofCar: entry.car))
                            }
                        }
                    }
                    .accessibilityIdentifier("hud-roster")
                }
                .font(.figure(10, weight: 700))
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("hud-link")
            }
        }
        #if DEBUG
        .overlay(alignment: .bottomLeading) {
            if session.debugFPS > 0 {
                Text("\(session.debugFPS) FPS")
                    .font(.figure(10, weight: 700))
                    .foregroundStyle(.green.opacity(0.9))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("hud-fps")
            }
        }
        #endif
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.6), radius: 3)
    }

    /// Drawn into the scene under the road instead (`BackdropStats`).
    static let statsBehindTrack = true

    @ViewBuilder
    private func stats(state: TrackState, car: CarState) -> some View {
        if session.fieldSize > 1 {
            stat(
                "P\(state.place(of: 0))",
                suffix: "/\(session.fieldSize)",
                caption: "POSITION",
                tint: session.color(ofCar: 0)
            )
            .accessibilityIdentifier("hud-position")
        }
        stat(
            "\(min(state.lapsToWin, car.lapsCompleted + 1))",
            suffix: "/\(state.lapsToWin)",
            caption: "LAP",
            tint: .white
        )
        .accessibilityIdentifier("hud-lap")

        let speedUnit = UserDefaults.standard.string(forKey: "speedUnit") ?? "KM/H"
        let displaySpeed = speedUnit == "MPH" ? Int((car.speed * 124.27).rounded()) : Int((car.speed * 200).rounded())
        let terminal = session.tuning.terminalSpeed
        let speedRatio = car.speed / max(terminal, 0.1)
        let speedTint: Color = speedRatio >= 1.0
            ? Color(red: 1.0, green: 0.35, blue: 0.1)
            : speedRatio >= 0.75
            ? .yellow
            : .cyan
        stat(
            "\(displaySpeed)",
            suffix: speedUnit,
            caption: "SPEED",
            tint: speedTint
        )
        .accessibilityIdentifier("hud-speed")
        if car.gear > 0 {
            let rpm = Gearbox.rpm(
                speed: car.speed,
                terminalSpeed: session.activeConfiguration.terminalSpeed * session.activeConfiguration.power(of: car),
                gear: car.gear,
                thrusting: car.thrusting
            )
            let redlining = car.gear < Gearbox.high && rpm >= Gearbox.redline
            let gearTint: Color = car.engineStalled
                ? Color(red: 1.0, green: 0.28, blue: 0.14)
                : (car.engineHeat > 0.25 || redlining)
                ? .orange
                : .cyan
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(car.engineStalled ? "STALL" : "G\(car.gear)")
                        .font(.display(22, weight: 700))
                        .foregroundStyle(gearTint)
                    if car.engineStalled {
                        Text("→1")
                            .font(.display(12, weight: 700))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
                GeometryReader { bar in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.18))
                        Capsule()
                            .fill(gearTint)
                            .frame(width: bar.size.width * CGFloat(min(1, max(0, car.engineStalled ? 1 : rpm))))
                    }
                }
                .frame(width: 44, height: 4)
            }
            .accessibilityIdentifier("hud-gear")
        }
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(String(format: "%.2f", car.lapClock))
                    .font(.figure(18, weight: 700))
                Text("s")
                    .font(.figure(11))
                    .foregroundStyle(.white.opacity(0.6))
            }
            Text(Self.clock(car.bestLapSeconds))
                .font(.figure(10, weight: 700))
                .foregroundStyle(car.bestLapSeconds != nil ? Color.cyan : .white.opacity(0.6))
        }
        .accessibilityElement(children: .combine)
    }

    private func roundButton(_ symbol: String, label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .bold))
                .frame(width: 38, height: 38)
                .background(.black.opacity(0.45), in: Circle())
                .overlay(Circle().stroke(.white.opacity(0.25)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private func stat(_ value: String, suffix: String, caption: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text(value).font(.display(24, weight: 700))
                Text(suffix).font(.display(13)).foregroundStyle(.white.opacity(0.6))
            }
            .monospacedDigit()
            Text(caption)
                .font(.display(9, weight: 700)).tracking(1.2)
                .foregroundStyle(tint)
        }
        .accessibilityElement(children: .combine)
    }

    /// A finishing time the way a board shows it: 1:23.45.
    static func raceClock(_ seconds: Double) -> String {
        let hundredths = Int((seconds * 100).rounded())
        return String(format: "%d:%02d.%02d", hundredths / 6000, hundredths / 100 % 60, hundredths % 100)
    }

    static func clock(_ seconds: Double?) -> String {
        guard let seconds else { return "BEST LAP --.--s" }
        return String(format: "BEST LAP %.2fs", seconds)
    }
}

/// Thin vertical edge meter: keeps top center clear while tracking hull damage.
struct ThinEdgeHullMeter: View {
    let damage: Double
    var flash: Bool = false
    /// The hull is knitting back (a repair pad, a lap, a quiet spell, the pit
    /// stop): the bar glows green however low it is, and fills smoothly.
    var mending: Bool = false

    var body: some View {
        let integrity = max(0, min(1, 1 - damage))
        let tint: Color = mending ? .green : integrity > 0.66 ? .green : integrity > 0.33 ? .yellow : .red
        VStack(spacing: 5) {
            Text("HULL")
                .font(.display(9, weight: 700)).tracking(1)
                .foregroundStyle(tint)
            Text("\(Int((integrity * 100).rounded()))%")
                .font(.figure(11, weight: 700))
                .foregroundStyle(.white)
            ZStack(alignment: .bottom) {
                Capsule()
                    .fill(.white.opacity(0.18))
                    .frame(width: 8, height: 120)
                Capsule()
                    .fill(tint.gradient)
                    .frame(width: 8, height: 120 * integrity)
                    .shadow(color: tint.opacity(0.85), radius: flash || mending ? 10 : 4)
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
        .background(.black.opacity(flash ? 0.65 : 0.45), in: Capsule())
        .overlay(Capsule().stroke(flash || mending ? tint : .white.opacity(0.25), lineWidth: flash ? 2.5 : mending ? 2 : 1))
        .scaleEffect(flash ? 1.05 : 1)
        .animation(.easeOut(duration: 0.22), value: flash)
        .animation(.easeOut(duration: 0.3), value: mending)
        .animation(.easeOut(duration: 0.7), value: integrity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Hull \(Int((integrity * 100).rounded())) percent")
        .accessibilityIdentifier("hud-hull")
    }
}

/// "+25% REPAIRED": what a pit stop or a lap's repair just gave the hull.
struct RepairToast: View {
    let restored: Double

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "wrench.and.screwdriver.fill")
                .font(.system(size: 10, weight: .black))
            Text("+\(max(1, Int((restored * 100).rounded())))% REPAIRED")
                .font(.display(11, weight: 700)).tracking(0.8)
        }
        .foregroundStyle(.green)
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
        .background(.black.opacity(0.6), in: Capsule())
        .overlay(Capsule().stroke(.green.opacity(0.8), lineWidth: 1.5))
        .shadow(color: .green.opacity(0.7), radius: 8)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Hull repaired \(Int((restored * 100).rounded())) percent")
        .accessibilityIdentifier("hud-repaired")
    }
}

/// The counter-turn wind-up: fills as the nose comes round against the
/// travel, drains when the stick is let go, and fades out once empty. Full
/// and charged it reads READY until the gas press spends it.
struct FlipMeter: View {
    let charge: Double
    let ready: Bool

    var body: some View {
        let fill = ready ? 1 : max(0, min(1, charge))
        let tint: Color = ready ? .orange : .cyan
        VStack(spacing: 5) {
            Text(ready ? "READY" : "FLIP")
                .font(.display(9, weight: 700)).tracking(1)
                .foregroundStyle(tint)
            ZStack(alignment: .bottom) {
                Capsule()
                    .fill(.white.opacity(0.18))
                    .frame(width: 8, height: 120)
                Capsule()
                    .fill(tint.gradient)
                    .frame(width: 8, height: 120 * fill)
                    .shadow(color: tint.opacity(0.85), radius: ready ? 9 : 4)
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
        .background(.black.opacity(0.45), in: Capsule())
        .overlay(Capsule().stroke(ready ? tint : .white.opacity(0.25), lineWidth: ready ? 2 : 1))
        .opacity(ready ? 1 : min(1, fill * 4))
        .animation(.easeOut(duration: 0.15), value: fill)
        .animation(.easeOut(duration: 0.2), value: ready)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(ready ? "Counter-burn ready" : "Counter-turn \(Int((fill * 100).rounded())) percent")
        .accessibilityIdentifier("hud-flip")
    }
}

/// Three reds coming on a second apart, then -- after a hold nobody can
/// count -- all green. Replaces the old 3-2-1: the start is a reaction.
struct StartLightsView: View {
    /// Reds lit: none while staging, then one to three.
    let lit: Int
    let green: Bool

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 14) {
                ForEach(0 ..< 3, id: \.self) { index in
                    light(on: green || index < lit)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.black.opacity(0.7), in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.2)))
            Text(green ? "GO" : lit == 0 ? "STAGING" : lit < 3 ? "GET READY" : "WAIT FOR GREEN")
                .font(.display(green ? 40 : 14, weight: 700))
                .tracking(green ? 4 : 2)
                .foregroundStyle(green ? Color.green : .white.opacity(0.75))
            if !green {
                Text("GAS ON THE GREEN FOR A LAUNCH · TOO EARLY STALLS")
                    .font(.figure(11))
                    .tracking(1)
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
        .animation(.easeOut(duration: 0.08), value: lit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(green ? "Go" : "\(lit) red lights")
        .accessibilityIdentifier("countdown")
    }

    private func light(on: Bool) -> some View {
        let color: Color = green ? .green : .red
        return Circle()
            .fill(on ? color : Color.white.opacity(0.08))
            .frame(width: 34, height: 34)
            .overlay(Circle().stroke(.white.opacity(on ? 0.5 : 0.15), lineWidth: 1.5))
            .shadow(color: on ? color.opacity(0.9) : .clear, radius: 12)
    }
}

/// The pilot's start, called under the HUD, and how long the weapons stay
/// cold after it.
/// The track's title card over the grid, the way a racing game names the
/// circuit before the lights: name, blurb, laps and the round of the series.
struct TrackTitleCard: View {
    let session: TrackSession

    var body: some View {
        let track = session.tuning.track
        VStack(spacing: 3) {
            Text(track.name.uppercased())
                .font(.display(30, weight: 700))
                .tracking(4)
                .foregroundStyle(.white)
            Text(track.blurb.uppercased())
                .font(.display(11))
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
            Text(detail)
                .font(.figure(12, weight: 700))
                .foregroundStyle(.cyan)
                .padding(.top, 2)
            if series.rounds > 1 {
                Text(series.scoringLine(forRound: min(series.rounds, series.roundsDone + 1)))
                    .font(.figure(10, weight: 700))
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 10)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.4), radius: 8)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("track-title-card")
    }

    private var series: GrandPrix { session.series }

    private var detail: String {
        var parts = ["\(session.tuning.racedLaps) LAPS"]
        if self.series.rounds > 1 {
            let series = self.series
            parts.insert("ROUND \(min(series.rounds, series.roundsDone + 1)) OF \(series.rounds)", at: 0)
        }
        return parts.joined(separator: " · ")
    }
}

struct LaunchCallout: View {
    let grade: LaunchGrade?
    let reaction: Double
    /// A flooded engine: pumps of the gas still owed, nil once it runs.
    let pumpsLeft: Int?
    let weaponsCold: Double
    /// Shown off the line only; the pads keep their lock for the lap.
    var coldFirstLap = false

    var body: some View {
        VStack(spacing: 4) {
            if let grade {
                Text(title(grade))
                    .font(.display(26, weight: 700))
                    .tracking(2.5)
                    .foregroundStyle(tint(grade))
                    .shadow(color: tint(grade).opacity(0.6), radius: 8)
                    .transition(.scale(scale: 1.3).combined(with: .opacity))
                    .accessibilityIdentifier("launch-call")
                if grade != .jumped {
                    Text("\(Int((min(max(reaction.isFinite ? reaction : 0, 0), 10) * 1000).rounded())) ms")
                        .font(.figure(14, weight: 700))
                        .foregroundStyle(tint(grade))
                        .accessibilityIdentifier("launch-reaction")
                }
            }
            if let pumpsLeft {
                Text(pumpsLeft > 0 ? "PUMP THE GAS  " + String(repeating: "●", count: pumpsLeft) : "ENGINE CATCHING…")
                    .font(.figure(13, weight: 700))
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("relight-pumps")
            }
            if weaponsCold > 0 {
                Label(coldFirstLap ? "WEAPONS ARM AFTER LAP 1" : "WEAPONS ARM IN \(Int(weaponsCold.rounded(.up)))", systemImage: "lock.fill")
                    .font(.figure(10, weight: 700))
                    .foregroundStyle(.white.opacity(0.6))
                    .accessibilityIdentifier("weapons-cold")
            }
        }
        .shadow(color: .black.opacity(0.6), radius: 4)
    }

    private func title(_ grade: LaunchGrade) -> String {
        switch grade {
        case .perfect: "PERFECT LAUNCH"
        case .good: "GOOD LAUNCH"
        case .late: "LATE LAUNCH"
        case .jumped: "ENGINE FLOODED"
        }
    }

    private func tint(_ grade: LaunchGrade) -> Color {
        switch grade {
        case .perfect: .green
        case .good: .cyan
        case .late: .yellow
        case .jumped: .red
        }
    }
}

/// The pilot's fuel tank, shown only while Limited fuel is on: a crisp
/// horizontal bar with a FUEL label and a percent readout. Cyan when full,
/// green through the middle, amber under 45%, and pulsing red under 20%.
struct FuelGauge: View {
    let fuel: Double
    @State private var pulse = false

    var body: some View {
        let level = max(0, min(1, fuel))
        let low = level < 0.2
        let color: Color = level <= 0 ? .red : low ? .red : level < 0.45 ? .orange : level < 0.75 ? .green : .cyan
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(level <= 0 ? "FUEL EMPTY" : "FUEL")
                    .font(.display(10, weight: 700))
                    .tracking(1.2)
                Spacer(minLength: 0)
                Text("\(Int((level * 100).rounded()))%")
                    .font(.display(11))
                    .monospacedDigit()
            }
            .foregroundStyle(low ? color : .white.opacity(0.9))
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.black.opacity(0.55))
                    Capsule()
                        .fill(LinearGradient(colors: [color.opacity(0.75), color], startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(level > 0 ? 6 : 0, geo.size.width * level))
                        .shadow(color: color.opacity(0.8), radius: low ? 6 : 3)
                    Capsule().stroke(Color.white.opacity(0.35), lineWidth: 1)
                }
            }
            .frame(height: 8)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .frame(width: 132)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.black.opacity(0.35)))
        .opacity(low ? (pulse ? 0.55 : 1) : 1)
        .animation(low ? .easeInOut(duration: 0.45).repeatForever(autoreverses: true) : .easeOut(duration: 0.2), value: pulse)
        .animation(.linear(duration: 0.1), value: level)
        .onAppear { pulse = low }
        .onChange(of: low) { _, now in pulse = now }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Fuel")
        .accessibilityValue("\(Int((level * 100).rounded())) percent")
        .accessibilityIdentifier("fuel-gauge")
    }
}
