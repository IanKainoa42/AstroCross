import Foundation

/// How a berm's bowl reads from above as one continuous quarter pipe: the
/// road running up into the face with no seam at its foot, the face easing
/// in from the road at the front and back of the berm, and hatch lines laid
/// at equal distances over the curved surface, so they open up near the
/// foot, where it is nearly flat, and pack tight up at the lip, where it is
/// steep. A steeper berm packs them tighter and shows them further down.
/// Paint only: the physics never reads any of this.
public enum BermQuarterPipe {
    /// Arc length a berm's painted face takes to ease in from the road at
    /// its front end and back out at its back end (a short berm uses 40% of
    /// its length instead, so the two fades never overlap into nothing).
    public static let endFadeLength = 0.55

    /// The lip grade, in the classic ruleset's display units, of a stock
    /// bowl (the tuning's default slope on a stock-width face). Normalizing
    /// by it lets glide's much gentler display gravity draw the same quarter
    /// pipe for the same berm slope.
    public static let stockLipGrade = 1.42

    /// Local grade (normalized so a stock lip is stockLipGrade) where hatch
    /// lines start to show, and where they reach full ink.
    public static let hatchEmerges = 0.004
    public static let hatchFull = 0.3

    public static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        guard edge1 > edge0 else { return x < edge0 ? 0 : 1 }
        let t = min(1, max(0, (x - edge0) / (edge1 - edge0)))
        return t * t * (3 - 2 * t)
    }

    /// 0 at either end of a run, easing to 1 once endFadeLength in. back
    /// and ahead are the arc lengths to the run's two ends.
    public static func endFade(back: Double, ahead: Double) -> Double {
        let length = min(endFadeLength, 0.4 * (back + ahead))
        guard length > 1e-9 else { return 0 }
        return smoothstep(0, length, min(back, ahead))
    }

    /// The end fade at every sample in range (which may run past count and
    /// wraps), for a surface present where exists says. Each run is
    /// measured on the whole lap, not the range, so two chunks of the same
    /// berm meet with the same fade at their seam. A run all the way round
    /// never fades.
    public static func endFades(range: Range<Int>, count: Int, segment: (Int) -> Double, exists: (Int) -> Bool) -> [Double] {
        guard count > 0, !range.isEmpty else { return [] }
        func wrap(_ i: Int) -> Int { (i % count + count) % count }
        let cap = 1.5 * endFadeLength
        var known: [Int: Bool] = [:]
        func has(_ i: Int) -> Bool {
            let w = wrap(i)
            if let value = known[w] { return value }
            let value = exists(w)
            known[w] = value
            return value
        }
        return range.map { i in
            guard has(i) else { return 0 }
            var back = 0.0, j = i, steps = 0
            while back < cap, steps < count {
                j -= 1; steps += 1
                if !has(j) { break }
                back += segment(wrap(j))
            }
            var ahead = 0.0
            j = i; steps = 0
            while ahead < cap, steps < count {
                ahead += segment(wrap(j))
                j += 1; steps += 1
                if !has(j) { break }
            }
            return endFade(back: min(back, cap), ahead: min(ahead, cap))
        }
    }

    /// The grade of a bowl face x in from its foot: lipGrade at the lip
    /// (depth in), easing up from flat as height^exponent, and holding the
    /// lip's grade over the rolled rim past it.
    public static func grade(lipGrade: Double, exponent: Double, depth: Double, at x: Double) -> Double {
        guard depth > 0 else { return lipGrade }
        let h = min(1, max(0, x / depth))
        return lipGrade * pow(h, exponent)
    }

    /// Distance over the curved surface from the foot to each of steps+1
    /// evenly spaced points across the face's top-down reach. Flat ground
    /// gives the reach itself; any climb gives more, most of it near the lip.
    public static func surfaceTable(lipGrade: Double, exponent: Double, depth: Double, reach: Double, steps: Int = 24) -> [Double] {
        let n = max(1, steps)
        var table = [0.0]
        var total = 0.0
        let dx = max(0, reach) / Double(n)
        func stretch(_ x: Double) -> Double {
            let g = grade(lipGrade: lipGrade, exponent: exponent, depth: depth, at: x)
            return (1 + g * g).squareRoot()
        }
        for k in 0 ..< n {
            let a = Double(k) * dx
            // Simpson over each step.
            total += dx / 6 * (stretch(a) + 4 * stretch(a + dx / 2) + stretch(a + dx))
            table.append(total)
        }
        return table
    }

    /// The surface distance x across a face, read from table (from
    /// surfaceTable over the same reach), carrying on flat outside it.
    public static func surfaceDistance(_ table: [Double], reach: Double, at x: Double) -> Double {
        guard table.count > 1, reach > 0 else { return x }
        let steps = Double(table.count - 1)
        let position = x / reach * steps
        if position <= 0 { return x }
        if position >= steps { return table[table.count - 1] + (x - reach) }
        let k = Int(position)
        let t = position - Double(k)
        return table[k] + (table[k + 1] - table[k]) * t
    }

    /// How strongly the hatch shows where the face's local grade (normalized
    /// to stockLipGrade) is localGrade: nothing on the flat road, easing in
    /// up the transition, full where the face gets steep.
    public static func hatchInk(localGrade: Double) -> Double {
        smoothstep(hatchEmerges, hatchFull, localGrade)
    }

    /// How a soft face's tint comes up from its inner edge (u 0) to the lip
    /// (u 1), so it rises out of the face instead of starting at a line.
    public static func riseFromInner(_ u: Double) -> Double {
        smoothstep(0, 0.85, u)
    }
}
