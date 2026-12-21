import Foundation
import ARKit
import Combine
import simd
import CoreVideo

final class ARSessionManager: NSObject, ObservableObject, ARSessionDelegate {
    let session = ARSession()

    /// Current camera frame pixel buffer for ultra-low-latency passthrough rendering.
    @Published var currentPixelBuffer: CVPixelBuffer?
    /// Smoothed 6-DoF parallax offset in points for the floating window.
    @Published var headParallaxOffset: CGSize = .zero
    /// Subtle tilt rotation (in degrees) for natural visionOS depth feel.
    @Published var headRollDegrees: Double = 0.0
    /// Whether LiDAR scene depth is actively supported and streaming.
    @Published var isLiDARActive: Bool = false
    /// Nearest LiDAR depth sample near screen center (in meters), useful for occlusion checks.
    @Published var centerDepthMeters: Float?
    /// ARKit tracking state summary string.
    @Published var trackingStatusText: String = "Initializing AR..."
    /// Whether the user appears to be moving rapidly or looking sharply away.
    @Published var isUserLookingAway: Bool = false

    weak var handTracker: HandTracker?

    private var anchorTransform: simd_float4x4?
    private var smoothedParallax: CGSize = .zero
    private var smoothedRoll: Double = 0.0
    private let parallaxSmoothing: CGFloat = 0.18
    private var isHandTrackingEnabled: Bool = true

    override init() {
        super.init()
        session.delegate = self
    }

    func setHandTrackingEnabled(_ enabled: Bool) {
        isHandTrackingEnabled = enabled
    }

    func start() {
        guard ARWorldTrackingConfiguration.isSupported else {
            trackingStatusText = "ARWorldTracking not supported on this device."
            return
        }

        let config = ARWorldTrackingConfiguration()
        config.planeDetection = [.horizontal, .vertical]
        config.isAutoFocusEnabled = true

        // Pick the sharpest 60 fps video format on iPhone 16 Pro
        let formats = ARWorldTrackingConfiguration.supportedVideoFormats
        if let bestFormat = formats
            .filter({ $0.framesPerSecond >= 60 })
            .max(by: { $0.imageResolution.width * $0.imageResolution.height < $1.imageResolution.width * $1.imageResolution.height }) {
            config.videoFormat = bestFormat
        }

        // Enable LiDAR depth (same tech used by the Measure app)
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth) {
            config.frameSemantics.insert(.smoothedSceneDepth)
            isLiDARActive = true
        } else if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            config.frameSemantics.insert(.sceneDepth)
            isLiDARActive = true
        } else {
            isLiDARActive = false
        }

        session.run(config, options: [.resetTracking, .removeExistingAnchors])
    }

    func pause() {
        session.pause()
    }

    /// Locks the floating window directly in front of the viewer's current head pose.
    func recenter() {
        anchorTransform = session.currentFrame?.camera.transform
        smoothedParallax = .zero
        smoothedRoll = 0.0
        DispatchQueue.main.async {
            self.headParallaxOffset = .zero
            self.headRollDegrees = 0.0
            self.isUserLookingAway = false
        }
    }

    // MARK: - ARSessionDelegate

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let camTransform = frame.camera.transform

        if anchorTransform == nil {
            anchorTransform = camTransform
        }

        // Forward camera frame to Vision hand tracker off the main thread
        if isHandTrackingEnabled {
            handTracker?.process(frame: frame)
        }

        // Compute relative head pose from anchor for smooth 6-DoF parallax
        let parallax = computeParallax(current: camTransform, anchor: anchorTransform ?? camTransform)
        let depthSample = sampleCenterLiDARDepth(frame: frame)
        let lookingAway = abs(parallax.yaw) > 0.62 || abs(parallax.pitch) > 0.45

        smoothedParallax = CGSize(
            width: smoothedParallax.width + (parallax.offset.width - smoothedParallax.width) * parallaxSmoothing,
            height: smoothedParallax.height + (parallax.offset.height - smoothedParallax.height) * parallaxSmoothing
        )
        smoothedRoll = smoothedRoll + (parallax.rollDeg - smoothedRoll) * 0.15

        let status: String
        switch frame.camera.trackingState {
        case .normal:
            status = isLiDARActive ? "LiDAR 6-DoF Active" : "6-DoF Active"
        case .limited(let reason):
            switch reason {
            case .initializing: status = "Calibrating sensors…"
            case .excessiveMotion: status = "Slow down head movement"
            case .insufficientFeatures: status = "Need more light/texture"
            case .relocalizing: status = "Relocalizing…"
            @unknown default: status = "Tracking limited"
            }
        case .notAvailable:
            status = "Tracking unavailable"
        }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.currentPixelBuffer = frame.capturedImage
            self.headParallaxOffset = self.smoothedParallax
            self.headRollDegrees = self.smoothedRoll
            self.centerDepthMeters = depthSample
            self.trackingStatusText = status
            self.isUserLookingAway = lookingAway
        }
    }

    private func computeParallax(current: simd_float4x4, anchor: simd_float4x4) -> (offset: CGSize, yaw: Float, pitch: Float, rollDeg: Double) {
        let rel = simd_mul(simd_inverse(anchor), current)
        // Extract approximate yaw/pitch/roll from relative rotation matrix
        let yaw = atan2(rel.columns.0.z, rel.columns.2.z)
        let pitch = asin(max(-1.0, min(1.0, -rel.columns.1.z)))
        let roll = atan2(rel.columns.1.x, rel.columns.1.y)

        // Extract translational sway (meters) for subtle positional parallax
        let tx = rel.columns.3.x
        let ty = rel.columns.3.y

        // Map radians & meters into gentle screen-space points so the window stays pinned in space
        let px = CGFloat(-yaw * 260.0 - tx * 120.0)
        let py = CGFloat(pitch * 220.0 + ty * 120.0)

        let clampedX = max(-260, min(260, px))
        let clampedY = max(-180, min(180, py))
        let rollDeg = Double(roll * 180.0 / .pi) * 0.25

        return (CGSize(width: clampedX, height: clampedY), yaw, pitch, rollDeg)
    }

    private func sampleCenterLiDARDepth(frame: ARFrame) -> Float? {
        guard let depthMap = (frame.smoothedSceneDepth ?? frame.sceneDepth)?.depthMap else {
            return nil
        }
        CVPixelBufferLockBaseAddress(depthMap, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }

        let width = CVPixelBufferGetWidth(depthMap)
        let height = CVPixelBufferGetHeight(depthMap)
        guard width > 0, height > 0, let baseAddress = CVPixelBufferGetBaseAddress(depthMap) else {
            return nil
        }

        let floatBuffer = baseAddress.assumingMemoryBound(to: Float32.self)
        let centerIndex = (height / 2) * width + (width / 2)
        let depth = floatBuffer[centerIndex]
        return (depth.isFinite && depth > 0.05 && depth < 12.0) ? depth : nil
    }
}
