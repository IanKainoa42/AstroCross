import Foundation
import Testing
@testable import WARBLECore

@Suite("Signed entitlements")
struct ExecutableEntitlementTests {
    private let key = "com.apple.developer.icloud-container-identifiers"
    private let container = "iCloud.com.ianrichardson.ASTRORACER"

    @Test("A signature without the container key does not count")
    func missingKey() {
        let bytes = Data("application-identifier WC46K49VFA.com.ianrichardson.ASTRORACER".utf8)
        #expect(!ExecutableEntitlements.contains(key: key, value: container, in: bytes))
    }

    @Test("The container has to follow the key, the way the plist lays it out")
    func containerFollowsKey() {
        var signed = Data(key.utf8)
        signed.append(Data("<string>\(container)</string>".utf8))
        #expect(ExecutableEntitlements.contains(key: key, value: container, in: signed))
        #expect(!ExecutableEntitlements.contains(key: key, value: "iCloud.com.other", in: signed))

        // The binary also embeds the identifier as a string constant. That
        // copy sits before the signature and must not count as an entitlement.
        var constantOnly = Data(container.utf8)
        constantOnly.append(Data(key.utf8))
        #expect(!ExecutableEntitlements.contains(key: key, value: container, in: constantOnly))
    }
}
