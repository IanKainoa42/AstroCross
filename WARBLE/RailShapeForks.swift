import SwiftUI
import simd
import WARBLECore

/// The Forks tool: a second road built from pieces, like the main track
/// (Ian 2026-12-31: "I don't want to draw the second road. I want to build it
/// like I've been building the other pieces of track"). Tap the road where it
/// splits, then add straights and turns in the panel; it rejoins the main
/// road wherever its last piece ends nearest, and bridges any road it crosses.
extension RailShapeEditor {
    static let forkOrange = Color(red: 1.0, green: 0.62, blue: 0.2)

    var forkWidth: Double { blueprint.pieces.first?.halfWidth ?? 0.45 }

    /// A tap on the road: the first places the split; after that it moves
    /// the rejoin (or the split, as the panel's switch says).
    func placeFork(at point: CGPoint, _ view: MapView) {
        forkPanelShown = true
        guard let placement = roadPlacement(point, view) else {
            notice = "Tap the main road"
            return
        }
        let spot = track.spot(atArcLength: placement.progress * track.totalLength)
        guard let fork = blueprint.forks.first, fork.laid == true else {
            forkJoinFollows = true
            forkTapMovesJoin = true
            setFork(split: spot, join: nil, pieces: [.straight(1.0, forkWidth)])
            notice = blueprint.forks.isEmpty ? "No room for a second road there" : "Split placed · add pieces, then tap the road where it rejoins"
            FeedbackCenter.shared.controlPressed()
            return
        }
        if forkTapMovesJoin {
            guard let from = track.arcLength(of: fork.split) else { return }
            var ahead = placement.progress * track.totalLength - from
            if ahead < 0 { ahead += track.totalLength }
            guard ahead >= 0.8, ahead <= track.totalLength * 0.9 else {
                notice = "It rejoins further along the lap than it splits"
                return
            }
            forkJoinFollows = false
            setFork(split: fork.split, join: spot, pieces: fork.alternate)
            notice = "Rejoin placed"
        } else {
            setFork(split: spot, join: forkJoinFollows ? nil : fork.join, pieces: fork.alternate)
            notice = "Split moved"
        }
        FeedbackCenter.shared.controlPressed()
    }

    /// Writes the fork. With no join given it rejoins the main road near
    /// where the pieces end.
    func setFork(split: TrackBlueprint.Spot, join: TrackBlueprint.Spot?, pieces: [TrackBlueprint.Piece]) {
        guard !pieces.isEmpty, let join = join ?? track.forkJoin(for: pieces, from: split)?.spot else { return }
        var next = blueprint
        next.forks = [TrackBlueprint.TrackFork(split: split, join: join, alternate: pieces, laid: true)]
        guard TrackGeometry(blueprint: next).forks.first != nil else {
            notice = "That doesn't fit · move the split or the rejoin"
            return
        }
        blueprint = next
    }

    func editFork(_ change: (inout [TrackBlueprint.Piece]) -> Void) {
        guard let fork = blueprint.forks.first, fork.laid == true else { return }
        var pieces = fork.alternate
        change(&pieces)
        guard !pieces.isEmpty else { return }
        setFork(split: fork.split, join: forkJoinFollows ? nil : fork.join, pieces: pieces)
        FeedbackCenter.shared.tap()
    }

    func forkPanel(_ fork: TrackBlueprint.TrackFork) -> some View {
        let laid = track.forks.first
        let main = TrackBlueprint.TrackFork.mainSpanLength(split: fork.split, join: fork.join, arcLength: { track.arcLength(of: $0) }, totalLength: track.totalLength)
        let width = forkWidth
        return panel("Second road", close: { forkPanelShown = false }, accent: Self.forkOrange) {
            if fork.laid == true {
                HStack(spacing: 6) {
                    forkAdd("Straight", "arrow.up") { $0.append(.straight(1.0, width)) }
                    forkAdd("Left", "arrow.turn.up.left") { $0.append(.left(1.2, 45, width)) }
                    forkAdd("Right", "arrow.turn.up.right") { $0.append(.right(1.2, 45, width)) }
                }
                HStack(spacing: 6) {
                    Text("A tap moves")
                        .font(.text(10))
                        .foregroundStyle(.white.opacity(0.7))
                    forkPick("the split", on: !forkTapMovesJoin) { forkTapMovesJoin = false }
                    forkPick("the rejoin", on: forkTapMovesJoin) { forkTapMovesJoin = true }
                }
                ForEach(Array(fork.alternate.enumerated()), id: \.offset) { index, piece in
                    forkRow(index, piece, only: fork.alternate.count == 1)
                }
                Text("The white dashes are the run from its last piece back to the rejoin. Tap the main road to put the rejoin where you want it.")
                    .font(.text(10))
                    .foregroundStyle(.white.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
                if let laid, laid.lift.contains(where: { $0 > 0.5 }) {
                    Text("It bridges over the road it crosses (white rails).")
                        .font(.text(10))
                        .foregroundStyle(.white.opacity(0.7))
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("This one was drawn. Tap the road to build a new one from pieces.")
                    .font(.text(10))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let laid, let main {
                Text(String(format: "Main road %.1f · second road %.1f", main, laid.totalLength))
                    .font(.figure(11))
            }
            Button(role: .destructive) {
                blueprint.forks = []
                notice = "Second road removed"
            } label: {
                Label("Remove second road", systemImage: "trash")
                    .font(.text(11, .semibold))
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.bordered)
            .tint(.red)
        }
    }

    private func forkPick(_ title: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.text(10, .semibold))
                .padding(.horizontal, 8)
                .frame(minHeight: 26)
                .background(Capsule().fill(on ? Self.forkOrange : Color.white.opacity(0.1)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(on ? .black : .white)
    }

    private func forkAdd(_ title: String, _ symbol: String, _ change: @escaping (inout [TrackBlueprint.Piece]) -> Void) -> some View {
        Button {
            editFork(change)
        } label: {
            VStack(spacing: 1) {
                Image(systemName: symbol).font(.system(size: 12, weight: .bold))
                Text(title).font(.text(10, .semibold)).lineLimit(1).minimumScaleFactor(0.7)
            }
                .frame(maxWidth: .infinity, minHeight: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.bordered)
        .tint(Self.forkOrange)
    }

    @ViewBuilder
    private func forkRow(_ index: Int, _ piece: TrackBlueprint.Piece, only: Bool) -> some View {
        HStack(spacing: 4) {
            Text("\(index + 1)")
                .font(.figure(10))
                .foregroundStyle(.white.opacity(0.5))
                .frame(width: 14)
            switch piece.shape {
            case let .straight(length):
                forkStep("arrow.up", String(format: "%.2f", length), less: length > 0.3) { pieces, way in
                    pieces[index].shape = .straight(max(0.25, length + 0.25 * way))
                }
            case let .arc(radius, degrees):
                let left = degrees >= 0
                forkStep(left ? "arrow.turn.up.left" : "arrow.turn.up.right", "\(Int(abs(degrees)))°", less: abs(degrees) > 15) { pieces, way in
                    let turn = min(180, max(15, abs(degrees) + 15 * way))
                    pieces[index].shape = .arc(radius: radius, degrees: left ? turn : -turn)
                }
                forkStep("circle.dashed", String(format: "%.1f", radius), less: radius > 0.65) { pieces, way in
                    pieces[index].shape = .arc(radius: max(0.6, radius + 0.2 * way), degrees: degrees)
                }
            default:
                Text("Piece").font(.text(10))
            }
            Spacer(minLength: 0)
            Button {
                editFork { $0.remove(at: index) }
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(only ? .white.opacity(0.2) : .red)
            .disabled(only)
            .accessibilityLabel("Delete piece \(index + 1)")
        }
    }

    private func forkStep(_ title: String, _ value: String, less: Bool, _ change: @escaping (inout [TrackBlueprint.Piece], Double) -> Void) -> some View {
        HStack(spacing: 2) {
            Image(systemName: title)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Self.forkOrange)
                .frame(width: 14)
            forkNudge("minus", enabled: less) { pieces in change(&pieces, -1) }
            Text(value)
                .font(.figure(11))
                .lineLimit(1)
                .fixedSize()
                .frame(minWidth: 26)
            forkNudge("plus", enabled: true) { pieces in change(&pieces, 1) }
        }
    }

    private func forkNudge(_ symbol: String, enabled: Bool, _ change: @escaping (inout [TrackBlueprint.Piece]) -> Void) -> some View {
        Button {
            editFork(change)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold))
                .frame(width: 22, height: 28)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.1)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? .white : .white.opacity(0.25))
        .disabled(!enabled)
    }

    // MARK: Old drawn forks

    func grabFork(_ start: CGPoint, _ view: MapView) -> Drag? {
        // On one of a drawn fork's points: move it.
        guard let path = blueprint.forks.first?.path else { return nil }
        let near = path.enumerated().map { (index: $0.offset, gap: hypot(view.screen($0.element).x - start.x, view.screen($0.element).y - start.y)) }
            .min { $0.gap < $1.gap }
        guard let near, near.gap < 24 else { return nil }
        forkPanelShown = true
        FeedbackCenter.shared.tap()
        return hold(.forkAnchor(near.index), at: path[near.index], near: nil)
    }

    func moveForkAnchor(_ index: Int, to point: SIMD2<Double>) {
        guard blueprint.forks.indices.contains(0), var path = blueprint.forks[0].path, path.indices.contains(index) else { return }
        path[index] = SIMD2((point.x * 100).rounded() / 100, (point.y * 100).rounded() / 100)
        blueprint.forks[0].path = path
    }

    // MARK: On the map

    /// The second road as road, always; its joints and ends with the tool open.
    func drawForks(in context: inout GraphicsContext, view: MapView) {
        let editing = tool == .forks
        for fork in track.forks where fork.samples.count >= 2 {
            var span = fork.joinArc - fork.splitArc
            if span < 0 { span += track.totalLength }
            var left: [CGPoint] = [], right: [CGPoint] = []
            for sample in fork.samples {
                let main = track.sampleIndex(atArcLength: fork.splitArc + fork.into(at: sample.arcLength, span: span))
                left.append(view.screen(sample.point + sample.normal * track.leftWidth[main]))
                right.append(view.screen(sample.point - sample.normal * track.rightWidth[main]))
            }
            var tarmac = Path()
            tarmac.addLines(left + right.reversed())
            tarmac.closeSubpath()
            context.fill(tarmac, with: .color(.white.opacity(0.12)))
            var rails = Path()
            rails.addLines(left)
            rails.move(to: right[0])
            rails.addLines(right)
            context.stroke(rails, with: .color(Self.forkOrange.opacity(editing ? 0.95 : 0.7)), lineWidth: editing ? 1.8 : 1.2)
            // Where it is up on a bridge: a deck over the road beneath, white rails.
            if fork.lift.count == fork.samples.count {
                var k = 0
                while k < fork.samples.count {
                    guard fork.lift[k] > 0.5 else { k += 1; continue }
                    var end = k
                    while end + 1 < fork.samples.count, fork.lift[end + 1] > 0.5 { end += 1 }
                    if end > k {
                        var deck = Path()
                        deck.addLines(Array(left[k ... end]) + Array(right[k ... end].reversed()))
                        deck.closeSubpath()
                        context.fill(deck, with: .color(Color(red: 0.1, green: 0.11, blue: 0.16)))
                        context.fill(deck, with: .color(.white.opacity(0.14)))
                        var bridge = Path()
                        bridge.addLines(Array(left[k ... end]))
                        bridge.move(to: right[k])
                        bridge.addLines(Array(right[k ... end]))
                        context.stroke(bridge, with: .color(.white.opacity(0.95)), lineWidth: 2.4)
                    }
                    k = end + 1
                }
            }
            guard editing else { continue }
            // The pieces as built, then the run back to the rejoin in white dashes.
            let cut = fork.built > 0 ? (fork.samples.firstIndex { $0.arcLength >= fork.built } ?? fork.samples.count - 1) : fork.samples.count - 1
            var middle = Path()
            middle.addLines(fork.samples[...cut].map { view.screen($0.point) })
            context.stroke(middle, with: .color(Self.forkOrange.opacity(0.8)), lineWidth: 1.5)
            if cut < fork.samples.count - 1 {
                var back = Path()
                back.addLines(fork.samples[cut...].map { view.screen($0.point) })
                context.stroke(back, with: .color(.white.opacity(0.9)), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
            }
            for end in [fork.samples[0].point, fork.samples[fork.samples.count - 1].point] {
                let point = view.screen(end)
                let dot = Path(ellipseIn: CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10))
                context.fill(dot, with: .color(Self.forkOrange))
                context.stroke(dot, with: .color(.white), lineWidth: 1.5)
            }
        }
        guard editing else { return }
        for anchor in blueprint.forks.first?.path ?? [] {
            let point = view.screen(anchor)
            let dot = Path(ellipseIn: CGRect(x: point.x - 7, y: point.y - 7, width: 14, height: 14))
            context.fill(dot, with: .color(.white))
            context.stroke(dot, with: .color(Self.forkOrange), lineWidth: 2.5)
        }
    }
}
