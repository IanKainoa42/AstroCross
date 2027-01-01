import Foundation
import simd

// A ship on road 2 of a Y flies road 2's own lap: its widths, berms, teeth and
// jumps are all found there by the same code as on any track. Outside one
// ship's own step, everything (contacts, weapons, the clock, the wire) still
// counts in the main lap's samples and progress, so a ship is put onto road
// 2's lap on the way in and back on the main one on the way out.

extension ResolvedFork {
    /// The same place on road 2's lap, as a share of it.
    func roadProgress(_ progress: Double, main total: Double, road: TrackGeometry) -> Double {
        let arc = (progress - progress.rounded(.down)) * total, start = road.samples[first].arcLength, span = joinArc - splitArc
        if arc < splitArc { return arc / road.totalLength }
        if arc >= joinArc { return (start + totalLength + arc - joinArc) / road.totalLength }
        return (start + self.arc(atInto: arc - splitArc, span: span)) / road.totalLength
    }

    /// And back.
    func mainProgress(_ progress: Double, main total: Double, road: TrackGeometry) -> Double {
        let arc = progress * road.totalLength, start = road.samples[first].arcLength
        if arc < start { return arc / total }
        if arc >= start + totalLength { return min(1, (joinArc + arc - start - totalLength) / total) }
        return (splitArc + into(at: arc - start, span: joinArc - splitArc)) / total
    }
}

extension TrackEngine {
    /// The same for drawing: the ship as road 2's lap has it.
    public static func boarded(_ car: CarState, track: TrackGeometry) -> CarState? { aboard(car, track: track)?.car }

    /// The ship as road 2's lap has it, when it is on road 2 of a Y.
    static func aboard(_ car: CarState, track: TrackGeometry) -> (car: CarState, road: TrackGeometry, fork: ResolvedFork)? {
        guard car.forkBranch > 0, let fork = track.forks.first, let road = fork.road, fork.roadIndex.indices.contains(car.sampleIndex) else { return nil }
        var ship = car
        ship.forkBranch = 0
        ship.sampleIndex = fork.roadIndex[car.sampleIndex]
        ship.lastProgress = fork.roadProgress(car.lastProgress, main: track.totalLength, road: road)
        return (ship, road, fork)
    }

    /// The ship back on the main lap after its step; `before` is how it went in.
    static func ashore(_ ship: CarState, before: CarState, track: TrackGeometry, road: TrackGeometry, fork: ResolvedFork) -> CarState {
        var car = ship
        car.forkBranch = 1
        car.sampleIndex = fork.mainIndex[min(fork.mainIndex.count - 1, max(0, ship.sampleIndex))]
        car.lastProgress = fork.mainProgress(ship.lastProgress, main: track.totalLength, road: road)
        var delta = car.lastProgress - before.lastProgress
        if delta > 0.5 { delta -= 1 }
        if delta < -0.5 { delta += 1 }
        car.lapProgress = before.lapProgress + delta
        return car
    }

    /// The whole race as road 2's lap has it, for a bot on that road, or one
    /// on its way to the Y that means to take it.
    static func bySecondRoad(_ state: TrackState, car index: Int, track: TrackGeometry) -> (state: TrackState, road: TrackGeometry)? {
        guard let fork = track.forks.first, let road = fork.road else { return nil }
        let car = state.cars[index]
        if car.forkBranch == 0 {
            // Every other ship, and the other half of them next lap.
            guard (index + car.lapsCompleted) % 2 == 1, track.samples.indices.contains(car.sampleIndex), fork.blocked.allSatisfy({ !$0 }) else { return nil }
            let here = track.samples[car.sampleIndex].arcLength - fork.splitArc
            guard here > -4, here < fork.mouthIn else { return nil }
        }
        var by = state
        for i in by.cars.indices {
            let index = by.cars[i].sampleIndex
            by.cars[i].sampleIndex = fork.roadIndex.indices.contains(index) ? fork.roadIndex[index] : 0
            by.cars[i].lastProgress = fork.roadProgress(by.cars[i].lastProgress, main: track.totalLength, road: road)
            by.cars[i].forkBranch = 0
        }
        by.deformation = RailDeformation(sampleCount: 0)
        return (by, road)
    }

    /// Which road of a Y a ship is on. Through the Y's throat the two share
    /// one floor and it is on whichever it has more room on; once they part
    /// it stays on the road it is on until they are one again.
    static func takeRoad(_ car: inout CarState, fork: ResolvedFork, road: TrackGeometry, track: TrackGeometry) {
        func room(_ p: TrackGeometry.Placement, _ on: TrackGeometry) -> Double {
            on.halfWidth(p.offset >= 0 ? .left : .right, at: p) - simd_distance(p.closest, car.position)
        }
        let start = road.samples[fork.first].arcLength
        let hint = fork.roadIndex.indices.contains(car.sampleIndex) ? fork.roadIndex[car.sampleIndex] : nil
        if car.forkBranch > 0 {
            let side = road.placement(of: car.position, near: hint)
            let arc = side.progress * road.totalLength - start
            guard arc >= 0, arc <= fork.totalLength else { car.forkBranch = 0; return }
            guard !fork.apart(at: arc) else { return }
            let main = track.placement(of: car.position, near: fork.mainIndex[side.sampleIndex])
            if room(main, track) > room(side, road) + 0.02 { car.forkBranch = 0 }
        } else {
            guard track.samples.indices.contains(car.sampleIndex) else { return }
            let here = track.samples[car.sampleIndex].arcLength
            guard here > fork.splitArc - 1, here < fork.joinArc + 1 else { return }
            let main = track.placement(of: car.position, near: car.sampleIndex)
            let into = main.progress * track.totalLength - fork.splitArc
            guard into >= 0, into <= fork.joinArc - fork.splitArc, !fork.apart(at: fork.arc(atInto: into, span: fork.joinArc - fork.splitArc)) else { return }
            let side = road.placement(of: car.position, near: fork.roadIndex[main.sampleIndex])
            let on = room(side, road)
            if on > 0, on > room(main, track) + 0.02 { car.forkBranch = 1 }
        }
    }
}
