import Foundation
import Combine
import CoreGraphics

final class VisorSettings: ObservableObject {
    @Published var enableStereoMode: Bool {
        didSet { UserDefaults.standard.set(enableStereoMode, forKey: "enableStereoMode") }
    }
    @Published var enableLiDAROcclusion: Bool {
        didSet { UserDefaults.standard.set(enableLiDAROcclusion, forKey: "enableLiDAROcclusion") }
    }
    @Published var enableHandTracking: Bool {
        didSet { UserDefaults.standard.set(enableHandTracking, forKey: "enableHandTracking") }
    }
    /// Extra inner padding (in points) so the Dynamic Island and headset plastic never clip the window.
    @Published var cutoutPadding: Double {
        didSet { UserDefaults.standard.set(cutoutPadding, forKey: "cutoutPadding") }
    }
    /// Stereo eye separation offset (in points) for comfortable viewing inside a visor.
    @Published var ipdOffsetPoints: Double {
        didSet { UserDefaults.standard.set(ipdOffsetPoints, forKey: "ipdOffsetPoints") }
    }
    /// Relative scale of the floating spatial window (0.55 ... 1.15).
    @Published var windowScale: Double {
        didSet { UserDefaults.standard.set(windowScale, forKey: "windowScale") }
    }
    /// Virtual distance of the window from the viewer in meters (1.0 ... 3.5).
    @Published var windowDistance: Double {
        didSet { UserDefaults.standard.set(windowDistance, forKey: "windowDistance") }
    }
    /// 2D offset from the center of the visor viewport (for dragging).
    @Published var windowOffset: CGSize = .zero
    /// Current URL string shown in the spatial browser.
    @Published var currentURLString: String = "https://www.youtube.com"
    /// Toggle for the quick calibration drawer.
    @Published var showCalibration: Bool = false

    init() {
        let defaults = UserDefaults.standard
        self.enableStereoMode = defaults.object(forKey: "enableStereoMode") as? Bool ?? true
        self.enableLiDAROcclusion = defaults.object(forKey: "enableLiDAROcclusion") as? Bool ?? true
        self.enableHandTracking = defaults.object(forKey: "enableHandTracking") as? Bool ?? true
        self.cutoutPadding = defaults.object(forKey: "cutoutPadding") as? Double ?? 24.0
        self.ipdOffsetPoints = defaults.object(forKey: "ipdOffsetPoints") as? Double ?? 8.0
        self.windowScale = defaults.object(forKey: "windowScale") as? Double ?? 0.88
        self.windowDistance = defaults.object(forKey: "windowDistance") as? Double ?? 1.8
    }

    func resetWindowPlacement() {
        windowOffset = .zero
        windowScale = 0.88
        windowDistance = 1.8
    }
}
