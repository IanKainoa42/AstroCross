import SwiftUI
import WARBLECore

/// Undo and redo, and the whole-track tools that spice a layout up:
/// mirror, remix, random throws, a surprise jump, and the course-wide berm
/// and bunker passes.
extension TrackBuilderView {
    // MARK: - Undo

    /// Every change to the blueprint is a step, a slider or a drag's burst
    /// of changes one step. Saving hands the track a new id; that alone is
    /// not an edit.
    func recordEdit(from old: TrackBlueprint, to new: TrackBlueprint) {
        if let restored = restoring {
            restoring = nil
            if restored == new { return }
        }
        var same = old
        same.id = new.id
        same.origin = new.origin
        guard same != new else { return }
        history.record(from: old, to: new, at: Date.timeIntervalSinceReferenceDate)
    }

    func undo() {
        guard let previous = history.undo(from: blueprint) else { return }
        restore(previous)
        showToast("Undone")
    }

    func redo() {
        guard let next = history.redo(from: blueprint) else { return }
        restore(next)
        showToast("Redone")
    }

    /// Puts a snapshot back under the track's current id, so a save after
    /// an undo still lands on the same saved track.
    private func restore(_ snapshot: TrackBlueprint) {
        var restored = snapshot
        restored.id = blueprint.id
        restored.origin = blueprint.origin
        restoring = restored
        blueprint = restored
        // Selections are indices into what was there before.
        focusedRhythm = nil
        if !blueprint.pieces.contains(where: { $0.id == selectedPieceID }) {
            selectedPieceID = blueprint.pieces.first?.id
        }
        FeedbackCenter.shared.tap()
    }

    // MARK: - Toast

    func showToast(_ text: String) {
        toastID += 1
        let id = toastID
        withAnimation(.easeOut(duration: 0.15)) { toast = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            guard toastID == id else { return }
            withAnimation(.easeIn(duration: 0.25)) { toast = nil }
        }
    }

    @ViewBuilder
    var toastView: some View {
        if let toast {
            Text(toast)
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Capsule().fill(Color.black.opacity(0.85)))
                .overlay(Capsule().stroke(Color.cyan.opacity(0.6), lineWidth: 1))
                .padding(.bottom, 14)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .allowsHitTesting(false)
        }
    }

    // MARK: - Spice

    var spiceMenu: some View {
        Menu {
            Section("Shake it up") {
                Button { mirrorTrack() } label: {
                    Label("Mirror Track", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                }
                Button { remixTrack(intensity: 0.25) } label: {
                    Label("Remix · Subtle", systemImage: "dice")
                }
                Button { remixTrack(intensity: 0.7) } label: {
                    Label("Remix · Wild", systemImage: "tornado")
                }
            }
            Section("Jumps") {
                Button { dropRandomJump() } label: {
                    Label("Drop a Surprise Jump", systemImage: "figure.jumprope")
                }
                .disabled(solvedTrack == nil)
                Button { randomizeThrows() } label: {
                    Label("Randomize Every Throw", systemImage: "shuffle")
                }
                .disabled(blueprint.rhythms.isEmpty)
            }
            Section("Course") {
                Button { equipBermsEverywhere() } label: {
                    Label("Berms Round Every Corner", systemImage: "sparkles")
                }
                Button { equipInsideBunkers() } label: {
                    Label("Inside Bunkers on Every Corner", systemImage: "exclamationmark.triangle.fill")
                }
                Button(role: .destructive) { clearAllBerms() } label: {
                    Label("Clear All Berms", systemImage: "eraser")
                }
                .disabled(blueprint.berms.isEmpty)
            }
        } label: {
            Label("Spice It Up", systemImage: "flame.fill")
                .font(.system(size: 12, weight: .bold))
                .padding(.horizontal, 4)
                .frame(minHeight: 26)
        }
        .menuStyle(.button)
        .buttonStyle(.borderedProminent)
        .tint(.purple)
    }

    func mirrorTrack() {
        blueprint = blueprint.mirrored()
        focusedRhythm = nil
        FeedbackCenter.shared.tap()
        showToast("Mirrored · every left is a right now")
    }

    /// A few seeds until one still closes, so a remix never hands back a
    /// broken loop.
    func remixTrack(intensity: Double) {
        for _ in 0 ..< 24 {
            let remix = blueprint.remixed(seed: UInt64.random(in: 1 ... .max), intensity: intensity)
            guard TrackGeometry.validate(blueprint: remix) == nil else { continue }
            blueprint = remix
            FeedbackCenter.shared.tap()
            showToast(intensity > 0.5 ? "Wild remix · Undo if it's too much" : "Remixed · Undo to go back")
            return
        }
        showToast("No remix closed the loop · try again")
    }

    func randomizeThrows() {
        blueprint = blueprint.randomizingThrows(seed: UInt64.random(in: 1 ... .max))
        FeedbackCenter.shared.tap()
        showToast("Every throw re-aimed")
    }

    /// A double, triple or quad somewhere on the lap, aimed at random,
    /// opened on the map so it can be placed.
    func dropRandomJump() {
        guard let track = solvedTrack, track.totalLength > 2 else { return }
        let count = Int.random(in: 2 ... 4)
        let spacing = Double.random(in: 0.5 ... 0.9)
        let start = Double.random(in: 0 ..< track.totalLength)
        var rhythm = TrackBlueprint.Rhythm(
            pockets: (0 ..< count).map { track.spot(atArcLength: (start + Double($0) * spacing).truncatingRemainder(dividingBy: track.totalLength)) },
            startSide: Bool.random() ? .left : .right
        )
        rhythm.ensureThrowAims()
        var with = blueprint
        with.rhythms.append(rhythm)
        with = with.randomizingThrows(seed: UInt64.random(in: 1 ... .max))
        // Only the new jump's throws are random: the rest keep theirs.
        for index in blueprint.rhythms.indices { with.rhythms[index] = blueprint.rhythms[index] }
        blueprint = with
        tool = .jumps
        jumpMode = .move
        focusedRhythm = blueprint.rhythms.count - 1
        FeedbackCenter.shared.tap()
        showToast("Surprise \(count == 2 ? "double" : count == 3 ? "triple" : "quad") dropped · drag its pins")
    }
}
