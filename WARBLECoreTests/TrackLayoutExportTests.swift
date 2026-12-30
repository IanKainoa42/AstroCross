import Foundation
import Testing
import simd
@testable import WARBLECore

/// Renders every built-in centreline to SVG for layout review (before/after redesign).
enum TrackLayoutSVG {
    static func render(_ blueprint: TrackBlueprint) -> String {
        let sketch = TrackGeometry.sketch(blueprint: blueprint)
        var low = SIMD2<Double>(repeating: .infinity)
        var high = SIMD2<Double>(repeating: -.infinity)
        for piece in sketch.pieces {
            for p in piece.points {
                low = simd_min(low, p)
                high = simd_max(high, p)
            }
        }
        low = simd_min(low, sketch.end)
        high = simd_max(high, sketch.end)
        let pad = 0.4
        low -= SIMD2<Double>(repeating: pad)
        high += SIMD2<Double>(repeating: pad)
        let w = high.x - low.x
        let h = high.y - low.y
        let scale = min(900 / w, 900 / h)
        func pt(_ p: SIMD2<Double>) -> String {
            let x = (p.x - low.x) * scale
            let y = (high.y - p.y) * scale
            return String(format: "%.2f,%.2f", x, y)
        }
        var paths: [String] = []
        for piece in sketch.pieces {
            guard let first = piece.points.first else { continue }
            var d = "M \(pt(first))"
            for p in piece.points.dropFirst() { d += " L \(pt(p))" }
            paths.append("<path d=\"\(d)\" fill=\"none\" stroke=\"#3dd6c3\" stroke-width=\"2\" opacity=\"0.9\"/>")
        }
        let start = pt(.zero).split(separator: ",")
        if start.count == 2 {
            paths.append("<circle cx=\"\(start[0])\" cy=\"\(start[1])\" r=\"4\" fill=\"#ff6b6b\"/>")
        }
        return """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 \(w * scale) \(h * scale)" width="\(Int(w * scale))" height="\(Int(h * scale))">
        <rect width="100%" height="100%" fill="#0d1117"/>
        \(paths.joined(separator: "\n"))
        <text x="8" y="20" fill="#8b949e" font-family="system-ui" font-size="14">\(blueprint.name) · \(blueprint.id)</text>
        </svg>
        """
    }

    static func writeAll(to directory: URL, blueprints: [TrackBlueprint]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for bp in blueprints.sorted(by: { $0.id < $1.id }) {
            let url = directory.appendingPathComponent("\(bp.id).svg")
            try render(bp).write(to: url, atomically: true, encoding: .utf8)
        }
        let grid = compositeGrid(blueprints: blueprints, columns: 6)
        try grid.write(to: directory.appendingPathComponent("_overview.svg"), atomically: true, encoding: .utf8)
    }

    private static func compositeGrid(blueprints: [TrackBlueprint], columns: Int) -> String {
        let sorted = blueprints.sorted { $0.id < $1.id }
        let cell = 220
        let rows = (sorted.count + columns - 1) / columns
        let width = columns * cell
        let height = rows * cell
        var tiles: [String] = []
        for (i, bp) in sorted.enumerated() {
            let col = i % columns
            let row = i / columns
            let inner = render(bp)
            let embedded = inner
                .replacingOccurrences(of: "<svg ", with: "<svg x=\"\(col * cell)\" y=\"\(row * cell)\" width=\"\(cell)\" height=\"\(cell)\" preserveAspectRatio=\"xMidYMid meet\" ")
            tiles.append(embedded.replacingOccurrences(of: "<?xml version=\"1.0\"?>", with: ""))
        }
        return """
        <svg xmlns="http://www.w3.org/2000/svg" width="\(width)" height="\(height)" viewBox="0 0 \(width) \(height)">
        <rect width="100%" height="100%" fill="#161b22"/>
        \(tiles.joined(separator: "\n"))
        </svg>
        """
    }
}

@Suite("Track layout export") struct TrackLayoutExportTests {
    @Test func exportTrackLayoutSVGs() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let out = root.appendingPathComponent("docs/track-layouts/after")
        try TrackLayoutSVG.writeAll(to: out, blueprints: TrackCatalog.builtInBlueprints)
    }
}