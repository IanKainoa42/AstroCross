import Foundation
import WARBLECore
import simd

// Road 2 of a fork's Y in 3D: a whole surface of its own, like the lap's, set
// at the lap's heights through both Ys and lifted over whatever it crosses.

extension Race3DSurface {
    /// The other road abreast of a sample in a Y's throat, where the two share
    /// a floor. `way` is the side of it that this road leaves by.
    struct Beside: Sendable {
        var point, normal: SIMD2<Double>
        var left, right: Double
        var way: RailSide

        func offset(_ p: SIMD2<Double>) -> Double { simd_dot(p - point, normal) }
    }

    /// How far outside the other road a spot on this one is; well clear where
    /// there is no other road.
    func outside(_ i: Int, _ offset: Double) -> Double {
        guard beside.indices.contains(i), let other = beside[i] else { return 1 }
        let at = other.offset(track.samples[i].point + track.samples[i].normal * offset)
        return other.way == .left ? at - other.left : -at - other.right
    }

    /// True where this edge of the road lies on the Y's other road.
    func meets(_ side: RailSide, _ i: Int) -> Bool {
        guard beside.indices.contains(i), beside[i] != nil else { return false }
        return outside(i, side == .left ? left[i] : -right[i]) < -unit * 0.2 || outside(i, 0) < 0 && side == innerSide(i)
    }

    /// The side the other road is on.
    func innerSide(_ i: Int) -> RailSide { beside[i]?.way == .left ? .right : .left }

    /// The surface a ship is on, and the ship as that road's lap has it.
    func under(_ car: CarState) -> (surface: Race3DSurface, car: CarState) {
        guard let road = second.first, let aboard = TrackEngine.boarded(car, track: track) else { return (self, car) }
        return (road, aboard)
    }

    /// Lays road 2's surface and joins it to this one.
    mutating func joinFork(configuration: TrackConfiguration) {
        guard let fork = track.forks.first, let lap = fork.road else { return }
        var road = Race3DSurface(track: lap, configuration: configuration)
        let count = lap.samples.count, own = road.base
        let first = fork.first, last = min(count, first + fork.samples.count - 1), length = fork.totalLength
        func arc(_ k: Int) -> Double { k < count ? lap.samples[k].arcLength - lap.samples[first].arcLength : length }
        func main(_ k: Int) -> Int { fork.mainIndex[k % count] }
        let start = base[main(first)] - own[first], end = base[main(last)] - own[last % count]
        for k in 0 ..< count {
            guard (first ..< last).contains(k) else { road.base[k] = base[main(k)]; continue }
            let a = arc(k), drift = start + (end - start) * a / length
            // Through a Y's throat the two are one floor.
            let one = max(1 - Self.smoothstep(fork.mouthIn + 0.2, fork.mouthIn + 1.6, a), Self.smoothstep(fork.mouthOut - 1.6, fork.mouthOut - 0.2, a))
            road.base[k] = (own[k] + drift) * (1 - one) + base[main(k)] * one
        }
        // Each bridge climbs by what its worst spot needs: over the highest
        // part of the road beneath, berms and all.
        let spacing = max(1e-6, track.totalLength / Double(track.samples.count))
        var k = first
        while k < last {
            guard fork.lift[k - first] > 0 else { k += 1; continue }
            var stop = k
            while stop + 1 < last, fork.lift[stop + 1 - first] > 0 { stop += 1 }
            var need = 0.0
            for m in k ... stop where fork.lift[m - first] > 0.99 && fork.over[m - first] >= 0 {
                let over = fork.over[m - first], reach = Int(max(road.left[m], road.right[m]) / spacing) + 1
                var top = -Double.infinity
                for i in stride(from: over - reach, through: over + reach, by: max(1, reach / 6)) {
                    let i = (i + track.samples.count) % track.samples.count
                    for j in 0 ... 8 { top = max(top, height(i, -right[i] + (left[i] + right[i]) * Double(j) / 8)) }
                }
                need = max(need, top + Self.clearance * unit - road.base[m])
            }
            for m in k ... stop {
                road.base[m] += need * fork.lift[m - first]
                if fork.lift[m - first] > 0.5 { road.level[m] = max(road.level[m], level[max(0, fork.over[m - first])] + 1) }
            }
            k = stop + 1
        }
        // The throats, each road's half of them.
        func throat(_ a: Double) -> Bool { a < fork.mouthIn + 0.5 || a > fork.mouthOut - 0.5 }
        func way(_ a: Double, second: Bool) -> RailSide {
            let split = track.blueprint.forkRange.map { track.blueprint.pieces[a < length / 2 ? $0.lowerBound : $0.upperBound].shape.ySide ?? true } ?? true
            return split == second ? .left : .right
        }
        road.beside = (0 ..< count).map { k in
            guard (first ..< last).contains(k), throat(arc(k)) else { return nil }
            let i = main(k), sample = track.samples[i]
            return Beside(point: sample.point, normal: sample.normal, left: left[i], right: right[i], way: way(arc(k), second: true))
        }
        let span = fork.joinArc - fork.splitArc
        beside = track.samples.indices.map { i in
            let into = track.samples[i].arcLength - fork.splitArc
            guard into >= 0, into < span else { return nil }
            let a = fork.arc(atInto: into, span: span)
            guard throat(a) else { return nil }
            let k = fork.roadIndex[i], sample = lap.samples[k]
            return Beside(point: sample.point, normal: sample.normal, left: road.left[k], right: road.right[k], way: way(a, second: false))
        }
        clearRims()
        road.clearRims()
        second = [road]
    }
}
