import SwiftUI
import UniformTypeIdentifiers
import simd
import WARBLECore

/// A track as a JSON file, for the exporter.
struct TrackFile: FileDocument {
    static let readableContentTypes: [UTType] = [.json]

    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// A track that will not close, drawn as far as it goes: the pieces laid
/// end to end, flex straights dashed, and a red gap from where the road
/// stops back to the start line -- so the pilot can see what to fix
/// rather than work it out. Tap a piece to select it.
struct OpenLoopSketch: View {
    let blueprint: TrackBlueprint
    @Binding var selectedPieceID: UUID?

    var body: some View {
        let sketch = TrackGeometry.sketch(blueprint: blueprint)
        GeometryReader { proxy in
            let fit = Fit(sketch: sketch, size: proxy.size)
            Canvas { context, _ in
                for (index, piece) in sketch.pieces.enumerated() {
                    var path = Path()
                    path.addLines(piece.points.map(fit.screen))
                    let selected = blueprint.pieces.indices.contains(index) && blueprint.pieces[index].id == selectedPieceID
                    let width = max(3, CGFloat(piece.halfWidth * 2 * fit.scale))
                    context.stroke(path, with: .color(selected ? .cyan.opacity(0.55) : .white.opacity(0.16)),
                                   style: StrokeStyle(lineWidth: width, lineCap: .butt, lineJoin: .round))
                    context.stroke(path, with: .color(piece.isFlex ? .yellow.opacity(0.9) : .white.opacity(0.7)),
                                   style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: piece.isFlex ? [5, 4] : []))
                }
                var gap = Path()
                gap.move(to: fit.screen(sketch.end))
                gap.addLine(to: fit.screen(.zero))
                context.stroke(gap, with: .color(.red), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [6, 5]))
                let start = fit.screen(.zero)
                context.fill(Path(ellipseIn: CGRect(x: start.x - 6, y: start.y - 6, width: 12, height: 12)), with: .color(.green))
                let end = fit.screen(sketch.end)
                context.fill(Path(ellipseIn: CGRect(x: end.x - 6, y: end.y - 6, width: 12, height: 12)), with: .color(.red))
            }
            .contentShape(Rectangle())
            .onTapGesture { location in
                var best: (index: Int, distance: CGFloat)?
                for (index, piece) in sketch.pieces.enumerated() {
                    for point in piece.points {
                        let screen = fit.screen(point)
                        let distance = hypot(screen.x - location.x, screen.y - location.y)
                        if distance < (best?.distance ?? 44) { best = (index, distance) }
                    }
                }
                if let best, blueprint.pieces.indices.contains(best.index) {
                    selectedPieceID = blueprint.pieces[best.index].id
                }
            }
        }
    }

    /// The whole sketch, gap included, fitted to the pane with y up.
    private struct Fit {
        let scale: Double
        let centre: SIMD2<Double>
        let middle: CGPoint

        init(sketch: (pieces: [TrackGeometry.SketchPiece], end: SIMD2<Double>), size: CGSize) {
            var low = SIMD2<Double>(0, 0)
            var high = SIMD2<Double>(0, 0)
            for piece in sketch.pieces {
                for point in piece.points {
                    low = simd_min(low, point - piece.halfWidth)
                    high = simd_max(high, point + piece.halfWidth)
                }
            }
            low = simd_min(low, sketch.end)
            high = simd_max(high, sketch.end)
            let span = simd_max(high - low, SIMD2(0.5, 0.5))
            // Room for the tool bar on top and the legend underneath.
            let room = CGSize(width: max(40, size.width - 40), height: max(40, size.height - 170))
            scale = min(Double(room.width) / span.x, Double(room.height) / span.y)
            centre = (low + high) / 2
            middle = CGPoint(x: size.width / 2, y: size.height / 2 - 10)
        }

        func screen(_ point: SIMD2<Double>) -> CGPoint {
            CGPoint(x: middle.x + CGFloat((point.x - centre.x) * scale),
                    y: middle.y - CGFloat((point.y - centre.y) * scale))
        }
    }
}
