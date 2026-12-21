import SwiftUI

@main
struct SpatialVisionOSApp: App {
    @StateObject private var handTracker = HandTracker()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(handTracker)
                .preferredColorScheme(.dark)
                .statusBarHidden(true)
                .persistentSystemOverlays(.hidden)
                .onAppear {
                    UIApplication.shared.isIdleTimerDisabled = true
                }
                .onDisappear {
                    UIApplication.shared.isIdleTimerDisabled = false
                }
        }
    }
}
