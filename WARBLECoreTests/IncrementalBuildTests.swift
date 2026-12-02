import Testing
@testable import WARBLECore

@Suite("Incremental build")
struct IncrementalBuildTests {
    @Test func aBacklogFinishesInBoundedTurnsWithoutExceedingTheLimit() {
        var build = IncrementalBuild()
        #expect(!build.prepared)
        #expect(!build.isComplete)
        #expect(build.take().isEmpty)

        let total = 10
        let limit = 4
        build.prepare(total: total)
        #expect(build.prepared)
        #expect(!build.isComplete)
        #expect(IncrementalBuild.framesToFinish(total: total, limit: limit) == 3)

        var seen: [Int] = []
        var turns = 0
        while !build.isComplete {
            turns += 1
            let slice = build.take(limit)
            #expect(slice.count <= limit)
            #expect(!slice.isEmpty)
            seen.append(contentsOf: slice)
        }
        #expect(turns == 3)
        #expect(seen == Array(0 ..< total))
        #expect(build.take(limit).isEmpty)
    }

    @Test func anEmptyJobIsAlreadyComplete() {
        var build = IncrementalBuild()
        build.prepare(total: 0)
        #expect(build.isComplete)
        #expect(build.take().isEmpty)
        #expect(IncrementalBuild.framesToFinish(total: 0) == 0)
    }

    @Test func resetDropsAHalfwayJob() {
        var build = IncrementalBuild()
        build.prepare(total: 8)
        _ = build.take(4)
        #expect(build.nextIndex == 4)
        build.reset()
        #expect(!build.prepared)
        #expect(!build.isComplete)
        #expect(build.take().isEmpty)
    }

    @Test func prewarmOnlineTracksLoadsTheCatalogOnce() {
        let first = TrackCatalog.prewarmOnlineTracks()
        let second = TrackCatalog.prewarmOnlineTracks()
        #expect(first == TrackCatalog.onlineTracks.count)
        #expect(first == second)
        #expect(first > 0)
    }
}
