import Foundation
import ARKit
import Combine
import simd
import CoreVideo

/// Real-time 6-DoF ARKit + LiDAR head tracker using true quaternion math (unclamped).
/// When you turn your head away, the virtual window genuinely stays pinned in real space
/// and rotates cleanly off the screen.
final class ARSessionManager: NSObject, ObservableObject, ARSessionDelegate {
    let session = ARSession()

    /// Current camera frame pixel buffer for passthrough rendering.
    @Published var currentPixelBuffer: CVPixelBuffer?
    /// Relative head orientation quaternion (current relative to recentered reference).
    @Published var relativeRotation: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    /// Relative 3D head translation in meters (current relative to recentered reference).
    @Published var relativeTranslation: SIMD3<Float> = .zero
    /// Screen-space 3D projected center offset (unclamped so the window can leave the screen!).
    @Published var projectedOffset: CGSize = .zero
    /// Apparent roll angle in degrees matching the real-world horizon.
    @Published var rollDegrees: Double = 0.0
    /// Whether the window is currently in front of the viewer (dz < 0).
    @Published var isWindowInFront: Bool = true
    /// Whether LiDAR scene depth is actively streaming.
    @Published var isLiDARActive: Bool = false
    /// Nearest LiDAR depth sample near screen center (in meters).
    @Published var centerDepthMeters: Float?
    /// ARKit tracking state summary string.
    @Published var trackingStatusText: String = "Initializing AR..."
    /// True when the viewer turns away far enough that the window leaves their view.
    @Published var isUserLookingAway: Bool = false

    weak var handTracker: HandTracker?

    private var anchorTransform: simd_float4x4?
    private var anchorQuat: simd_quatf?
    private var anchorPos: SIMD3<Float> = .zero
    private var isHandTrackingEnabled: Bool = true

    /// Virtual focal length in points (updated from StereoVisorView viewport size).
    var focalLengthPoints: CGFloat = 320.0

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

        // Choose the sharpest 60 fps Wide camera format on iPhone 16 Pro
        let formats = ARWorldTrackingConfiguration.supportedVideoFormats
        if let bestFormat = formats
            .filter({ $0.framesPerSecond >= 60 })
            .max(by: { $0.imageResolution.width * $0.imageResolution.height < $1.imageResolution.width * $1.imageResolution.height }) {
            config.videoFormat = bestFormat
        }

        // Enable LiDAR depth (same tech as Apple's Measure app)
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
        guard let frame = session.currentFrame else { return }
        let t = frame.camera.transform
        anchorTransform = t
        anchorQuat = simd_quatf(t)
        anchorPos = SIMD3<Float>(t.columns.3.x, t.columns.3.y, t.columns.3.z)

        DispatchQueue.main.async {
            self.relativeRotation = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
            self.relativeTranslation = .zero
            self.projectedOffset = .zero
            self.rollDegrees = 0.0
            self.isWindowInFront = true
            self.isUserLookingAway = false
        }
    }

    // MARK: - ARSessionDelegate

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let camTransform = frame.camera.transform
        let currentQuat = simd_quatf(camTransform)
        let currentPos = SIMD3<Float>(camTransform.columns.3.x, camTransform.columns.3.y, camTransform.columns.3.z)

        if anchorTransform == nil {
            anchorTransform = camTransform
            anchorQuat = currentQuat
            anchorPos = currentPos
        }

        if isHandTrackingEnabled {
            handTracker?.process(frame: frame)
        }

        // Compute true relative rotation qRel = qCurrent^-1 * qAnchor (same principle as vrmonitor)
        let refQuat = anchorQuat ?? currentQuat
        let qRel = currentQuat.inverse * refQuat
        let relPos = currentPos - anchorPos

        // Transform the anchor's forward ray (0, 0, -1) into the current camera's coordinate frame
        let dir = qRel.act(SIMD3<Float>(0, 0, -1))
        let up = qRel.act(SIMD3<Float>(0, 1, 0))

        let inFront = dir.z < -0.08
        // Pinhole projection with NO clamping so the window genuinely moves off screen when you look away
        let safeZ = max(0.08, -dir.z)
        let f = Float(focalLengthPoints)
        let projX = CGFloat(f * dir.x / safeZ - relPos.x * f * 0.45)
        let projY = CGFloat(-f * dir.y / safeZ + relPos.y * f * 0.45)
        let rollDeg = Double(atan2(up.x, up.y) * 180.0 / .pi)

        let depthSample = sampleCenterLiDARDepth(frame: frame)
        let lookingAway = !inFront || abs(dir.x) > 0.72 || abs(dir.y) > 0.55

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

        // Publish directly on main thread with NO artificial lag/clamping
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.currentPixelBuffer = frame.capturedImage
            self.relativeRotation = qRel
            self.relativeTranslation = relPos
            self.projectedOffset = CGSize(width: projX, height: projY)
            self.rollDegrees = rollDeg
            self.isWindowInFront = inFront
            self.centerDepthMeters = depthSample
            self.trackingStatusText = status
            self.isUserLookingAway = lookingAway
        }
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
