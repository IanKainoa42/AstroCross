import Foundation
import simd

// MARK: - Supercross Rhythm Sections (3D Vertical Jumps)

extension TrackBlueprint {
    /// A 3D Supercross rhythm section: a sequence of vertical mounds spanning
    /// across the road (doubles, triples, quads, tabletops, whoops, or custom
    /// rhythm lanes). Ships launch off the concave-up takeoff lips, stretch
    /// or scrub their flight with the gas pad, pump speed off clean downside
    /// landings, and scrub speed if they case an up-face.
    public struct SupercrossRhythm: Codable, Equatable, Sendable {
        /// One mound/jump inside a rhythm section.
        public struct Mound: Codable, Equatable, Sendable {
            /// Distance along the lap from the previous mound's crest (0 for
            /// the first mound in the section).
            public var gap: Double
            /// Peak height above the base road, in ship radii.
            public var height: Double
            /// Total ramp footprint length (takeoff + landing, excluding
            /// tabletop plateau), in track units.
            public var length: Double
            /// Takeoff lip steepness scale (0.4 = mellow roller, 1.0 = stock
            /// Supercross kicker, 2.0 = steep big-air lip).
            public var takeoff: Double
            /// Landing downside steepness scale (0.4 = long forgiving catch,
            /// 1.0 = stock downside, 2.0 = steep drop).
            public var landing: Double
            /// Flat tabletop deck length at the crest, in track units (0 = peak).
            public var plateau: Double

            public static let gapRange: ClosedRange<Double> = 0.35 ... 2.2
            public static let heightRange: ClosedRange<Double> = 0.5 ... 5.0
            public static let lengthRange: ClosedRange<Double> = 0.3 ... 1.8
            public static let steepnessRange: ClosedRange<Double> = 0.4 ... 2.0
            public static let plateauRange: ClosedRange<Double> = 0.0 ... 1.6

            public init(
                gap: Double = 0.90,
                height: Double = 2.2,
                length: Double = 0.76,
                takeoff: Double = 1.0,
                landing: Double = 1.0,
                plateau: Double = 0
            ) {
                self.gap = gap
                self.height = height
                self.length = length
                self.takeoff = takeoff
                self.landing = landing
                self.plateau = plateau
            }

            public var clampedHeight: Double { min(Self.heightRange.upperBound, max(Self.heightRange.lowerBound, height.isFinite ? height : 2.2)) }
            public var clampedLength: Double { min(Self.lengthRange.upperBound, max(Self.lengthRange.lowerBound, length.isFinite ? length : 0.76)) }
            public var clampedTakeoff: Double { min(Self.steepnessRange.upperBound, max(Self.steepnessRange.lowerBound, takeoff.isFinite ? takeoff : 1.0)) }
            public var clampedLanding: Double { min(Self.steepnessRange.upperBound, max(Self.steepnessRange.lowerBound, landing.isFinite ? landing : 1.0)) }
            public var clampedPlateau: Double { min(Self.plateauRange.upperBound, max(Self.plateauRange.lowerBound, plateau.isFinite ? plateau : 0)) }
            public var clampedGap: Double { min(Self.gapRange.upperBound, max(Self.gapRange.lowerBound, gap.isFinite ? gap : 0.90)) }

            /// Arc length from takeoff foot to crest/plateau start.
            public var takeoffRun: Double {
                max(0.14, (clampedLength * 0.5) / clampedTakeoff.squareRoot())
            }

            /// Arc length from crest/plateau end to landing foot.
            public var landingRun: Double {
                max(0.16, (clampedLength * 0.5) / clampedLanding.squareRoot())
            }
        }

        /// One-tap Supercross rhythm templates for the Track Builder and tracks.
        public enum Preset: String, CaseIterable, Codable, Sendable, Identifiable {
            case double
            case triple
            case quad
            case tabletop
            case whoops
            case rhythmLane

            public var id: String { rawValue }

            public var title: String {
                switch self {
                case .double: "Double"
                case .triple: "Triple"
                case .quad: "Quad"
                case .tabletop: "Tabletop"
                case .whoops: "Whoops"
                case .rhythmLane: "6-Pack"
                }
            }

            public func mounds() -> [Mound] {
                switch self {
                case .double:
                    return [
                        Mound(gap: 0, height: 2.2, length: 0.76, takeoff: 1.0, landing: 1.0),
                        Mound(gap: 0.90, height: 2.2, length: 0.76, takeoff: 0.95, landing: 0.95),
                    ]
                case .triple:
                    return [
                        Mound(gap: 0, height: 2.35, length: 0.76, takeoff: 1.1, landing: 1.0),
                        Mound(gap: 0.90, height: 2.0, length: 0.72, takeoff: 1.0, landing: 1.0),
                        Mound(gap: 0.90, height: 2.35, length: 0.78, takeoff: 0.95, landing: 0.90),
                    ]
                case .quad:
                    return [
                        Mound(gap: 0, height: 2.5, length: 0.76, takeoff: 1.2, landing: 1.0),
                        Mound(gap: 0.88, height: 2.05, length: 0.72, takeoff: 1.05, landing: 1.0),
                        Mound(gap: 0.88, height: 2.05, length: 0.72, takeoff: 1.05, landing: 1.0),
                        Mound(gap: 0.88, height: 2.45, length: 0.80, takeoff: 0.95, landing: 0.88),
                    ]
                case .tabletop:
                    return [
                        Mound(gap: 0, height: 2.5, length: 0.78, takeoff: 1.1, landing: 0.95, plateau: 0.72),
                    ]
                case .whoops:
                    return (0 ..< 6).map { index in
                        Mound(gap: index == 0 ? 0 : 0.44, height: 1.25, length: 0.44, takeoff: 0.85, landing: 0.85)
                    }
                case .rhythmLane:
                    return (0 ..< 6).map { index in
                        Mound(
                            gap: index == 0 ? 0 : 0.90,
                            height: index == 0 || index == 5 ? 2.35 : 2.15,
                            length: 0.76,
                            takeoff: index == 0 ? 1.1 : 1.02,
                            landing: index == 5 ? 0.9 : 1.0
                        )
                    }
                }
            }
        }

        /// Where the first mound's crest sits along the lap.
        public var at: Spot
        /// Individual mounds in lap order (at least one).
        public var mounds: [Mound]

        public static let maximumMounds = 10

        public init(at: Spot, mounds: [Mound]) {
            self.at = at
            self.mounds = mounds.isEmpty ? Preset.double.mounds() : mounds
        }

        public init(at: Spot, preset: Preset) {
            self.at = at
            self.mounds = preset.mounds()
        }

        public static func preset(_ preset: Preset, at spot: Spot) -> SupercrossRhythm {
            SupercrossRhythm(at: spot, preset: preset)
        }

        /// Human-readable summary of this section's layout.
        public var title: String {
            if mounds.count == 1 {
                return mounds[0].clampedPlateau > 0.1 ? "Tabletop" : "Single"
            }
            if mounds.count >= 5, averageGap < 0.55, averageHeight < 1.6 {
                return "Whoops (\(mounds.count))"
            }
            switch mounds.count {
            case 2: return "Double"
            case 3: return "Triple"
            case 4: return "Quad"
            default: return "\(mounds.count)-Hump Rhythm"
            }
        }

        public var averageHeight: Double {
            guard !mounds.isEmpty else { return 2.2 }
            return mounds.map(\.clampedHeight).reduce(0, +) / Double(mounds.count)
        }

        public var averageGap: Double {
            guard mounds.count > 1 else { return 0.9 }
            return mounds.dropFirst().map(\.clampedGap).reduce(0, +) / Double(mounds.count - 1)
        }

        public var averageTakeoff: Double {
            guard !mounds.isEmpty else { return 1.0 }
            return mounds.map(\.clampedTakeoff).reduce(0, +) / Double(mounds.count)
        }

        public var averageLanding: Double {
            guard !mounds.isEmpty else { return 1.0 }
            return mounds.map(\.clampedLanding).reduce(0, +) / Double(mounds.count)
        }

        /// Total arc span from the first mound's takeoff foot to the last mound's landing foot.
        public var totalSpan: Double {
            guard let first = mounds.first, let last = mounds.last else { return 0 }
            let gaps = mounds.dropFirst().map(\.clampedGap).reduce(0, +)
            return first.takeoffRun + first.clampedPlateau * 0.5 + gaps + last.clampedPlateau * 0.5 + last.landingRun
        }

        public mutating func applyPreset(_ preset: Preset) {
            mounds = preset.mounds()
        }

        public mutating func appendMound() {
            guard mounds.count < Self.maximumMounds else { return }
            let template = mounds.last ?? Mound()
            let gap = mounds.count > 1 ? template.clampedGap : 0.90
            mounds.append(Mound(
                gap: gap,
                height: template.clampedHeight,
                length: template.clampedLength,
                takeoff: template.clampedTakeoff,
                landing: template.clampedLanding,
                plateau: 0
            ))
        }

        public mutating func removeMound(at index: Int) {
            guard mounds.count > 1, mounds.indices.contains(index) else { return }
            mounds.remove(at: index)
            if !mounds.isEmpty { mounds[0].gap = 0 }
        }

        public mutating func setSectionHeight(_ value: Double) {
            let clamped = min(Mound.heightRange.upperBound, max(Mound.heightRange.lowerBound, value))
            let current = max(0.1, averageHeight)
            let ratio = clamped / current
            for i in mounds.indices {
                mounds[i].height = min(Mound.heightRange.upperBound, max(Mound.heightRange.lowerBound, mounds[i].clampedHeight * ratio))
            }
        }

        public mutating func setSectionGap(_ value: Double) {
            guard mounds.count > 1 else { return }
            let clamped = min(Mound.gapRange.upperBound, max(Mound.gapRange.lowerBound, value))
            let current = max(0.1, averageGap)
            let ratio = clamped / current
            for i in 1 ..< mounds.count {
                mounds[i].gap = min(Mound.gapRange.upperBound, max(Mound.gapRange.lowerBound, mounds[i].clampedGap * ratio))
            }
        }

        public mutating func setSectionTakeoff(_ value: Double) {
            let clamped = min(Mound.steepnessRange.upperBound, max(Mound.steepnessRange.lowerBound, value))
            for i in mounds.indices { mounds[i].takeoff = clamped }
        }

        public mutating func setSectionLanding(_ value: Double) {
            let clamped = min(Mound.steepnessRange.upperBound, max(Mound.steepnessRange.lowerBound, value))
            for i in mounds.indices { mounds[i].landing = clamped }
        }
    }
}

// MARK: - Profile Evaluation

/// Exact C¹-continuous Supercross mound cross-section: concave-up kicker lip
/// into a smooth rounded crest (or flat tabletop plateau) and a steep catch
/// downside curving smoothly back onto flat tarmac.
public enum SupercrossProfile {
    /// Peak-slope position on the takeoff face (0 = foot, 1 = crest).
    /// Near the middle of each face, so a jump is one round swell with no edge
    /// at its top (Ian 2027-01-01: "less rigid and pointy and more ... like
    /// smooth"). The steepest slope, `2 * height / run`, does not read it.
    public static let takeoffBreak = 0.62
    /// Peak-slope position on the landing downside (0 = crest, 1 = foot).
    public static let landingBreak = 0.42

    public struct Sample: Sendable {
        /// Height above the base road, in ship radii.
        public var height: Double
        /// Slope along the road, in ship radii per track unit.
        public var slope: Double
        /// True while on the flat top of a tabletop plateau.
        public var onPlateau: Bool
    }

    /// Evaluates one mound at signed arc offset `delta` from its crest.
    public static func evaluate(delta: Double, mound: TrackBlueprint.SupercrossRhythm.Mound) -> Sample {
        let height = mound.clampedHeight
        let halfPlateau = mound.clampedPlateau * 0.5
        if abs(delta) <= halfPlateau {
            return Sample(height: height, slope: 0, onPlateau: halfPlateau > 1e-4)
        }
        if delta < -halfPlateau {
            let run = mound.takeoffRun
            let x = delta + halfPlateau + run
            guard x > 0, x < run else { return Sample(height: 0, slope: 0, onPlateau: false) }
            let u = x / run
            let c = takeoffBreak
            let f: Double
            let dfdu: Double
            if u <= c {
                f = (u * u) / c
                dfdu = (2 * u) / c
            } else {
                let r = 1 - u
                f = 1 - (r * r) / (1 - c)
                dfdu = (2 * r) / (1 - c)
            }
            return Sample(height: height * f, slope: height * dfdu / run, onPlateau: false)
        } else {
            let run = mound.landingRun
            let x = delta - halfPlateau
            guard x > 0, x < run else { return Sample(height: 0, slope: 0, onPlateau: false) }
            let v = x / run
            let c = landingBreak
            let f: Double
            let dfdv: Double
            if v <= c {
                f = 1 - (v * v) / c
                dfdv = -(2 * v) / c
            } else {
                let r = 1 - v
                f = (r * r) / (1 - c)
                dfdv = -(2 * r) / (1 - c)
            }
            return Sample(height: height * f, slope: height * dfdv / run, onPlateau: false)
        }
    }
}

// MARK: - Airborne State & Callouts

/// A ship launched vertically off a Supercross mound lip. Height is measured
/// above the track's base road in world units; verticalSpeed is world units/s.
public struct JumpAirborne: Equatable, Sendable {
    public var height: Double
    public var verticalSpeed: Double
    public var peak: Double
    /// Section and mound index where this jump launched (-1 if unknown, e.g. from wire).
    public var takeoffSection: Int
    public var takeoffMound: Int
    /// Arc length where the jump launched, for scoring cleared mounds.
    public var takeoffArc: Double

    public init(
        height: Double,
        verticalSpeed: Double,
        peak: Double? = nil,
        takeoffSection: Int = -1,
        takeoffMound: Int = -1,
        takeoffArc: Double = 0
    ) {
        self.height = height
        self.verticalSpeed = verticalSpeed
        self.peak = peak ?? height
        self.takeoffSection = takeoffSection
        self.takeoffMound = takeoffMound
        self.takeoffArc = takeoffArc
    }
}

/// Short-lived landing feedback tag (rendered in 3D/HUD, not sent on the wire).
public struct JumpCallout: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case clean = "CLEAN"
        case double = "DOUBLE"
        case triple = "TRIPLE"
        case quad = "QUAD"
        case monster = "MONSTER"
        case tabletop = "TABLETOP"
        case cased = "CASED"
    }

    public var kind: Kind
    public var timer: Double

    public init(kind: Kind, timer: Double = 1.15) {
        self.kind = kind
        self.timer = timer
    }
}

// MARK: - TrackGeometry Laying & Queries

extension TrackGeometry {
    static func laySupercrossMounds(
        _ sections: [TrackBlueprint.SupercrossRhythm],
        arc laidArc: (TrackBlueprint.Spot) -> Double?,
        samples: [Sample],
        running: Double,
        laidLength: Double,
        sampleAtLaid: (Double) -> Int
    ) -> (height: [Double], slope: [Double], plateau: [Bool], owner: [Int], crests: [MoundCrest]) {
        let count = samples.count
        guard !sections.isEmpty, count > 0, running > 0, laidLength > 0 else {
            return (
                Array(repeating: 0, count: count),
                Array(repeating: 0, count: count),
                Array(repeating: false, count: count),
                Array(repeating: -1, count: count),
                []
            )
        }
        let scale = running / laidLength
        var height = Array(repeating: 0.0, count: count)
        var slope = Array(repeating: 0.0, count: count)
        var plateau = Array(repeating: false, count: count)
        var owner = Array(repeating: -1, count: count)
        var crests: [MoundCrest] = []

        func wrapArc(_ s: Double) -> Double {
            let r = s.truncatingRemainder(dividingBy: running)
            return r < 0 ? r + running : r
        }

        for (sectionIndex, section) in sections.enumerated() {
            guard let startLaid = laidArc(section.at) else { continue }
            var cursor = startLaid * scale
            for (moundIndex, mound) in section.mounds.enumerated() {
                if moundIndex > 0 { cursor += mound.clampedGap }
                let crestArc = wrapArc(cursor)
                let crestSample = sampleAtLaid(wrapArc(cursor) / scale)
                let halfPlateau = mound.clampedPlateau * 0.5
                let takeoffRun = mound.takeoffRun
                let landingRun = mound.landingRun
                let lipArc = wrapArc(crestArc - halfPlateau - takeoffRun * (1 - SupercrossProfile.takeoffBreak))
                let crestID = crests.count
                crests.append(MoundCrest(
                    section: sectionIndex,
                    mound: moundIndex,
                    sampleIndex: crestSample,
                    arcLength: crestArc,
                    height: mound.clampedHeight,
                    plateau: mound.clampedPlateau,
                    startArc: wrapArc(crestArc - halfPlateau - takeoffRun),
                    endArc: wrapArc(crestArc + halfPlateau + landingRun),
                    lipArc: lipArc
                ))

                let reach = halfPlateau + max(takeoffRun, landingRun) + 0.05
                for i in 0 ..< count {
                    var delta = samples[i].arcLength - crestArc
                    if delta > running * 0.5 { delta -= running }
                    if delta < -running * 0.5 { delta += running }
                    guard abs(delta) <= reach else { continue }
                    let evaluated = SupercrossProfile.evaluate(delta: delta, mound: mound)
                    guard evaluated.height > 1e-6 else { continue }
                    if evaluated.height > height[i] {
                        height[i] = evaluated.height
                        slope[i] = evaluated.slope
                        plateau[i] = evaluated.onPlateau
                        owner[i] = crestID
                    }
                }
            }
        }
        return (height, slope, plateau, owner, crests)
    }

    /// Interpolated Supercross mound state at any arc length along the lap.
    public func moundSample(atArcLength arc: Double) -> (height: Double, slope: Double, onPlateau: Bool, owner: Int) {
        guard hasSupercrossMounds, !samples.isEmpty, totalLength > 0 else {
            return (0, 0, false, -1)
        }
        var wrapped = arc.truncatingRemainder(dividingBy: totalLength)
        if wrapped < 0 { wrapped += totalLength }
        let i = sampleIndex(atArcLength: wrapped)
        let count = samples.count
        let next = (i + 1) % count
        let len = max(segmentLength[i], 1e-9)
        var step = wrapped - samples[i].arcLength
        if step < -totalLength * 0.5 { step += totalLength }
        let t = min(1, max(0, step / len))
        let h = moundHeight[i] * (1 - t) + moundHeight[next] * t
        let s = moundSlope[i] * (1 - t) + moundSlope[next] * t
        let plat = t < 0.5 ? moundPlateau[i] : moundPlateau[next]
        let own = moundHeight[i] >= moundHeight[next] ? moundOwner[i] : moundOwner[next]
        return (h, s, plat, own)
    }
}
