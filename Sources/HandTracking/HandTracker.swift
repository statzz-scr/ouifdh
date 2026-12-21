import Foundation
import Vision
import ARKit
import Combine
import CoreGraphics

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

    // Pinch hysteresis thresholds (normalized image distance)
    private let pinchStartThreshold: CGFloat = 0.048
    private let pinchEndThreshold: CGFloat = 0.072
    private var wasPinching = false

    // Smoothing
    private var smoothedPoint: CGPoint?
    private let smoothingFactor: CGFloat = 0.28

    func process(frame: ARFrame) {
        guard !isProcessing else { return }
        isProcessing = true

        let pixelBuffer = frame.capturedImage
        let depthMap = (frame.smoothedSceneDepth ?? frame.sceneDepth)?.depthMap

        processingQueue.async { [weak self] in
            guard let self else { return }
            defer { self.isProcessing = false }

            let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .right, options: [:])
            do {
                try handler.perform([self.handPoseRequest])
                guard let observation = self.handPoseRequest.results?.first else {
                    self.wasPinching = false
                    self.smoothedPoint = nil
                    DispatchQueue.main.async {
                        self.cursorPosition = nil
                        self.isPinching = false
                        self.handDepthMeters = nil
                    }
                    return
                }

                let thumbTip = try observation.recognizedPoint(.thumbTip)
                let indexTip = try observation.recognizedPoint(.indexTip)

                guard thumbTip.confidence > 0.35, indexTip.confidence > 0.35 else {
                    DispatchQueue.main.async {
                        self.isPinching = false
                    }
                    return
                }

                // Vision coordinates are bottom-left origin; convert to top-left origin.
                let rawIndex = CGPoint(x: indexTip.location.x, y: 1.0 - indexTip.location.y)
                let dx = thumbTip.location.x - indexTip.location.x
                let dy = thumbTip.location.y - indexTip.location.y
                let pinchDistance = hypot(dx, dy)

                let currentlyPinching: Bool
                if self.wasPinching {
                    currentlyPinching = pinchDistance < self.pinchEndThreshold
                } else {
                    currentlyPinching = pinchDistance < self.pinchStartThreshold
                }
                self.wasPinching = currentlyPinching

                let nextPoint: CGPoint
                if let prev = self.smoothedPoint {
                    nextPoint = CGPoint(
                        x: prev.x + (rawIndex.x - prev.x) * self.smoothingFactor,
                        y: prev.y + (rawIndex.y - prev.y) * self.smoothingFactor
                    )
                } else {
                    nextPoint = rawIndex
                }
                self.smoothedPoint = nextPoint

                let sampledDepth = self.sampleDepth(at: nextPoint, in: depthMap)

                DispatchQueue.main.async {
                    self.cursorPosition = nextPoint
                    self.isPinching = currentlyPinching
                    self.handDepthMeters = sampledDepth
                }
            } catch {
                // Keep previous state gently without spamming logs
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
