import Testing
@testable import WARBLECore

@Suite("Online compatibility") struct OnlineCompatibilityTests {
    @Test func onlyFormatVersionGatesTheTable() {
        let format = OnlineVersions.formatVersion
        #expect(OnlineCompatibility.canRaceTogether(peerFormat: format, localFormat: format))
        #expect(!OnlineCompatibility.canRaceTogether(peerFormat: format - 1, localFormat: format))
        #expect(!OnlineCompatibility.canRaceTogether(peerFormat: format + 1, localFormat: format))
    }
}