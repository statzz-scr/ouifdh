import Foundation
import Vision
import ARKit
import Combine
import CoreGraphics

struct TrackedHand: Identifiable, Equatable {
    let id: Int
    /// Normalized screen-space midpoint between thumb & index tip (0...1, top-left origin).
    let position: CGPoint
    /// True when thumb tip and index tip are pinched together.
    let isPinching: Bool
    /// Palm-normalized pinch ratio (lower = closer pinch).
    let pinchRatio: CGFloat
    /// Estimated LiDAR depth of the hand in meters (when available).
    let depthMeters: Float?
}

/// 2-hand tracker with palm-normalized pinch hysteresis, exponential time smoothing,
/// and per-hand LiDAR depth sampling for 3D "sheet of paper" rotation & resizing.
final class HandTracker: ObservableObject {
    @Published var hands: [TrackedHand] = []

    private let processingQueue = DispatchQueue(label: "com.spatial.handtracker", qos: .userInteractive)
    private var isProcessing = false
    private let handPoseRequest: VNDetectHumanHandPoseRequest = {
        let req = VNDetectHumanHandPoseRequest()
        req.maximumHandCount = 2
        return req
    }()

    // Tightened palm-normalized pinch thresholds so an open hand never triggers a false pinch
    private let pinchStartRatio: CGFloat = 0.18
    private let pinchEndRatio: CGFloat = 0.30
    private var pinchingIds: Set<Int> = []
    private var smoothedPoints: [Int: CGPoint] = [:]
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

            let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
            do {
                try handler.perform([self.handPoseRequest])
                guard let observations = self.handPoseRequest.results, !observations.isEmpty else {
                    // NO hand prediction: clear immediately when the hand is not directly visible.
                    self.pinchingIds.removeAll()
                    self.smoothedPoints.removeAll()
                    DispatchQueue.main.async {
                        self.hands = []
                    }
                    return
                }

                let dt = max(0, nowMs - self.lastUpdateMs)
                self.lastUpdateMs = nowMs
                let gain = CGFloat(1.0 - exp(-dt / 55.0))

                // Sort observations left-to-right for stable hand IDs (0 = left, 1 = right)
                let sorted = observations.sorted { obsA, obsB in
                    let ax = (try? obsA.recognizedPoint(.wrist).location.x) ?? 0
                    let bx = (try? obsB.recognizedPoint(.wrist).location.x) ?? 0
                    return ax < bx
                }

                var nextHands: [TrackedHand] = []
                for (idx, obs) in sorted.enumerated() {
                    guard let thumbTip = try? obs.recognizedPoint(.thumbTip),
                          let indexTip = try? obs.recognizedPoint(.indexTip),
                          let wrist = try? obs.recognizedPoint(.wrist),
                          let middleMCP = try? obs.recognizedPoint(.middleMCP),
                          thumbTip.confidence > 0.40,
                          indexTip.confidence > 0.40,
                          wrist.confidence > 0.30,
                          middleMCP.confidence > 0.30 else {
                        continue
                    }

                    let palm = max(0.05, hypot(wrist.location.x - middleMCP.location.x, wrist.location.y - middleMCP.location.y))
                    let pinchDist = hypot(thumbTip.location.x - indexTip.location.x, thumbTip.location.y - indexTip.location.y)
                    let ratio = pinchDist / palm

                    let wasPinching = self.pinchingIds.contains(idx)
                    let isPinching = wasPinching ? (ratio < self.pinchEndRatio) : (ratio < self.pinchStartRatio)
                    if isPinching {
                        self.pinchingIds.insert(idx)
                    } else {
                        self.pinchingIds.remove(idx)
                    }

                    let rawPoint = CGPoint(
                        x: (thumbTip.location.x + indexTip.location.x) * 0.5,
                        y: 1.0 - (thumbTip.location.y + indexTip.location.y) * 0.5
                    )

                    let smoothed: CGPoint
                    if let prev = self.smoothedPoints[idx], dt < 220 {
                        smoothed = CGPoint(
                            x: prev.x + (rawPoint.x - prev.x) * gain,
                            y: prev.y + (rawPoint.y - prev.y) * gain
                        )
                    } else {
                        smoothed = rawPoint
                    }
                    self.smoothedPoints[idx] = smoothed

                    // Sample LiDAR depth at the solid palm center (nearest of 5x5 patch)
                    let palmCenter = CGPoint(
                        x: (wrist.location.x + middleMCP.location.x) * 0.5,
                        y: 1.0 - (wrist.location.y + middleMCP.location.y) * 0.5
                    )
                    let depth = self.sampleNearestDepth(around: palmCenter, in: depthMap)
                    nextHands.append(TrackedHand(
                        id: idx,
                        position: smoothed,
                        isPinching: isPinching,
                        pinchRatio: ratio,
                        depthMeters: depth
                    ))
                }

                DispatchQueue.main.async {
                    self.hands = nextHands
                }
            } catch {
                // Ignore transient Vision errors
            }
        }
    }

    private func sampleNearestDepth(around normalizedPoint: CGPoint, in depthMap: CVPixelBuffer?) -> Float? {
        guard let depthMap else { return nil }
        CVPixelBufferLockBaseAddress(depthMap, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }

        let width = CVPixelBufferGetWidth(depthMap)
        let height = CVPixelBufferGetHeight(depthMap)
        guard width > 0, height > 0, let baseAddress = CVPixelBufferGetBaseAddress(depthMap) else {
            return nil
        }

        let cx = max(0, min(width - 1, Int(normalizedPoint.x * CGFloat(width))))
        let cy = max(0, min(height - 1, Int(normalizedPoint.y * CGFloat(height))))
        let buffer = baseAddress.assumingMemoryBound(to: Float32.self)

        // Take nearest valid depth in a 5x5 window so background wall pixels don't pollute hand depth
        var nearest: Float = .greatestFiniteMagnitude
        for dy in -2...2 {
            let y = cy + dy
            if y < 0 || y >= height { continue }
            for dx in -2...2 {
                let x = cx + dx
                if x < 0 || x >= width { continue }
                let d = buffer[y * width + x]
                if d.isFinite && d > 0.10 && d < 2.2 && d < nearest {
                    nearest = d
                }
            }
        }
        return nearest < .greatestFiniteMagnitude ? nearest : nil
    }
}
