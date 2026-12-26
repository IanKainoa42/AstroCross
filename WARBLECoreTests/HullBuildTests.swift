import Foundation
import Testing
@testable import WARBLECore

@MainActor
@Suite("Hull builds")
struct HullBuildTests {
    private func scratch() -> UserDefaults {
        let name = "hull-builds-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test("Part ids are unique and every mount has stock and a choice")
    func catalog() {
        #expect(Set(HullPartCatalog.all.map(\.id)).count == HullPartCatalog.all.count)
        for mount in HullMount.allCases {
            #expect(mount.stock.id.hasSuffix("_stock"))
            #expect(HullPartCatalog.parts(for: mount).count >= 3)
        }
    }

    @Test("A saved build comes back as it was, equipped")
    func roundTrip() {
        let defaults = scratch()
        let store = HullBuildStore(defaults: defaults)
        var build = HullBuild(name: "Test", hull: .hornet)
        build[.wings].part = "wing_razor"
        build[.wings].turn = -20
        build[.wings].sides = .left
        store.save(build)
        store.equip(build.id)
        let again = HullBuildStore(defaults: defaults)
        #expect(again.equipped == build)
        #expect(again.equipped?.part(on: .wings).name == "Razor")
        #expect(again.equipped?.part(on: .jets).isStock == true)
        again.delete(build.id)
        #expect(HullBuildStore(defaults: defaults).equippedID == nil)
        #expect(HullBuildStore(defaults: defaults).builds.isEmpty)
    }

    @Test("Unknown parts, mounts and hulls and missing fields do not lose a build")
    func tolerant() throws {
        let json = """
        {"id":"\(UUID().uuidString)","name":"Old","hull":"gone","fits":{
        "wings":{"part":"wing_retired","size":99},"antenna":{"part":"x"},"jets":{"part":"jet_torch"}}}
        """
        let build = try JSONDecoder().decode(HullBuild.self, from: Data(json.utf8))
        #expect(build.hull == .default)
        #expect(build.part(on: .wings) == HullMount.wings.stock)
        #expect(build[.wings].size == PartFit.sizes.upperBound)
        #expect(build.part(on: .jets).id == "jet_torch")
    }
}
