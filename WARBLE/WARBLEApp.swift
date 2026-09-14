import SwiftUI
import WARBLECore

@main
struct WARBLEApp: App {
    @State private var tuning = TrackTuningStore()

    var body: some Scene {
        WindowGroup {
            RootView(tuning: tuning)
                .preferredColorScheme(.dark)
                .statusBarHidden()
                .persistentSystemOverlays(.hidden)
        }
    }
}
