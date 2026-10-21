import Foundation

/// How far each rail has been pushed out, per sample. Rails only ever move
/// outward, and only so far, so a race can bend a track but never close it.
public struct RailDeformation: Equatable, Sendable {
    public private(set) var left: [Double]
    public private(set) var right: [Double]
    /// Bumped on every change, so the renderer redraws rails only when one moved.
    public private(set) var revision: UInt64 = 0

    public init(sampleCount: Int) {
        left = Array(repeating: 0, count: sampleCount)
        right = Array(repeating: 0, count: sampleCount)
    }

    /// Rails exactly as another board has them, for a guest drawing the
    /// host's dents.
    public init(left: [Double], right: [Double], revision: UInt64) {
        self.left = left
        self.right = right
        self.revision = revision
    }

    public func amount(_ side: RailSide, at index: Int) -> Double {
        let values = side == .left ? left : right
        return values.indices.contains(index) ? values[index] : 0
    }

    public var deepest: Double { max(left.max() ?? 0, right.max() ?? 0) }

    /// Dents the rail outward around `centre`, `depth` at the middle and
    /// easing to nothing `radius` of arc length either side.
    public mutating func bend(
        _ side: RailSide,
        around centre: Int,
        by depth: Double,
        radius: Double,
        cap: Double,
        track: TrackGeometry
    ) {
        guard depth > 0, radius > 0, left.count == track.samples.count else { return }
        switch side {
        case .left: Self.spread(&left, centre: centre, depth: depth, radius: radius, cap: cap, track: track)
        case .right: Self.spread(&right, centre: centre, depth: depth, radius: radius, cap: cap, track: track)
        }
        revision &+= 1
    }

    private static func spread(
        _ rail: inout [Double],
        centre: Int,
        depth: Double,
        radius: Double,
        cap: Double,
        track: TrackGeometry
    ) {
        let count = rail.count
        let samples = track.samples
        let centreArc = samples[centre].arcLength
        let total = track.totalLength
        let span = Int((radius / (track.segmentLength.first ?? 0.05)).rounded(.up)) + 2
        for step in -span ... span {
            let index = (centre + step % count + count) % count
            let direct = abs(samples[index].arcLength - centreArc)
            let distance = min(direct, total - direct)
            guard distance < radius else { continue }
            let t = distance / radius
            let falloff = 1 - t * t * (3 - 2 * t)
            let target = min(cap, rail[index] + depth * falloff)
            rail[index] = max(rail[index], target)
        }
    }
}

/// Dynamic gravity ruts cut into the tarmac by ships racing over multiple laps.
/// Discretized into lateral bins across each sample's width.
public struct TrackRutMap: Equatable, Sendable {
    public static let binCount = 21
    public static let centerBin = 10

    public let sampleCount: Int
    /// Wear level per sample and bin, stored as a flat array of size `sampleCount * binCount`.
    public private(set) var wear: [Float]
    public private(set) var revision: UInt64 = 0

    public init(sampleCount: Int) {
        self.sampleCount = max(1, sampleCount)
        self.wear = Array(repeating: 0, count: max(1, sampleCount * Self.binCount))
    }

    public init(sampleCount: Int, wear: [Float], revision: UInt64) {
        self.sampleCount = max(1, sampleCount)
        self.wear = wear
        self.revision = revision
    }

    public func wear(at sampleIndex: Int, bin: Int) -> Double {
        guard sampleIndex >= 0, sampleIndex < sampleCount, bin >= 0, bin < Self.binCount else { return 0 }
        return Double(wear[sampleIndex * Self.binCount + bin])
    }

    /// Lateral normalized offset u in [-1, 1] to bin index in [0, 20]
    public static func binIndex(forNormalizedOffset u: Double) -> Int {
        let clamped = max(-1.0, min(1.0, u))
        let bin = Int(((clamped + 1.0) / 2.0 * Double(binCount - 1)).rounded())
        return max(0, min(binCount - 1, bin))
    }

    /// Normalized offset u in [-1, 1] for bin index
    public static func normalizedOffset(forBin bin: Int) -> Double {
        Double(bin) / Double(binCount - 1) * 2.0 - 1.0
    }

    /// Press wear into a sample at normalized lateral offset u in [-1, 1].
    ///
    /// The groove is `radius` bins to a side, wide enough for a whole hull.
    /// The tarmac is soft: whatever wear stands just outside the fresh line,
    /// out to three radii, is pushed back by `melt` of what went in, so a
    /// line flown beside an old rut drags that rut over instead of cutting a
    /// second lane next to it. Only lines a good part of the road apart
    /// stand as separate ruts.
    public mutating func deposit(
        around sampleIndex: Int,
        normalizedOffset u: Double,
        amount: Double,
        radius: Double = 2.5,
        melt: Double = 0.35
    ) {
        guard sampleIndex >= 0, sampleIndex < sampleCount, amount > 0 else { return }
        let clamped = max(-1.0, min(1.0, u))
        let center = (clamped + 1.0) / 2.0 * Double(Self.binCount - 1)
        let baseIndex = sampleIndex * Self.binCount
        let reach = max(1.0, radius)
        let meltReach = reach * 3

        var changed = false
        for b in 0 ..< Self.binCount {
            let distance = abs(Double(b) - center)
            guard distance <= meltReach else { continue }
            let idx = baseIndex + b
            let current = wear[idx]
            let updated: Float
            if distance <= reach {
                let t = distance / (reach + 0.5)
                updated = min(1.5, current + Float(amount * (1 - t * t)))
            } else {
                guard current > 0 else { continue }
                let fade = 1 - (distance - reach) / (meltReach - reach)
                updated = max(0, current - Float(amount * melt * fade))
            }
            if updated != current {
                wear[idx] = updated
                changed = true
            }
        }
        if changed {
            revision &+= 1
        }
    }

    /// One rut across a sample: where its middle sits and how deep it is.
    public struct Lane: Equatable, Sendable {
        public var centerOffset: Double
        public var wear: Double

        public init(centerOffset: Double, wear: Double) {
            self.centerOffset = centerOffset
            self.wear = wear
        }
    }

    /// The ruts across one sample, left rail to right: each unbroken run of
    /// worn bins is one lane, centred on the weight of its wear.
    public func lanes(at sampleIndex: Int, threshold: Double = 0.05) -> [Lane] {
        guard sampleIndex >= 0, sampleIndex < sampleCount else { return [] }
        let baseIndex = sampleIndex * Self.binCount
        var lanes: [Lane] = []
        var weight = 0.0, moment = 0.0, peak = 0.0
        func close() {
            if peak > threshold { lanes.append(Lane(centerOffset: moment / weight, wear: peak)) }
            weight = 0; moment = 0; peak = 0
        }
        for b in 0 ..< Self.binCount {
            let w = Double(wear[baseIndex + b])
            if w > 0.02 {
                weight += w
                moment += w * Self.normalizedOffset(forBin: b)
                peak = max(peak, w)
            } else if weight > 0 {
                close()
            }
        }
        if weight > 0 { close() }
        return lanes
    }

    /// The rut a ship at `u` is in or on the lip of: its depth and the
    /// normalized offset of its middle. `reach` is how far, in bins, the
    /// groove's pull extends from its middle.
    public func rutChannel(at sampleIndex: Int, normalizedOffset u: Double, reach: Double = 3.5) -> (wear: Double, centerOffset: Double)? {
        let binWidth = 2.0 / Double(Self.binCount - 1)
        let near = lanes(at: sampleIndex)
            .filter { abs($0.centerOffset - u) <= reach * binWidth }
            .min { abs($0.centerOffset - u) < abs($1.centerOffset - u) }
        return near.map { (wear: $0.wear, centerOffset: $0.centerOffset) }
    }
}
