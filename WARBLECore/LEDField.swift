import Foundation

/// The LED trails the scene draws where a ship rides a berm, a slope or an
/// inside ridge: one 0...1 level per lap sample per kind, lit under a ship and
/// fading behind it.
///
/// A lap has thousands of samples and a trail a few dozen alight. This keeps
/// the set of samples that are alight, so fading and redrawing visit those and
/// never the whole lap (the scene walked every sample of every kind each
/// frame, and redrew whole kinds from the lap's cells). The levels and which
/// cells draw are exactly what that walk found.
public struct LEDField: Sendable {
    public let kinds: Int
    public let count: Int
    private var levels: [[Float]]
    private var alight: [Set<Int>]

    public init(kinds: Int, count: Int) {
        self.kinds = kinds
        self.count = count
        levels = Array(repeating: Array(repeating: 0, count: count), count: kinds)
        alight = Array(repeating: [], count: kinds)
    }

    /// Level of `sample` for `kind`.
    public func level(_ kind: Int, _ sample: Int) -> Float { levels[kind][sample] }

    /// Samples currently above zero, for every kind.
    public var alightCount: Int { alight.reduce(0) { $0 + $1.count } }

    /// Lifts a sample to at least `level`; true when the result is bright enough to draw.
    @discardableResult
    public mutating func raise(_ kind: Int, _ sample: Int, to level: Float) -> Bool {
        let next = max(levels[kind][sample], level)
        levels[kind][sample] = next
        if next > 0 { alight[kind].insert(sample) }
        return next > Self.visible
    }

    /// Fades every lit sample by `amount`. Returns, per kind, whether any is still bright enough to draw.
    public mutating func fade(by amount: Float) -> [Bool] {
        var lit = Array(repeating: false, count: kinds)
        for kind in 0 ..< kinds {
            for sample in alight[kind] {
                let next = max(0, levels[kind][sample] - amount)
                levels[kind][sample] = next
                if next > Self.visible { lit[kind] = true }
                if next == 0 { alight[kind].remove(sample) }
            }
        }
        return lit
    }

    /// The segment starts `i` of `kind` that draw: where the level at `i` or at
    /// the next sample is above the draw threshold, in lap order.
    public func drawnSegments(_ kind: Int) -> [Int] {
        var starts: Set<Int> = []
        for sample in alight[kind] {
            if levels[kind][sample] > Self.visible {
                starts.insert(sample)
                starts.insert((sample + count - 1) % count)
            }
        }
        return starts.sorted()
    }

    /// The segment's level: the brighter of its two ends.
    public func segmentLevel(_ kind: Int, _ start: Int) -> Float {
        max(levels[kind][start], levels[kind][(start + 1) % count])
    }

    /// Below this a cell is not drawn.
    public static let visible: Float = 0.04
}
