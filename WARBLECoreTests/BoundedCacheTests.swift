import Foundation
import Testing
@testable import WARBLECore

/// Build 139's LOAD SCN frame grew across a series, and the lobby prewarm
/// of star fields was wasted: only the last track's image was kept. These
/// keep a bounded, snapped cache so every prewarmed track is still there
/// at GO, and a long series cannot pile a bitmap per race.
@Suite("Bounded image cache")
struct BoundedCacheTests {
    @Test("The oldest entry is dropped when the cache is full")
    func dropsTheOldestWhenFull() {
        var cache = BoundedCache<String, Int>(maximum: 3)
        cache["a"] = 1
        cache["b"] = 2
        cache["c"] = 3
        cache["d"] = 4
        #expect(cache.count == 3)
        #expect(cache["a"] == nil)
        #expect(cache["b"] == 2)
        #expect(cache["d"] == 4)
        // Updating an entry refreshes its age, so it is not the next evicted.
        cache["b"] = 20
        cache["e"] = 5
        #expect(cache["c"] == nil)
        #expect(cache["b"] == 20)
    }

    @Test("A single-slot cache would miss the first tracks the lobby prewarmed")
    func oneSlotMissesEarlierTracks() {
        var last: (key: String, value: Int)?
        var hits = 0
        for key in ["omega", "lasso", "wedge", "command"] {
            last = (key, 1)
        }
        for key in ["omega", "lasso", "wedge", "command"] {
            if last?.key == key { hits += 1 }
        }
        #expect(hits == 1, "only the last prewarmed track would hit")

        var cache = BoundedCache<String, Int>(maximum: 32)
        for key in ["omega", "lasso", "wedge", "command"] {
            cache[key] = 1
        }
        #expect(["omega", "lasso", "wedge", "command"].allSatisfy { cache[$0] != nil })
    }

    @Test("Nearby sizes share a snapped key, so lobby and race HUD still hit")
    func nearbySizesShareAKey() {
        let lobby = BoundedCache<String, Int>.snapped(CGSize(width: 402, height: 874))
        let race = BoundedCache<String, Int>.snapped(CGSize(width: 402, height: 850))
        #expect(lobby == race)
        #expect(lobby.width == 384)
        #expect(lobby.height == 832)
    }
}
