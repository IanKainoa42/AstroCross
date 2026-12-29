import Foundation
import Testing
@testable import WARBLECore

@Suite("Hull catalog")
struct HullCatalogTests {
    @Test("Eight hulls, each with a unique name")
    func rosterSize() {
        #expect(Hull.allCases.count == 8)
        #expect(Set(HullCatalog.all.map(\.name)).count == 8)
    }

    @Test("Every silhouette stays inside the shared envelope")
    func outlinesFitEnvelope() {
        for spec in HullCatalog.all {
            #expect(spec.outline.fitsEnvelope, "\(spec.name) leaves the envelope")
            #expect(spec.outline.silhouette.count >= 8, "\(spec.name) is too simple to read")
        }
    }

    /// These strings are typed by hand into App Store Connect, so they are
    /// pinned here rather than derived. A rename that does not also happen in
    /// ASC ships a hull nobody can buy.
    @Test("Four free, four premium; product identifiers match App Store Connect")
    func availabilitySplit() {
        #expect(HullCatalog.free.map(\.hull) == [.lancet, .anvil, .manta, .kestrel])
        #expect(HullCatalog.premium.compactMap(\.availability.productID) == [
            "com.ianrichardson.ASTRORACER.hull.bulwark",
            "com.ianrichardson.ASTRORACER.hull.wraith",
            "com.ianrichardson.ASTRORACER.hull.hornet",
            "com.ianrichardson.ASTRORACER.hull.comet",
        ])
        #expect(Hull.default.spec.availability == .free)
    }

    @Test("A grid gives pilots their picks and bots the rest, nobody twinned")
    func grid() {
        let hulls = Hull.grid(cars: 6, pilots: [0: .wraith, 2: .lancet])
        #expect(hulls[0] == .wraith)
        #expect(hulls[2] == .lancet)
        #expect(Set(hulls).count == 6)
        for (car, hull) in hulls.enumerated() where car != 0 && car != 2 {
            #expect(hull != .wraith && hull != .lancet, "bot in car \(car) twins a pilot")
        }
        // No picks: the catalogue in order, as the grid always was.
        #expect(Hull.grid(cars: 8, pilots: [:]) == Hull.allCases)
        // A field longer than the catalogue wraps instead of crashing.
        #expect(Hull.grid(cars: 10, pilots: [:]).count == 10)
        #expect(Hull.grid(cars: 0, pilots: [0: .comet]).isEmpty)
    }

    @Test("Ships.json lists the hulls in catalogue order")
    func shipsFileOrder() {
        let file = ShipDesigns.file
        #expect(file.schema == ShipDesignFile.schemaName)
        #expect(file.hulls.map(\.id) == Hull.allCases.map(\.rawValue))
        #expect(Hull.lancet.spec.outline.silhouette.first == SIMD2(0, 33))
    }

    @Test("Every hull's look stays inside the workshop's limits")
    func looksInRange() {
        let limits = HullLook.limits
        for hull in Hull.allCases {
            let look = hull.look
            #expect(limits.flameLength.contains(look.flameLength), "\(hull)")
            #expect(limits.flicker.contains(look.flicker), "\(hull)")
            #expect(limits.nozzles.contains(look.nozzles), "\(hull)")
            #expect(limits.nozzleY.contains(look.nozzleY), "\(hull)")
            #expect(limits.exhaustWidth.contains(hull.spec.exhaustWidth), "\(hull)")
        }
        #expect(Hull.hornet.look.nozzleOffsets == [-13.35, 13.35])
    }

    @Test("Profile payload survives a wire round trip")
    func profileRoundTrip() throws {
        let envelope = WireEnvelope(sequence: 7, payload: .profile(seat: 2, hull: .hornet))
        let decoded = try WireCodec().decode(WireCodec().encode(envelope))
        #expect(decoded == envelope)
    }
}

@Suite("Hull ownership")
@MainActor
struct HullOwnershipTests {
    private func scratchDefaults() -> UserDefaults {
        let name = "hull-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test("Free hulls are always unlocked; premium hulls unlock by product id and persist")
    func entitlements() {
        let defaults = scratchDefaults()
        let store = HullEntitlements(defaults: defaults)
        for spec in HullCatalog.free { #expect(store.isUnlocked(spec.hull)) }
        for spec in HullCatalog.premium { #expect(!store.isUnlocked(spec.hull)) }

        store.unlock(productID: HullCatalog.productID(for: .bulwark))
        #expect(store.isUnlocked(.bulwark))
        #expect(!store.isUnlocked(.wraith))
        #expect(HullEntitlements(defaults: defaults).isUnlocked(.bulwark))

        store.revokeAll()
        #expect(!HullEntitlements(defaults: defaults).isUnlocked(.bulwark))
    }

    @Test("A refund revokes exactly one hull and the revocation survives a relaunch")
    func revocationPersists() {
        let defaults = scratchDefaults()
        let entitlements = HullEntitlements(defaults: defaults)
        entitlements.unlock(productID: HullCatalog.productID(for: .bulwark))
        entitlements.unlock(productID: HullCatalog.productID(for: .wraith))
        entitlements.lock(productID: HullCatalog.productID(for: .bulwark))

        let reloaded = HullEntitlements(defaults: defaults)
        #expect(!reloaded.isUnlocked(.bulwark))
        #expect(reloaded.isUnlocked(.wraith))
    }

    @Test("The pick persists; a pick the pilot no longer owns flies the default")
    func profile() {
        let defaults = scratchDefaults()
        let entitlements = HullEntitlements(defaults: defaults)
        let profile = PilotProfileStore(defaults: defaults)
        #expect(profile.selectedHull == .lancet)

        profile.selectedHull = .comet
        #expect(PilotProfileStore(defaults: defaults).selectedHull == .comet)
        #expect(profile.flownHull(allowedBy: entitlements) == .lancet)

        entitlements.unlock(productID: HullCatalog.productID(for: .comet))
        #expect(profile.flownHull(allowedBy: entitlements) == .comet)

        entitlements.lock(productID: HullCatalog.productID(for: .comet))
        #expect(profile.flownHull(allowedBy: entitlements) == .lancet)
    }

    @Test("Every hull has its own bot, and a hull flown twice is II")
    func botNames() {
        #expect(Set(Hull.allCases.map(\.botName)).count == Hull.allCases.count)
        let hulls = Hull.grid(cars: 10, pilots: [0: .lancet])
        let names = (1 ..< 10).map { Hull.botName(ofCar: $0, hulls: hulls) }
        #expect(Set(names).count == names.count)
        #expect(!names.contains(Hull.lancet.botName))
        #expect(names.contains { $0.hasSuffix(" II") })
        #expect(Hull.botName(ofCar: 1, hulls: hulls) == hulls[1].botName)
    }
}

@Suite struct HullBankTests {
    @Test func flatRetainsEveryVertex() {
        let flat = HullBank(slope: .zero)
        for spec in HullCatalog.all {
            for vertex in spec.outline.silhouette {
                #expect(flat.project(vertex, z: 4) == vertex)
            }
        }
    }

    @Test func oppositeWallsShowOppositeSides() {
        for sign in [-1.0, 1.0] {
            let bank = HullBank(slope: SIMD2(sign * .pi / 2, 0))
            let point = SIMD2<Double>(12, 20)
            #expect(abs(bank.project(point, z: 4).x + sign * 4) < 1e-8)
            #expect(abs(bank.project(point, z: -4).x - sign * 4) < 1e-8)
            #expect(bank.project(point).y == point.y)
        }
    }

    @Test func noseIntoWallShortensLengthInsteadOfBeam() {
        let bank = HullBank(slope: SIMD2(0, Double.pi / 3))
        let p = bank.project(SIMD2(12, 30))
        #expect(p.x == 12)
        #expect(abs(p.y - 15) < 1e-8)
    }
}
