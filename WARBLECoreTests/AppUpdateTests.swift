import Foundation
import Testing
@testable import WARBLECore

struct AppUpdateTests {
    @Test func numericVersionComparisonHandlesPatchAndTrailingZeros() {
        #expect(AppUpdatePolicy.isVersionNewer("1.0.2", than: "1.0.1"))
        #expect(AppUpdatePolicy.isVersionNewer("1.1", than: "1.0.9"))
        #expect(AppUpdatePolicy.isVersionNewer("2.0", than: "1.9.9"))
        #expect(!AppUpdatePolicy.isVersionNewer("1.0.0", than: "1.0"))
        #expect(!AppUpdatePolicy.isVersionNewer("1.0.1", than: "1.0.2"))
    }

    @Test func testFlightInstallDetectsNewerBuildFromManifestOrLobby() {
        let fromManifest = AppUpdatePolicy.evaluate(
            installedVersion: "1.0.1",
            installedBuild: 104,
            installedWire: 49,
            isTestFlightOrSandbox: true,
            manifest: AppBuildManifest(version: "1.0.1", build: 105, wire: 49)
        )
        #expect(fromManifest == AvailableAppUpdate(
            latestVersion: "1.0.1",
            latestBuild: 105,
            latestWire: 49,
            source: .testFlight
        ))
        #expect(fromManifest?.buttonTitle == "UPDATE AVAILABLE · BUILD 105")
        #expect(fromManifest?.subtitle == "TAP TO UPDATE IN TESTFLIGHT")

        let fromLobby = AppUpdatePolicy.evaluate(
            installedVersion: "1.0.1",
            installedBuild: 104,
            installedWire: 49,
            isTestFlightOrSandbox: true,
            highestLobbyBuild: 106
        )
        #expect(fromLobby?.latestBuild == 106)
        #expect(fromLobby?.source == .testFlight)
    }

    @Test func wireProtocolMismatchSurfacesUpdateEvenWithoutManifest() {
        let update = AppUpdatePolicy.evaluate(
            installedVersion: "1.0.1",
            installedBuild: 104,
            installedWire: 49,
            isTestFlightOrSandbox: true,
            highestPeerWire: 50
        )
        #expect(update?.latestWire == 50)
        #expect(update?.buttonTitle == "UPDATE AVAILABLE")
    }

    @Test func appStoreInstallDetectsNewerMarketingVersionAndIgnoresTestFlightBuildNumbers() {
        let ignoredBuild = AppUpdatePolicy.evaluate(
            installedVersion: "1.0.1",
            installedBuild: 104,
            installedWire: 49,
            isTestFlightOrSandbox: false,
            manifest: AppBuildManifest(version: "1.0.1", build: 108, wire: 49),
            highestLobbyBuild: 108
        )
        #expect(ignoredBuild == nil)

        let storeUpdate = AppUpdatePolicy.evaluate(
            installedVersion: "1.0.1",
            installedBuild: 104,
            installedWire: 49,
            isTestFlightOrSandbox: false,
            appStoreVersion: "1.0.2"
        )
        #expect(storeUpdate == AvailableAppUpdate(
            latestVersion: "1.0.2",
            latestBuild: nil,
            latestWire: nil,
            source: .appStore
        ))
        #expect(storeUpdate?.buttonTitle == "UPDATE AVAILABLE · V1.0.2")
        #expect(storeUpdate?.subtitle == "TAP TO UPDATE ON THE APP STORE")
    }

    @Test func appStoreInstallFailsToDetectUpdateFromTestFlightWire() {
        let fromManifestWire = AppUpdatePolicy.evaluate(
            installedVersion: "1.0.1",
            installedBuild: 104,
            installedWire: 49,
            isTestFlightOrSandbox: false,
            manifest: AppBuildManifest(version: "1.0.1", build: 104, wire: 50)
        )
        #expect(fromManifestWire == nil)
    }

    @Test func appStoreInstallDetectsNewerPeerWireForLiveRaces() {
        let fromPeer = AppUpdatePolicy.evaluate(
            installedVersion: "1.0.1",
            installedBuild: 104,
            installedWire: 49,
            isTestFlightOrSandbox: false,
            highestPeerWire: 50
        )
        #expect(fromPeer == AvailableAppUpdate(
            latestVersion: nil,
            latestBuild: nil,
            latestWire: 50,
            source: .appStore
        ))
        #expect(fromPeer?.buttonTitle == "UPDATE AVAILABLE")
        #expect(fromPeer?.subtitle == "TAP TO UPDATE ON THE APP STORE")
    }

    @Test func pilotPresenceCarEncodingPreservesPaletteModuloForOlderBuilds() {
        for build in [1, 42, 104, 250] {
            for car in 0 ..< PilotPresence.carPaletteStride {
                let encoded = PilotPresence.encodeCarField(car: car, build: build)
                // Older builds do `max(0, raw) % 8` in `CarSwatch.color`.
                #expect(encoded % PilotPresence.carPaletteStride == car)
                let decoded = PilotPresence.decodeCarField(encoded)
                #expect(decoded.car == car)
                #expect(decoded.build == build)
            }
        }

        // Legacy records with raw car 0..<8 decode with nil build.
        for car in 0 ..< PilotPresence.carPaletteStride {
            let decoded = PilotPresence.decodeCarField(car)
            #expect(decoded.car == car)
            #expect(decoded.build == nil)
        }
    }
}
