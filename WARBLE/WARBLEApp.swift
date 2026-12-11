import SwiftUI
import WARBLECore

@main
struct WARBLEApp: App {
    @State private var tuning: TrackTuningStore

    init() {
        // Custom tracks have to be in the catalog before anything reads it:
        // TrackTuningStore drops a saved trackID the catalog does not know,
        // so loading these late silently reset the pilot back to a stock
        // track and hid every track they had built.
        CustomTrackStore.shared.load()
        // Before anything reads a setting: hands the 2026-12-10 defaults to
        // players who still have an untouched old one saved.
        DefaultsMigration.run(isPhone: UIDevice.current.userInterfaceIdiom == .phone)
        _tuning = State(initialValue: TrackTuningStore())
        // Before the first scene builds: it paints from `FeatureInk`.
        _ = FeatureLookStore.shared
    }

    var body: some Scene {
        WindowGroup {
            RootView(tuning: tuning)
                .preferredColorScheme(.dark)
                .statusBarHidden()
                .persistentSystemOverlays(.hidden)
        }
    }
}
