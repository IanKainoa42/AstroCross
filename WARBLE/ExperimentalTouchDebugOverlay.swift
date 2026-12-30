import SwiftUI
import WARBLECore

struct ExperimentalDebugLogEntry: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let expiresAt: TimeInterval
}

/// Live HUD for gesture tuning; does not take touches.
struct ExperimentalTouchDebugOverlay: View {
    let left: ExperimentalFlickPadSample
    let right: ExperimentalFlickPadSample
    let torque: Double
    let thrust: Bool
    let gear: Int
    let log: [ExperimentalDebugLogEntry]
    let now: TimeInterval

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                padPanel(title: "Steer", sample: left, tint: .cyan)
                padPanel(title: "Gas", sample: right, tint: .green)
            }
            metricsRow
            logPanel
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    private var metricsRow: some View {
        HStack(spacing: 14) {
            metric("Steer", String(format: "%+.2f", torque))
            metric("Gas", thrust ? "ON" : "off")
            metric("Gear", gear == 0 ? "D" : "\(gear)")
        }
        .font(.system(size: 12, weight: .semibold, design: .monospaced))
        .foregroundStyle(.white.opacity(0.92))
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title.uppercased())
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white.opacity(0.55))
            Text(value)
        }
    }

    private func padPanel(title: String, sample: ExperimentalFlickPadSample, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(tint.opacity(0.9))
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(.black.opacity(0.42))
                PadTrailCanvas(sample: sample, tint: tint)
            }
            .frame(width: 108, height: 108)
            Text(sample.active ? fingerLine(sample) : "—")
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.75))
                .lineLimit(2)
        }
    }

    private func fingerLine(_ sample: ExperimentalFlickPadSample) -> String {
        let fx = Int(sample.fingerX.rounded())
        let fy = Int(sample.fingerY.rounded())
        let ax = Int(sample.anchorX.rounded())
        let ay = Int(sample.anchorY.rounded())
        return "f \(fx),\(fy)  a \(ax),\(ay)"
    }

    private var logPanel: some View {
        let visible = log.filter { $0.expiresAt > now }
        return VStack(alignment: .leading, spacing: 4) {
            Text("Gestures")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.yellow.opacity(0.9))
            if visible.isEmpty {
                Text("—")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.45))
            } else {
                ForEach(visible) { entry in
                    let fade = min(1, max(0, (entry.expiresAt - now) / 0.8))
                    Text(entry.text)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.yellow.opacity(0.35 + 0.65 * fade))
                }
            }
        }
        .padding(8)
        .frame(maxWidth: 320, alignment: .leading)
        .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct PadTrailCanvas: View {
    let sample: ExperimentalFlickPadSample
    let tint: Color

    var body: some View {
        Canvas { context, size in
            guard sample.active || !sample.trail.isEmpty else { return }
            let points = sample.trail.isEmpty
                ? [ExperimentalTrailPoint(x: sample.fingerX, y: sample.fingerY)]
                : sample.trail
            let xs = points.map(\.x) + [sample.anchorX, sample.fingerX]
            let ys = points.map(\.y) + [sample.anchorY, sample.fingerY]
            guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return }
            let pad: Double = 12
            let spanX = max(40, maxX - minX + pad * 2)
            let spanY = max(40, maxY - minY + pad * 2)
            let scale = min(Double(size.width) / spanX, Double(size.height) / spanY)
            func map(_ p: ExperimentalTrailPoint) -> CGPoint {
                CGPoint(
                    x: (p.x - minX + pad) * scale,
                    y: (p.y - minY + pad) * scale
                )
            }
            let anchor = map(ExperimentalTrailPoint(x: sample.anchorX, y: sample.anchorY))
            let finger = map(ExperimentalTrailPoint(x: sample.fingerX, y: sample.fingerY))
            var trailPath = Path()
            if let first = points.first {
                trailPath.move(to: map(first))
                for p in points.dropFirst() { trailPath.addLine(to: map(p)) }
            }
            context.stroke(trailPath, with: .color(tint.opacity(0.55)), lineWidth: 2)
            context.fill(Path(ellipseIn: CGRect(x: anchor.x - 4, y: anchor.y - 4, width: 8, height: 8)), with: .color(.white.opacity(0.85)))
            context.stroke(Path(ellipseIn: CGRect(x: anchor.x - 6, y: anchor.y - 6, width: 12, height: 12)), with: .color(tint), lineWidth: 1.5)
            context.fill(Path(ellipseIn: CGRect(x: finger.x - 5, y: finger.y - 5, width: 10, height: 10)), with: .color(tint))
        }
    }
}