import Foundation
import SwiftUI
import UIKit
import WARBLECore

/// A silhouette-first design tool for the next hull family. It deliberately
/// edits a recipe instead of Ships.json, so a promising shape can be explored
/// without changing the live fleet or the online wire data.
struct HullShapeLabView: View {
    let close: () -> Void

    @State private var recipe: HullShapeRecipe
    @State private var activePreset: HullShapePreset = .trailBike
    @State private var note: String?

    init(close: @escaping () -> Void) {
        self.close = close
        let saved = UserDefaults.standard.data(forKey: "warble.hullShapeLab.recipe")
            .flatMap { try? JSONDecoder().decode(HullShapeRecipe.self, from: $0) }
        _recipe = State(initialValue: saved ?? HullShapePreset.trailBike.recipe)
    }

    var body: some View {
        HStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                HullRecipeCanvas(recipe: recipe, tint: .cyan, large: true)
                    .ignoresSafeArea()
                    .accessibilityIdentifier("hull-shape-canvas")

                HStack(spacing: 8) {
                    labIcon("xmark", "Close") { close() }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("HULL SHAPE LAB")
                            .font(.display(16, weight: 700))
                            .tracking(2)
                        Text("bike → dune buggy silhouette study")
                            .font(.figure(10, weight: 600))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                }
                .padding(14)

                VStack(alignment: .leading, spacing: 4) {
                    Text("CURRENT DIRECTION")
                        .font(.figure(10, weight: 700))
                        .tracking(2)
                        .foregroundStyle(.white.opacity(0.55))
                    Text(activePreset.name.uppercased())
                        .font(.display(24, weight: 700))
                    Text("\(Int(recipe.rearWidth))u rear haunch · \(Int(recipe.noseLength))u nose")
                        .font(.figure(11, weight: 600))
                        .foregroundStyle(.white.opacity(0.65))
                }
                .padding(14)
                .background(.black.opacity(0.42), in: RoundedRectangle(cornerRadius: 12))
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    lookSheet
                    Divider().overlay(.white.opacity(0.15))
                    shapeControls
                    Divider().overlay(.white.opacity(0.15))
                    actionRow
                    if let note {
                        Text(note)
                            .font(.text(11))
                            .foregroundStyle(.cyan)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(14)
            }
            .frame(width: 340)
            .background(.white.opacity(0.05))
        }
        .background(Color(red: 0.024, green: 0.027, blue: 0.047).ignoresSafeArea())
        .foregroundStyle(.white)
        .tint(.cyan)
        .preferredColorScheme(.dark)
        .onChange(of: recipe) { _, _ in saveRecipe() }
    }

    private var lookSheet: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("LOOK SHEET")
            Text("Start with a stance, then push the sliders. The target is a planted rear, a readable steering nose, and enough open structure that it does not read as a jet or pebble.")
                .font(.text(11))
                .foregroundStyle(.white.opacity(0.68))

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(HullShapePreset.allCases) { preset in
                    Button {
                        activePreset = preset
                        recipe = preset.recipe
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HullRecipeCanvas(recipe: preset.recipe, tint: preset.tint)
                                .frame(height: 86)
                            Text(preset.name.uppercased())
                                .font(.display(11, weight: 700))
                                .lineLimit(1)
                            Text(preset.cue)
                                .font(.text(9))
                                .foregroundStyle(.white.opacity(0.58))
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                        .padding(7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(activePreset == preset ? preset.tint.opacity(0.18) : .white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(activePreset == preset ? preset.tint : .clear, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("hull-shape-preset-\(preset.rawValue)")
                }
            }
        }
    }

    private var shapeControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("SHAPE CONTROLS")
            sliderRow("NOSE LENGTH", value: $recipe.noseLength, range: 24 ... 36, suffix: "u")
            sliderRow("SHOULDER WIDTH", value: $recipe.shoulderWidth, range: 3 ... 9, suffix: "u")
            sliderRow("MID-BODY WIDTH", value: $recipe.midWidth, range: 5 ... 13, suffix: "u")
            sliderRow("RUNNER SPLAY", value: $recipe.runnerWidth, range: 10 ... 18, suffix: "u")
            sliderRow("REAR HAUNCH", value: $recipe.rearWidth, range: 13 ... 21, suffix: "u")
            sliderRow("TAIL CUT-IN", value: $recipe.rearCutWidth, range: 7 ... 16, suffix: "u")
            sliderRow("REAR DROP", value: $recipe.tailY, range: -22 ... -14, suffix: "u")
            sliderRow("SIDE RUNNER HEIGHT", value: $recipe.runnerY, range: -5 ... 6, suffix: "u")
        }
    }

    private var actionRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button("COPY OUTLINE", systemImage: "doc.on.doc") { copyOutline() }
                    .buttonStyle(.borderedProminent)
                    .tint(.cyan)
                    .foregroundStyle(.black)
                    .accessibilityIdentifier("hull-shape-copy")
                Button("RESET", systemImage: "arrow.counterclockwise") {
                    recipe = activePreset.recipe
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("hull-shape-reset")
            }
            Text("The copied outline is ready to paste into the silhouette section of Ships.json when you decide which direction is the new truth.")
                .font(.text(10))
                .foregroundStyle(.white.opacity(0.55))
        }
    }

    private func saveRecipe() {
        guard let data = try? JSONEncoder().encode(recipe) else { return }
        UserDefaults.standard.set(data, forKey: "warble.hullShapeLab.recipe")
    }

    private func copyOutline() {
        let points = recipe.outline.silhouette.map { point in
            "[\(format(point.x)), \(format(point.y))]"
        }.joined(separator: ",\n       ")
        UIPasteboard.general.string = "\"silhouette\": [\n       \(points)\n      ]"
        note = "Copied the current silhouette. It is still a design study; the live fleet is unchanged."
    }

    private func format(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(format: "%.1f", rounded)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.figure(11, weight: 700))
            .tracking(2)
            .foregroundStyle(.white.opacity(0.55))
    }

    private func sliderRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, suffix: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.figure(10, weight: 700)).tracking(1)
                Spacer()
                Text("\(Int(value.wrappedValue.rounded()))\(suffix)")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(.cyan)
            }
            Slider(value: value, in: range)
                .accessibilityIdentifier("hull-shape-\(title.lowercased().replacingOccurrences(of: " ", with: "-"))")
        }
    }

    private func labIcon(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .bold))
                .frame(width: 44, height: 44)
                .background(.white.opacity(0.12), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

private struct HullShapeRecipe: Codable, Equatable {
    var noseLength: Double
    var shoulderWidth: Double
    var midWidth: Double
    var runnerWidth: Double
    var rearWidth: Double
    var rearCutWidth: Double
    var tailY: Double
    var runnerY: Double

    var shoulderY: Double
    var midY: Double
    var rearY: Double

    var outline: HullOutline {
        let right: [SIMD2<Double>] = [
            SIMD2(0, noseLength),
            SIMD2(shoulderWidth, shoulderY),
            SIMD2(midWidth, midY),
            SIMD2(runnerWidth, runnerY),
            SIMD2(rearWidth, rearY),
            SIMD2(rearWidth * 0.96, tailY + 1),
            SIMD2(rearCutWidth, tailY),
            SIMD2(6.2, tailY + 2),
            SIMD2(0, tailY + 2)
        ]
        let left = right.dropFirst().dropLast().reversed().map { SIMD2(-$0.x, $0.y) }
        let details = [
            HullDetail([SIMD2(0, noseLength - 5), SIMD2(0, tailY + 5)], closed: false),
            HullDetail([SIMD2(-shoulderWidth, shoulderY - 2), SIMD2(-runnerWidth * 0.92, runnerY + 1), SIMD2(-rearWidth * 0.82, rearY - 3)], closed: false),
            HullDetail([SIMD2(shoulderWidth, shoulderY - 2), SIMD2(runnerWidth * 0.92, runnerY + 1), SIMD2(rearWidth * 0.82, rearY - 3)], closed: false)
        ]
        return HullOutline(silhouette: right + left, details: details)
    }

    static let trailBike = HullShapeRecipe(noseLength: 27, shoulderWidth: 7, midWidth: 10, runnerWidth: 14.5, rearWidth: 17, rearCutWidth: 12, tailY: -19, runnerY: 1, shoulderY: 20, midY: 11, rearY: -9)
    static let duneBuggy = HullShapeRecipe(noseLength: 25, shoulderWidth: 8, midWidth: 12, runnerWidth: 16, rearWidth: 19, rearCutWidth: 14, tailY: -18, runnerY: -1, shoulderY: 19, midY: 9, rearY: -10)
    static let snowRunner = HullShapeRecipe(noseLength: 30, shoulderWidth: 5.5, midWidth: 8, runnerWidth: 15, rearWidth: 16, rearCutWidth: 10, tailY: -20, runnerY: 0, shoulderY: 21, midY: 11, rearY: -11)
    static let scrambler = HullShapeRecipe(noseLength: 24, shoulderWidth: 8, midWidth: 11, runnerWidth: 16.5, rearWidth: 18, rearCutWidth: 13, tailY: -17, runnerY: -3, shoulderY: 18, midY: 8, rearY: -9)
}

private enum HullShapePreset: String, CaseIterable, Identifiable {
    case trailBike, duneBuggy, snowRunner, scrambler

    var id: String { rawValue }

    var name: String {
        switch self {
        case .trailBike: "Trail Bike"
        case .duneBuggy: "Dune Buggy"
        case .snowRunner: "Snow Runner"
        case .scrambler: "Scrambler"
        }
    }

    var cue: String {
        switch self {
        case .trailBike: "Narrow fork, planted hips"
        case .duneBuggy: "Broad cage, most utility"
        case .snowRunner: "Long nose, runner-led"
        case .scrambler: "Short, chunky, playful"
        }
    }

    var tint: Color {
        switch self {
        case .trailBike: .cyan
        case .duneBuggy: .orange
        case .snowRunner: .blue
        case .scrambler: .yellow
        }
    }

    var recipe: HullShapeRecipe {
        switch self {
        case .trailBike: .trailBike
        case .duneBuggy: .duneBuggy
        case .snowRunner: .snowRunner
        case .scrambler: .scrambler
        }
    }
}

private struct HullRecipeCanvas: View {
    let recipe: HullShapeRecipe
    let tint: Color
    var large = false

    var body: some View {
        Canvas { context, size in
            let envelope = HullOutline.envelope
            let scale = min(size.width / CGFloat(envelope.maxX - envelope.minX), size.height / CGFloat(envelope.maxY - envelope.minY)) * (large ? 0.78 : 0.7)
            let centre = CGPoint(x: size.width / 2, y: size.height / 2)
            func map(_ point: SIMD2<Double>) -> CGPoint {
                CGPoint(x: centre.x + CGFloat(point.x) * scale, y: centre.y - CGFloat(point.y) * scale)
            }

            var grid = Path()
            let gap: CGFloat = large ? 28 : 18
            for x in stride(from: centre.x.truncatingRemainder(dividingBy: gap), through: size.width, by: gap) {
                grid.move(to: CGPoint(x: x, y: 0))
                grid.addLine(to: CGPoint(x: x, y: size.height))
            }
            for y in stride(from: centre.y.truncatingRemainder(dividingBy: gap), through: size.height, by: gap) {
                grid.move(to: CGPoint(x: 0, y: y))
                grid.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.stroke(grid, with: .color(.white.opacity(0.08)), lineWidth: 0.6)

            let points = recipe.outline.silhouette.map(map)
            var body = Path()
            if let first = points.first {
                body.move(to: first)
                for point in points.dropFirst() { body.addLine(to: point) }
                body.closeSubpath()
            }
            context.fill(body, with: .color(tint.opacity(0.28)))
            context.stroke(body, with: .color(tint), lineWidth: large ? 2.2 : 1.2)

            for detail in recipe.outline.details {
                let points = detail.points.map(map)
                var line = Path()
                if let first = points.first {
                    line.move(to: first)
                    for point in points.dropFirst() { line.addLine(to: point) }
                    if detail.closed { line.closeSubpath() }
                }
                context.stroke(line, with: .color(.white.opacity(0.78)), lineWidth: large ? 1.2 : 0.8)
            }

            if large {
                let marker = map(SIMD2(0, recipe.noseLength))
                context.fill(Path(ellipseIn: CGRect(x: marker.x - 3, y: marker.y - 3, width: 6, height: 6)), with: .color(.white))
            }
        }
    }
}
