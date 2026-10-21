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
