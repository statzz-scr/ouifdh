import Foundation
import Vision
import ARKit
import Combine
import CoreGraphics

/// Hand tracker using palm-normalized pinch hysteresis & exponential time-based smoothing
/// modeled directly on vrmonitor/public/gesture.js for rock-solid, jitter-free control.
final class HandTracker: ObservableObject {
    /// Normalized cursor position in viewport coordinates (0...1, top-left origin).
    @Published var cursorPosition: CGPoint?
    /// True when thumb tip and index tip are pinched together.
    @Published var isPinching: Bool = false
    /// Estimated LiDAR depth of the hand (in meters) when available.
    @Published var handDepthMeters: Float?

    private let processingQueue = DispatchQueue(label: "com.spatial.handtracker", qos: .userInteractive)
    private var isProcessing = false
    private let handPoseRequest: VNDetectHumanHandPoseRequest = {
        let req = VNDetectHumanHandPoseRequest()
        req.maximumHandCount = 1
        return req
    }()

    // Exact palm-normalized hysteresis thresholds from vrmonitor/public/gesture.js
    private let pinchStartRatio: CGFloat = 0.25
    private let pinchEndRatio: CGFloat = 0.42
    private var wasPinching = false

    // Time-based exponential smoothing (55ms time constant)
    private var smoothedPoint: CGPoint?
    private var lastUpdateMs: Double = 0

    func process(frame: ARFrame) {
        guard !isProcessing else { return }
        isProcessing = true

        let pixelBuffer = frame.capturedImage
        let depthMap = (frame.smoothedSceneDepth ?? frame.sceneDepth)?.depthMap
        let nowMs = frame.timestamp * 1000.0

        processingQueue.async { [weak self] in
            guard let self else { return }
            defer { self.isProcessing = false }

            // ARFrame in landscape uses .up orientation for natural horizontal alignment
            let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
            do {
                try handler.perform([self.handPoseRequest])
                guard let observation = self.handPoseRequest.results?.first else {
                    if nowMs - self.lastUpdateMs > 200 {
                        self.wasPinching = false
                        self.smoothedPoint = nil
                        DispatchQueue.main.async {
                            self.cursorPosition = nil
                            self.isPinching = false
                            self.handDepthMeters = nil
                        }
                    }
                    return
                }

                let thumbTip = try observation.recognizedPoint(.thumbTip)
                let indexTip = try observation.recognizedPoint(.indexTip)
                let wrist = try observation.recognizedPoint(.wrist)
                let middleMCP = try observation.recognizedPoint(.middleMCP)

                guard thumbTip.confidence > 0.45,
                      indexTip.confidence > 0.45,
                      wrist.confidence > 0.35,
                      middleMCP.confidence > 0.35 else {
                    return
                }

                // Palm size normalizes pinch threshold regardless of hand distance
                let palm = max(0.05, hypot(wrist.location.x - middleMCP.location.x, wrist.location.y - middleMCP.location.y))
                let pinchDist = hypot(thumbTip.location.x - indexTip.location.x, thumbTip.location.y - indexTip.location.y)
                let pinchRatio = pinchDist / palm

                let currentlyPinching: Bool
                if self.wasPinching {
                    currentlyPinching = pinchRatio < self.pinchEndRatio
                } else {
                    currentlyPinching = pinchRatio < self.pinchStartRatio
                }
                self.wasPinching = currentlyPinching

                // Midpoint between thumb & index tip (converted from bottom-left to top-left origin)
                let midX = (thumbTip.location.x + indexTip.location.x) * 0.5
                let midY = 1.0 - (thumbTip.location.y + indexTip.location.y) * 0.5
                let rawPoint = CGPoint(x: midX, y: midY)

                // Time-based exponential smoothing matching vrmonitor/public/gesture.js
                let dt = max(0, nowMs - self.lastUpdateMs)
                self.lastUpdateMs = nowMs
                let gain = CGFloat(1.0 - exp(-dt / 55.0))

                let nextPoint: CGPoint
                if let prev = self.smoothedPoint, dt < 200 {
                    nextPoint = CGPoint(
                        x: prev.x + (rawPoint.x - prev.x) * gain,
                        y: prev.y + (rawPoint.y - prev.y) * gain
                    )
                } else {
                    nextPoint = rawPoint
                }
                self.smoothedPoint = nextPoint

                let sampledDepth = self.sampleDepth(at: nextPoint, in: depthMap)

                DispatchQueue.main.async {
                    self.cursorPosition = nextPoint
                    self.isPinching = currentlyPinching
                    self.handDepthMeters = sampledDepth
                }
            } catch {
                // Ignore transient frame errors
            }
        }
    }

    private func sampleDepth(at normalizedPoint: CGPoint, in depthMap: CVPixelBuffer?) -> Float? {
        guard let depthMap else { return nil }
        CVPixelBufferLockBaseAddress(depthMap, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }

        let width = CVPixelBufferGetWidth(depthMap)
        let height = CVPixelBufferGetHeight(depthMap)
        guard width > 0, height > 0, let baseAddress = CVPixelBufferGetBaseAddress(depthMap) else {
            return nil
        }

        let x = max(0, min(width - 1, Int(normalizedPoint.x * CGFloat(width))))
        let y = max(0, min(height - 1, Int(normalizedPoint.y * CGFloat(height))))
        let buffer = baseAddress.assumingMemoryBound(to: Float32.self)
        let depth = buffer[y * width + x]
        return (depth.isFinite && depth > 0.05 && depth < 5.0) ? depth : nil
    }
}
