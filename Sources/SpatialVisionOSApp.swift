import SwiftUI

@main
struct SpatialVisionOSApp: App {
    @StateObject private var settings = VisorSettings()
    @StateObject private var arManager = ARSessionManager()
    @StateObject private var handTracker = HandTracker()
    @StateObject private var webModel = SpatialWebViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(settings)
                .environmentObject(arManager)
                .environmentObject(handTracker)
                .environmentObject(webModel)
                .preferredColorScheme(.dark)
                .statusBarHidden(true)
                .persistentSystemOverlays(.hidden)
                .onAppear {
                    UIApplication.shared.isIdleTimerDisabled = true
                    arManager.handTracker = handTracker
                    arManager.start()
                }
                .onDisappear {
                    UIApplication.shared.isIdleTimerDisabled = false
                    arManager.pause()
                }
        }
    }
}
