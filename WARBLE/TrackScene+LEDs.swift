import WARBLECore
import SpriteKit
import UIKit
import simd

extension TrackScene {
    func buildLEDs() {
        let count = track.samples.count
        ledField = LEDField(kinds: LED.allCases.count, count: count)
        ledOffset = Array(repeating: 0, count: count)
        ledLane = Array(repeating: 0, count: count)
        ledDots = Array(repeating: false, count: count)
        for (i, _) in marks(0 ..< count, every: Self.ledDotSpacing) { ledDots[i] = true }
        ledNodes = LED.allCases.map { kind in
            (0 ..< Self.ledBuckets).map { bucket in
                (0 ..< TrackGeometry.tierLimit).map { tier in
                    let node = SKShapeNode()
                    let colour = Self.ledColours[kind.rawValue]
                    let level = CGFloat(bucket + 1) / CGFloat(Self.ledBuckets)
                    // Plain alpha, not additive: stacked glow washed to white.
                    node.fillColor = colour.withAlphaComponent(0.25 + 0.4 * level)
                    node.strokeColor = colour.withAlphaComponent(0.35 + 0.65 * level)
                    node.lineWidth = stroke(0.006 + 0.004 * Double(level), atLeast: 0.8 + level)
                    node.lineJoin = .round
                    let base: CGFloat = kind == .slope ? 0.75 : (kind == .centre || kind == .spine) ? 1.6 : 4.3
                    node.zPosition = base + CGFloat(bucket) * 0.001 + Self.lift(tier)
                    node.isHidden = true
                    trackLayer.addChild(node)
                    return node
                }
            }
        }
        ledWasLit = false
    }

    /// Lights what each ship is riding, fades the rest, and redraws the lit
    /// cells. Intensity is the push the ship is getting: berm strength near
    /// the rail, slope pull, inside-berm height, all scaled by speed.
    func updateLEDs(_ snapshot: TrackState, dt: Double) {
        let count = track.samples.count
        guard ledField.count == count, !ledNodes.isEmpty else { return }
        // Only the cells alight are visited: a lap is thousands of samples
        // and a trail a few dozen of them.
        var kindLit = ledField.fade(by: Float(dt * 1.7))
        let top = max(configuration.terminalSpeed, 1e-6)
        // Just the cells under the ship and the one behind it; the fade
        // behind it does the trailing.
        func inject(_ kind: LED, _ centre: Int, _ amount: Double, ahead: Int, offset: Double = 0, lane: Int = 0) {
            guard amount > 0.03 else { return }
            for (d, w) in [(0, Float(1)), (-ahead, Float(0.6))] {
                let i = (centre + d + count) % count
                if ledField.raise(kind.rawValue, i, to: Float(min(1, amount)) * w) { kindLit[kind.rawValue] = true }
                if kind == .slope { ledOffset[i] = offset }
                if kind == .centre { ledLane[i] = lane }
            }
        }
        // The lights are the main lap's: a ship on a fork's road 2 is not on them.
        let roadTwo = track.forks.first?.road != nil
        for (carIndex, car) in snapshot.cars.enumerated() where !car.wrecked && !(roadTwo && car.forkBranch > 0) {
            let i = min(max(0, car.sampleIndex), count - 1)
            let s = track.samples[i]
            let offset = simd_dot(car.position - s.point, s.normal)
            let speed = min(1, car.speed / top)
            let ahead = simd_dot(car.velocity, s.tangent) >= 0 ? 1 : -1
            let grindBoost = car.grind.balanced ? 1.45 : (abs(car.grind.tilt) > 0.1 ? 1.2 : 1)
            let spineFace = track.spineFace[i]
            let spineHalf = max(track.spineReach[i], track.spineGrind[i])
            let spineGap = abs(offset - track.spineOffset[i])
            let onSpine = spineFace > 0.03 && spineGap < spineHalf * 0.95
            let spineReach = onSpine ? spineFace * max(0, 1 - spineGap / max(spineHalf * 0.92, 1e-6)) : 0
            for side in RailSide.allCases {
                let strength = track.berm(side, at: i)
                guard strength > 0.05 else { continue }
                let near = (offset * side.sign) / max(track.halfWidth(side, index: i), 1e-6)
                let reach = max(0, min(1, (near - 0.45) / 0.5))
                inject(side == .left ? .bermLeft : .bermRight, i,
                       strength * reach * (0.35 + 0.65 * speed) * grindBoost, ahead: ahead)
            }
            let pull = simd_length(track.slopeVector(at: i))
            if pull > 0.05 { inject(.slope, i, min(1, pull) * (0.45 + 0.55 * speed), ahead: ahead, offset: offset) }
            if spineReach > 0.05 {
                inject(.spine, i, spineReach * (0.45 + 0.55 * speed) * grindBoost, ahead: ahead)
                if carIndex == 0, !spectating, car.grind.balanced {
                    FeedbackCenter.shared.ridgeBump(strength: spineReach * (0.5 + 0.5 * speed))
                }
            }
            if let lane = track.insideLane(near: offset, at: i), spineReach < 0.2 {
                let ridge = lane.strength
                let gap = abs(offset - lane.offset)
                let reach = max(0, 1 - gap / (0.1 * ridge + 0.06))
                inject(.centre, i, ridge * reach * (0.35 + 0.65 * speed), ahead: ahead, lane: lane.lane)
                if carIndex == 0, !spectating, reach > 0 {
                    FeedbackCenter.shared.ridgeBump(strength: ridge * reach * (0.4 + 0.6 * speed))
                }
            }
        }
        let lit = kindLit.contains(true)
        guard lit || ledWasLit else { return }
        ledWasLit = lit
        let deformation = snapshot.deformation
        func wrap(_ i: Int) -> Int { (i % count + count) % count }
        for kind in LED.allCases {
            let k = kind.rawValue
            guard kindLit[k] else {
                for b in 0 ..< Self.ledBuckets {
                    for r in 0 ..< TrackGeometry.tierLimit where !ledNodes[k][b][r].isHidden {
                        ledNodes[k][b][r].path = nil
                        ledNodes[k][b][r].isHidden = true
                    }
                }
                continue
            }
            let paths = (0 ..< Self.ledBuckets).map { _ in (0 ..< TrackGeometry.tierLimit).map { _ in CGMutablePath() } }
            for i in ledField.drawnSegments(k) {
                let level = ledField.segmentLevel(k, i)
                let bucket = min(Self.ledBuckets - 1, Int(level * Float(Self.ledBuckets)))
                let path = paths[bucket][min(track.tier(i), TrackGeometry.tierLimit - 1)]
                let j = wrap(i + 1)
                switch kind {
                case .bermLeft, .bermRight:
                    let side: RailSide = kind == .bermLeft ? .left : .right
                    guard track.berm(side, at: i) > 0.05, track.berm(side, at: j) > 0.05 else { continue }
                    func edge(_ m: Int, _ share: Double) -> CGPoint {
                        let inward = -track.samples[m].normal * side.sign
                        let bank = 0.4 * track.halfWidth(side, index: m) * track.berm(side, at: m)
                        return point(track.railPoint(side, index: m, deformation: deformation) + inward * (bank * share))
                    }
                    guard ledDots[i] else { continue }
                    let centre = edge(i, Self.ledDotDepth)
                    let r = CGFloat(Self.ledDotRadius) * pointsPerUnit
                    path.addEllipse(in: CGRect(x: centre.x - r, y: centre.y - r, width: 2 * r, height: 2 * r))
                case .slope:
                    guard simd_length(track.slopeVector(at: i)) > 0.05 else { continue }
                    let half = configuration.shipRadius * 0.18
                    func lane(_ m: Int, _ sign: Double) -> CGPoint {
                        point(track.samples[wrap(m)].point + track.samples[wrap(m)].normal * (ledOffset[i] + sign * half))
                    }
                    path.addLines(between: [lane(i, 1), lane(i + 1, 1), lane(i + 1, -1), lane(i, -1)])
                    path.closeSubpath()
                    // The pull itself, pointing the way it pushes the hull.
                    let pull = track.slopeVector(at: i)
                    let felt = simd_length(pull)
                    let middle = track.samples[i].point + track.samples[i].normal * ledOffset[i]
                    chevron(into: path, at: middle, pointing: pull / felt, size: configuration.shipRadius * (0.9 + 0.5 * min(1, felt)))
                case .centre:
                    let lane = ledLane[i]
                    let strength = track.insideLanes[lane].strength
                    guard strength[i] > 0.05, strength[j] > 0.05 else { continue }
                    func side(_ m: Int, _ sign: Double) -> CGPoint {
                        let along = track.insideBermDirection(lane: lane, at: m)
                        let across = SIMD2(-along.y, along.x)
                        return point(track.insideBermPoint(lane: lane, at: m) + across * (sign * 0.032 * strength[m]))
                    }
                    // Two strips, one down each edge of the ridge.
                    for sign in [-1.0, 1.0] {
                        path.addLines(between: [side(i, sign), side(j, sign), side(j, sign * 0.6), side(i, sign * 0.6)])
                        path.closeSubpath()
                    }
                case .spine:
                    guard track.spineFace[i] > 0.03, track.spineFace[j] > 0.03 else { continue }
                    func across(_ m: Int, _ sign: Double, _ share: Double = 0.9) -> CGPoint {
                        let sample = track.samples[m]
                        let lateral = SIMD2(-sample.tangent.y, sample.tangent.x)
                        let half = max(track.spineReach[m], track.spineGrind[m]) * share
                        return point(sample.point + sample.normal * track.spineOffset[m] + lateral * (sign * half))
                    }
                    path.addLines(between: [across(i, -1), across(j, -1), across(j, 1), across(i, 1)])
                    path.closeSubpath()
                    for share in [0.48, 0.74] {
                        path.move(to: across(i, -1, share))
                        path.addLine(to: across(j, -1, share))
                        path.move(to: across(i, 1, share))
                        path.addLine(to: across(j, 1, share))
                    }
                }
            }
            for b in 0 ..< Self.ledBuckets {
                for r in 0 ..< TrackGeometry.tierLimit {
                    let node = ledNodes[k][b][r]
                    // A bucket with nothing in it that already shows nothing
                    // is left alone: setting a shape node's path is not free.
                    if paths[b][r].isEmpty, node.isHidden { continue }
                    node.path = paths[b][r]
                    node.isHidden = paths[b][r].isEmpty
                }
            }
        }
    }
}
