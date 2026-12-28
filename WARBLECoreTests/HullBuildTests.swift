import Foundation
import simd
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
        build.bolt(HullPartCatalog.parts(for: .wings)[3])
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
        "wings":{"part":"wing_retired","size":99},"antenna":{"part":"x"},"jets":{"part":"jet_torch","size":1.4,"turn":20}}}
        """
        let build = try JSONDecoder().decode(HullBuild.self, from: Data(json.utf8))
        #expect(build.hull == .default)
        #expect(build.part(on: .wings) == HullMount.wings.stock)
        #expect(build.part(on: .jets).id == "jet_torch")
    }

    @Test("Another pilot's parts come off the wire as they were bolted on")
    func partsRoundTrip() throws {
        var build = HullBuild(name: "Secret name", hull: .manta)
        build.bolt(HullPartCatalog.parts(for: .jets)[1])
        build.bolt(HullPartCatalog.parts(for: .wings)[2])
        build.bolt(HullMount.nose.stock)
        #expect(build.parts == ["wing_glide", "jet_torch"])
        let payload = WirePayload.profile(seat: 1, hull: .manta, parts: build.parts)
        let data = try WireCodec().encode(WireEnvelope(sequence: 1, payload: payload))
        #expect(try WireCodec().decode(data).payload == payload)
        let seen = HullBuild(hull: .manta, parts: build.parts)
        #expect(HullMount.allCases.allSatisfy { seen.part(on: $0) == build.part(on: $0) })
    }

    @Test("Junk part ids are dropped and a mount takes one part")
    func junkParts() {
        #expect(HullBuild(hull: .lancet, parts: ["", "wing_from_the_future", "wing_stock"]).parts.isEmpty)
        let crowded = HullBuild(hull: .lancet, parts: HullPartCatalog.all.map(\.id)).parts
        #expect(crowded.count <= HullMount.allCases.count)
    }
}

@Suite struct WeaponMountTests {
    @Test func aWingGunFiresFromTheWing() {
        var configuration = TrackConfiguration()
        configuration.aimLaser = false
        var engine = TrackEngine(track: TrackCatalog.all[0], configuration: configuration, laps: 3, pilots: 1)
        engine.fit(0, gun: 1, lasso: -1)
        let car = engine.state.cars[0]
        let left = SIMD2(-sin(car.heading), cos(car.heading))
        let gun = TrackEngine.mount(car, side: car.gunSide, configuration: configuration)
        let lasso = TrackEngine.mount(car, side: car.lassoSide, configuration: configuration)
        let reach = TrackEngine.mountReach * configuration.shipRadius
        #expect(abs(simd_dot(gun - car.position, left) - reach) < 1e-9)
        #expect(abs(simd_dot(lasso - car.position, left) + reach) < 1e-9)
    }

    @Test func weaponMountsStayOffTheWire() {
        var build = HullBuild(name: "", hull: .lancet)
        build.bolt(HullPartCatalog.parts(for: .gun)[1])
        build.bolt(HullPartCatalog.parts(for: .wings)[1])
        #expect(build.parts == ["wing_keel"])
        #expect(build.fitted == ["wing_keel", "gun_left"])
        #expect(build.side(of: .gun) == 1 && build.side(of: .lasso) == 0)
    }
}
