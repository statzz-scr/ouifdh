import SwiftUI
import RealityKit
import ARKit
import UIKit
import simd

struct RealitySpatialView: UIViewRepresentable {
    @ObservedObject var handTracker: HandTracker
    @Binding var showRoomMesh: Bool
    @Binding var enableHandTracking: Bool
    @Binding var windowScale: Float
    @Binding var statusText: String
    @Binding var lidarDepthText: String
    @Binding var placeTrigger: Int
    @Binding var resetRoomTrigger: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> ARView {
        let arView = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
        arView.environment.background = .cameraFeed()
        arView.environment.sceneUnderstanding.options = [.occlusion, .receivesLighting]

        let coordinator = context.coordinator
        coordinator.arView = arView
        arView.session.delegate = coordinator

        coordinator.startNewRoomSession(in: arView)
        return arView
    }

    func updateUIView(_ arView: ARView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self

        // Toggle visible LiDAR room mesh overlay (Measure-app style wall/furniture wireframe)
        if showRoomMesh {
            if !arView.debugOptions.contains(.showSceneUnderstanding) {
                arView.debugOptions.insert(.showSceneUnderstanding)
            }
        } else {
            if arView.debugOptions.contains(.showSceneUnderstanding) {
                arView.debugOptions.remove(.showSceneUnderstanding)
            }
        }

        // Apply external window scale slider
        coordinator.applyScale(windowScale)

        // Handle "Pin Window Here" button
        if coordinator.lastPlaceTrigger != placeTrigger {
            coordinator.lastPlaceTrigger = placeTrigger
            coordinator.placeWindowInFrontOfCamera()
        }

        // Handle "Reset Room Map" button
        if coordinator.lastResetRoomTrigger != resetRoomTrigger {
            coordinator.lastResetRoomTrigger = resetRoomTrigger
            coordinator.startNewRoomSession(in: arView)
        }
    }

    final class Coordinator: NSObject, ARSessionDelegate {
        var parent: RealitySpatialView
        weak var arView: ARView?

        var lastPlaceTrigger: Int = 0
        var lastResetRoomTrigger: Int = 0

        private var windowAnchor: AnchorEntity?
        private var windowEntity: ModelEntity?
        private var hasAutoPlaced = false

        // 1-hand & 2-hand "sheet of paper" gesture state
        private var initialPinchSpan: Float?
        private var initialScale: Float = 1.0
        private var initialYaw: Float = 0.0
        private var grabStartAnchorPos: SIMD3<Float>?
        private var grabStartHandOffset: SIMD3<Float>?
        private var grabStartDepth: Float?
        private var smoothedDepthDelta: Float = 0.0
        private var panelVelocity: SIMD3<Float> = .zero
        private var targetAnchorPos: SIMD3<Float>?
        private var lastUpdateTime: TimeInterval = 0

        init(parent: RealitySpatialView) {
            self.parent = parent
            self.lastPlaceTrigger = parent.placeTrigger
            self.lastResetRoomTrigger = parent.resetRoomTrigger
        }

        func startNewRoomSession(in arView: ARView) {
            // Remove any previous room anchor
            if let existing = windowAnchor {
                arView.scene.removeAnchor(existing)
                windowAnchor = nil
                windowEntity = nil
            }
            hasAutoPlaced = false

            guard ARWorldTrackingConfiguration.isSupported else {
                DispatchQueue.main.async {
                    self.parent.statusText = "ARWorldTracking not supported"
                }
                return
            }

            let config = ARWorldTrackingConfiguration()
            config.planeDetection = [.horizontal, .vertical]
            config.isAutoFocusEnabled = true

            // Pick sharpest 60 fps Wide format on iPhone 16 Pro
            let formats = ARWorldTrackingConfiguration.supportedVideoFormats
            if let best = formats
                .filter({ $0.framesPerSecond >= 60 })
                .max(by: { $0.imageResolution.width * $0.imageResolution.height < $1.imageResolution.width * $1.imageResolution.height }) {
                config.videoFormat = best
            }

            // Full Measure-app LiDAR room mesh reconstruction
            if ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification) {
                config.sceneReconstruction = .meshWithClassification
            } else if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
                config.sceneReconstruction = .mesh
            }

            // Real depth occlusion for hands / people / walls
            if ARWorldTrackingConfiguration.supportsFrameSemantics(.personSegmentationWithDepth) {
                config.frameSemantics.insert(.personSegmentationWithDepth)
            }
            if ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth) {
                config.frameSemantics.insert(.smoothedSceneDepth)
            } else if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
                config.frameSemantics.insert(.sceneDepth)
            }

            arView.session.run(config, options: [.resetTracking, .removeExistingAnchors])

            DispatchQueue.main.async {
                self.parent.statusText = "Mapping room with LiDAR…"
            }
        }

        func placeWindowInFrontOfCamera() {
            guard let arView, let frame = arView.session.currentFrame else { return }

            let cam = frame.camera.transform
            let camPos = SIMD3<Float>(cam.columns.3.x, cam.columns.3.y, cam.columns.3.z)
            let forward = -SIMD3<Float>(cam.columns.2.x, cam.columns.2.y, cam.columns.2.z)
            let flatForward = normalize(SIMD3<Float>(forward.x, 0, forward.z))
            // Spawn right at arm's reach (0.78 m) so you can immediately touch & pinch the window
            let targetPos = camPos + flatForward * 0.78

            // Face the camera horizontally
            let yaw = atan2(camPos.x - targetPos.x, camPos.z - targetPos.z)
            let orientation = simd_quatf(angle: yaw, axis: SIMD3<Float>(0, 1, 0))

            if let existing = windowAnchor {
                arView.scene.removeAnchor(existing)
            }

            let anchor = AnchorEntity(world: targetPos)
            anchor.orientation = orientation

            let entity = buildVisionOSWindowEntity()
            let s = parent.windowScale
            entity.scale = SIMD3<Float>(s, s, s)
            anchor.addChild(entity)
            arView.scene.addAnchor(anchor)

            self.windowAnchor = anchor
            self.windowEntity = entity
            self.hasAutoPlaced = true
        }

        func applyScale(_ scale: Float) {
            windowEntity?.scale = SIMD3<Float>(scale, scale, scale)
        }

        private func buildVisionOSWindowEntity() -> ModelEntity {
            let width: Float = 0.72
            let height: Float = 0.44
            let mesh = MeshResource.generatePlane(width: width, height: height, cornerRadius: 0.045)

            var material = UnlitMaterial()
            if let cgImage = Self.makeVisionOSTestWindowImage(size: CGSize(width: 1280, height: 780)),
               let texture = try? TextureResource.generate(from: cgImage, options: .init(semantic: .color)) {
                material.color = .init(texture: .init(texture))
            } else {
                material.color = .init(tint: UIColor(red: 0.08, green: 0.14, blue: 0.36, alpha: 0.94))
            }

            let mainPanel = ModelEntity(mesh: mesh, materials: [material])
            // Collision box so RealityKit hitTest strictly checks whether a pinching hand is ON the window
            mainPanel.collision = CollisionComponent(shapes: [.generateBox(width: width, height: height, depth: 0.06)])

            // Subtle glowing bottom grab bar (visionOS pill)
            let barMesh = MeshResource.generateBox(size: [0.22, 0.014, 0.008], cornerRadius: 0.007)
            let barMat = UnlitMaterial(color: UIColor.white.withAlphaComponent(0.85))
            let grabBar = ModelEntity(mesh: barMesh, materials: [barMat])
            grabBar.position = SIMD3<Float>(0, -height * 0.5 - 0.036, 0.005)
            mainPanel.addChild(grabBar)

            // Subtle left vertical glass pill toolbar
            let pillMesh = MeshResource.generateBox(size: [0.036, 0.16, 0.006], cornerRadius: 0.018)
            let pillMat = UnlitMaterial(color: UIColor.white.withAlphaComponent(0.32))
            let leftPill = ModelEntity(mesh: pillMesh, materials: [pillMat])
            leftPill.position = SIMD3<Float>(-width * 0.5 - 0.042, 0, 0.004)
            mainPanel.addChild(leftPill)

            return mainPanel
        }

        private static func makeVisionOSTestWindowImage(size: CGSize) -> CGImage? {
            let renderer = UIGraphicsImageRenderer(size: size)
            let img = renderer.image { ctx in
                let rect = CGRect(origin: .zero, size: size)
                let cg = ctx.cgContext

                // Deep cosmic visionOS-inspired gradient
                let colors = [
                    UIColor(red: 0.03, green: 0.06, blue: 0.20, alpha: 1).cgColor,
                    UIColor(red: 0.07, green: 0.19, blue: 0.44, alpha: 1).cgColor,
                    UIColor(red: 0.02, green: 0.05, blue: 0.14, alpha: 1).cgColor
                ]
                if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 0.55, 1]) {
                    cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
                }

                // Soft glass border highlight
                let borderRect = rect.insetBy(dx: 6, dy: 6)
                let borderPath = UIBezierPath(roundedRect: borderRect, cornerRadius: 68)
                UIColor.white.withAlphaComponent(0.38).setStroke()
                borderPath.lineWidth = 4
                borderPath.stroke()

                // Title text matching reference aesthetic
                let kicker = "SPATIAL VISIONOS · LIDAR ENGINE"
                let kickerAttrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 28, weight: .semibold),
                    .foregroundColor: UIColor.white.withAlphaComponent(0.75)
                ]
                kicker.draw(at: CGPoint(x: 96, y: 120), withAttributes: kickerAttrs)

                let title = "Anchored in\nReal Space"
                let titleAttrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 92, weight: .bold),
                    .foregroundColor: UIColor.white
                ]
                title.draw(at: CGPoint(x: 96, y: 175), withAttributes: titleAttrs)

                let body = "Walk away and come back — it stays right here.\n1-hand pinch moves it · 2-hand pinch resizes & tilts."
                let bodyAttrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 30, weight: .regular),
                    .foregroundColor: UIColor.white.withAlphaComponent(0.85)
                ]
                body.draw(at: CGPoint(x: 96, y: 425), withAttributes: bodyAttrs)

                // Decorative glowing orb
                let orbRect = CGRect(x: size.width - 420, y: 150, width: 320, height: 320)
                let orbColors = [
                    UIColor.cyan.withAlphaComponent(0.65).cgColor,
                    UIColor.blue.withAlphaComponent(0.05).cgColor
                ]
                if let orbGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: orbColors as CFArray, locations: [0, 1]) {
                    let center = CGPoint(x: orbRect.midX, y: orbRect.midY)
                    cg.drawRadialGradient(orbGrad, startCenter: center, startRadius: 10, endCenter: center, endRadius: 170, options: [])
                }

                // Bottom badge
                let pillRect = CGRect(x: 96, y: size.height - 150, width: 420, height: 74)
                let pillPath = UIBezierPath(roundedRect: pillRect, cornerRadius: 37)
                UIColor.white.withAlphaComponent(0.18).setFill()
                pillPath.fill()
                let badge = "LiDAR Wall & Hand Occlusion ON"
                let badgeAttrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 24, weight: .semibold),
                    .foregroundColor: UIColor.white
                ]
                badge.draw(at: CGPoint(x: 128, y: size.height - 127), withAttributes: badgeAttrs)
            }
            return img.cgImage
        }

        // MARK: - ARSessionDelegate

        func session(_ session: ARSession, didUpdate frame: ARFrame) {
            if parent.enableHandTracking {
                parent.handTracker.process(frame: frame)
            }

            // Auto-place once tracking is normal so the user immediately sees the room-locked window
            if !hasAutoPlaced, case .normal = frame.camera.trackingState {
                DispatchQueue.main.async {
                    self.placeWindowInFrontOfCamera()
                }
            }

            // Drive 1-hand drag & 2-hand "sheet of paper" resize/rotation
            if parent.enableHandTracking, let anchor = windowAnchor {
                updateHandInteraction(anchor: anchor, frame: frame)
            }

            // Sample center LiDAR depth
            let depthText: String
            if let depth = sampleCenterDepth(frame: frame) {
                depthText = String(format: "LiDAR: %.2f m", depth)
            } else {
                depthText = "LiDAR: scanning…"
            }

            let status: String
            switch frame.camera.trackingState {
            case .normal:
                status = "Room Locked (6-DoF + LiDAR)"
            case .limited(let reason):
                switch reason {
                case .initializing: status = "Initializing sensors…"
                case .excessiveMotion: status = "Move slightly slower"
                case .insufficientFeatures: status = "Point at textured wall/floor"
                case .relocalizing: status = "Relocalizing room…"
                @unknown default: status = "Tracking limited"
                }
            case .notAvailable:
                status = "AR unavailable"
            }

            DispatchQueue.main.async {
                self.parent.statusText = status
                self.parent.lidarDepthText = depthText
            }
        }

        private func updateHandInteraction(anchor: AnchorEntity, frame: ARFrame) {
            let pinching = parent.handTracker.hands.filter { $0.isPinching }

            let dt = Float(min(0.05, max(0.004, frame.timestamp - (lastUpdateTime == 0 ? frame.timestamp - 0.016 : lastUpdateTime))))
            lastUpdateTime = frame.timestamp

            if pinching.count == 1, let h = pinching.first {
                // 1-hand pinch: true 3D relative drag (X/Y + resilient LiDAR depth pull/push)
                initialPinchSpan = nil
                let cam = frame.camera.transform
                let right = SIMD3<Float>(cam.columns.0.x, cam.columns.0.y, cam.columns.0.z)
                let up = SIMD3<Float>(cam.columns.1.x, cam.columns.1.y, cam.columns.1.z)
                let forward = -SIMD3<Float>(cam.columns.2.x, cam.columns.2.y, cam.columns.2.z)

                let nx = Float(h.position.x - 0.5) * 1.15
                let ny = Float(0.5 - h.position.y) * 0.85
                let handOffset = right * nx + up * ny
                let currentDepth = h.depthMeters

                if let startAnchor = grabStartAnchorPos, let startHand = grabStartHandOffset {
                    var delta = handOffset - startHand

                    // Lazily lock grabStartDepth on the FIRST valid LiDAR sample so depth dragging never stays dead
                    if let dNow = currentDepth {
                        if grabStartDepth == nil {
                            grabStartDepth = dNow
                        }
                        if let dStart = grabStartDepth {
                            let rawDepthDelta = max(-1.5, min(2.0, (dNow - dStart) * 1.7))
                            smoothedDepthDelta += (rawDepthDelta - smoothedDepthDelta) * 0.22
                        }
                    }
                    delta += forward * smoothedDepthDelta
                    targetAnchorPos = startAnchor + delta
                } else {
                    grabStartAnchorPos = anchor.position
                    grabStartHandOffset = handOffset
                    grabStartDepth = currentDepth
                    smoothedDepthDelta = 0.0
                    targetAnchorPos = anchor.position
                }
            } else if pinching.count >= 2 {
                // 2-hand pinch: resize + rotate like a real sheet of paper using LiDAR depth!
                let h0 = pinching[0]
                let h1 = pinching[1]
                let span = Float(hypot(h1.position.x - h0.position.x, h1.position.y - h0.position.y))

                if let startSpan = initialPinchSpan, startSpan > 0.05 {
                    let ratio = max(0.45, min(2.2, span / startSpan))
                    let nextScale = max(0.45, min(2.2, initialScale * ratio))
                    DispatchQueue.main.async {
                        self.parent.windowScale = nextScale
                    }
                    windowEntity?.scale = SIMD3<Float>(nextScale, nextScale, nextScale)
                } else {
                    initialPinchSpan = span
                    initialScale = parent.windowScale
                    initialYaw = anchor.orientation.angle
                }

                // "Sheet of paper" tilt/rotation from LiDAR depth difference between left & right hands
                if let d0 = h0.depthMeters, let d1 = h1.depthMeters {
                    let depthDelta = d1 - d0
                    let targetYaw = max(-1.25, min(1.25, depthDelta * 2.6))
                    let tiltQuat = simd_quatf(angle: targetYaw, axis: SIMD3<Float>(0, 1, 0))
                    anchor.orientation = simd_slerp(anchor.orientation, tiltQuat, 0.16)
                }
                grabStartAnchorPos = nil
                grabStartHandOffset = nil
                grabStartDepth = nil
                smoothedDepthDelta = 0.0
            } else {
                initialPinchSpan = nil
                grabStartAnchorPos = nil
                grabStartHandOffset = nil
                grabStartDepth = nil
                smoothedDepthDelta = 0.0
            }

            // Smooth damped spring physics (gives the floating window real paper-like weight & inertia)
            if let target = targetAnchorPos {
                let stiffness: Float = 28.0
                let damping: Float = 0.80
                let accel = (target - anchor.position) * stiffness
                panelVelocity = (panelVelocity + accel * dt) * damping
                anchor.position += panelVelocity * dt
                if simd_length(target - anchor.position) < 0.002 && simd_length(panelVelocity) < 0.002 {
                    anchor.position = target
                    panelVelocity = .zero
                    if grabStartAnchorPos == nil {
                        targetAnchorPos = nil
                    }
                }
            }
        }

        private func sampleCenterDepth(frame: ARFrame) -> Float? {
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

            let buffer = baseAddress.assumingMemoryBound(to: Float32.self)
            let d = buffer[(height / 2) * width + (width / 2)]
            return (d.isFinite && d > 0.05 && d < 12.0) ? d : nil
        }
    }
}
