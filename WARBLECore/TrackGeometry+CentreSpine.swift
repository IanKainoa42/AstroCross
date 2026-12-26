import Foundation
import simd

extension TrackGeometry {
    /// Centre-spine island drawn along the road (builder preview and hit tests).
    public struct CentreSpinePolyline: Sendable {
        public var points: [SIMD2<Double>]
        /// Grind coping half-width in world units.
        public var grindHalf: Double
        public var sampleIndex: Int
    }

    public func centreSpinePolyline(islandIndex: Int) -> CentreSpinePolyline? {
        guard blueprint.islands.indices.contains(islandIndex) else { return nil }
        let island = blueprint.islands[islandIndex]
        guard island.isSpine, let mid = arcLength(of: island.at) else { return nil }
        let half = max(0.02, island.length / 2)
        let lead = min(Self.bermLead, half * 0.45)
        let extent = half + lead
        let steps = max(2, Int((2 * extent / Self.controlSpacing).rounded(.up)))
        var points: [SIMD2<Double>] = []
        var maxGrind = 0.0
        var midSample = 0
        for step in 0 ... steps {
            let arc = mid - extent + (2 * extent) * Double(step) / Double(steps)
            let index = sampleIndex(atArcLength: arc)
            if step == steps / 2 { midSample = index }
            guard spineFace.indices.contains(index), spineFace[index] > 0.01 else { continue }
            let sample = samples[index]
            let across = spineOffset.indices.contains(index) ? spineOffset[index] : island.across * (island.across >= 0 ? leftWidth[index] : rightWidth[index])
            points.append(sample.point + sample.normal * across)
            if spineGrind.indices.contains(index) {
                maxGrind = max(maxGrind, spineGrind[index])
            }
        }
        guard points.count >= 2 else { return nil }
        return CentreSpinePolyline(points: points, grindHalf: max(maxGrind, Self.spineTop(island)), sampleIndex: midSample)
    }

    /// The size ships race at by default: the sheet's yardstick.
    static let racingRadius = 1.3 * TrackConfiguration.unitShipRadius

    /// Half a spine's bar, the part a ship slides on: half a ship radius wide
    /// at the stock flat top (Ian's dial-in sheet).
    static func spineTop(_ island: TrackBlueprint.Island) -> Double {
        0.25 * racingRadius * min(0.85, max(0.15, island.grindZone ?? 0.55)) / 0.55
    }

    /// How far a spine reaches from its middle: 5 ship radii of slope each
    /// side at the stock width.
    static func spineHalf(_ island: TrackBlueprint.Island) -> Double {
        spineTop(island) + 5 * racingRadius * min(2, max(0.4, island.width / 0.2))
    }
}