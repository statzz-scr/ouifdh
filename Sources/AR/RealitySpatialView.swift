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
    @Binding var enableVRMode: Bool
    @Binding var mirroredEyeImage: UIImage?

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> ARView {
        let arView = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
        arView.isUserInteractionEnabled = true
        arView.isMultipleTouchEnabled = true
        arView.environment.background = .cameraFeed()
        arView.environment.sceneUnderstanding.options = [.occlusion, .receivesLighting]

        let coordinator = context.coordinator
        coordinator.arView = arView
        arView.session.delegate = coordinator

        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        let pinch = UIPinchGestureRecognizer(target: coordinator, action: #selector(Coordinator.handlePinch(_:)))
        let rotate = UIRotationGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleRotate(_:)))
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleTap(_:)))
        pan.delegate = coordinator
        pinch.delegate = coordinator
        rotate.delegate = coordinator
        arView.addGestureRecognizer(pan)
        arView.addGestureRecognizer(pinch)
        arView.addGestureRecognizer(rotate)
        arView.addGestureRecognizer(tap)

        coordinator.startNewRoomSession(in: arView)
        return arView
    }

    func updateUIView(_ arView: ARView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self

        if showRoomMesh {
            if !arView.debugOptions.contains(.showSceneUnderstanding) {
                arView.debugOptions.insert(.showSceneUnderstanding)
            }
        } else {
            if arView.debugOptions.contains(.showSceneUnderstanding) {
                arView.debugOptions.remove(.showSceneUnderstanding)
            }
        }

        coordinator.applyScale(windowScale)

        if coordinator.lastPlaceTrigger != placeTrigger {
            coordinator.lastPlaceTrigger = placeTrigger
            coordinator.placeWindowInFrontOfCamera()
        }

        if coordinator.lastResetRoomTrigger != resetRoomTrigger {
            coordinator.lastResetRoomTrigger = resetRoomTrigger
            coordinator.startNewRoomSession(in: arView)
        }
    }

    final class Coordinator: NSObject, ARSessionDelegate, UIGestureRecognizerDelegate {
        var parent: RealitySpatialView
        weak var arView: ARView?

        var lastPlaceTrigger: Int = 0
        var lastResetRoomTrigger: Int = 0

        private var windowAnchor: AnchorEntity?
        private var windowEntity: ModelEntity?
        private var hasAutoPlaced = false

        // Stable hand-grab state (captured ONCE at grab start to prevent feedback runaway!)
        private var isHandGrabbing = false
        private var grabStartAnchorPos: SIMD3<Float> = .zero
        private var grabStartHandXY: CGPoint = .zero
        private var grabStartDepth: Float?
        private var lastValidDepth: Float?
        private var smoothedDepthDelta: Float = 0.0
        private var grabBasisRight: SIMD3<Float> = SIMD3<Float>(1, 0, 0)
        private var grabBasisUp: SIMD3<Float> = SIMD3<Float>(0, 1, 0)
        private var grabBasisForward: SIMD3<Float> = SIMD3<Float>(0, 0, -1)

        // 2-hand pinch resize & sheet-of-paper tilt
        private var initialPinchSpan: Float?
        private var initialScale: Float = 1.0
        private var initialGrabOrientation: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)

        // Critically damped spring target (no overshoot, no runaway drift)
        private var targetAnchorPos: SIMD3<Float>?
        private var targetOrientation: simd_quatf?

        // Touch gesture state
        private var touchStartScale: Float = 1.0
        private var touchStartOrientation: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)

        init(parent: RealitySpatialView) {
            self.parent = parent
            self.lastPlaceTrigger = parent.placeTrigger
            self.lastResetRoomTrigger = parent.resetRoomTrigger
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            return true
        }

        private var isButtonActive = false
        private var lastAirTapTime: TimeInterval = 0

        /// Mid-air finger poke/tap: checks if the user's index finger touches the floating 3D window plane.
        private func checkAirFingerPoke(anchor: AnchorEntity, frame: ARFrame) {
            guard let arView, let hand = parent.handTracker.hands.first, !hand.isPinching else { return }
            let now = frame.timestamp
            guard now - lastAirTapTime > 0.45 else { return }

            let screenPt = CGPoint(x: hand.position.x * arView.bounds.width, y: hand.position.y * arView.bounds.height)
            guard let hitEntity = arView.entity(at: screenPt),
                  (hitEntity == windowEntity || hitEntity.parent == windowEntity) else {
                return
            }

            let cam = frame.camera.transform
            let camPos = SIMD3<Float>(cam.columns.3.x, cam.columns.3.y, cam.columns.3.z)
            let windowDist = simd_length(anchor.position - camPos)

            // Trigger when hand LiDAR depth reaches the window plane (within 18 cm)
            if let handDepth = hand.depthMeters, abs(handDepth - windowDist) < 0.18 {
                lastAirTapTime = now
                toggleWindowButton()
            }
        }

        private func toggleWindowButton() {
            isButtonActive.toggle()
            if let entity = windowEntity {
                var mat = UnlitMaterial()
                mat.color = .init(tint: isButtonActive
                    ? UIColor(red: 0.10, green: 0.62, blue: 0.45, alpha: 0.95)
                    : UIColor(red: 0.08, green: 0.14, blue: 0.36, alpha: 0.94))
                entity.model?.materials = [mat]
            }
            DispatchQueue.main.async {
                self.parent.statusText = self.isButtonActive ? "Air Tap: ON" : "Air Tap: OFF"
            }
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let arView else { return }
            let location = gesture.location(in: arView)
            if let hitEntity = arView.entity(at: location),
               (hitEntity == windowEntity || hitEntity.parent == windowEntity) {
                isButtonActive.toggle()
                if let entity = windowEntity {
                    var mat = UnlitMaterial()
                    mat.color = .init(tint: isButtonActive
                        ? UIColor(red: 0.10, green: 0.62, blue: 0.45, alpha: 0.95)
                        : UIColor(red: 0.08, green: 0.14, blue: 0.36, alpha: 0.94))
                    entity.model?.materials = [mat]
                }
                DispatchQueue.main.async {
                    self.parent.statusText = self.isButtonActive ? "Window Button: ON" : "Window Button: OFF"
                }
            }
        }

        // MARK: - Direct Touchscreen Testing Gestures

        @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
            guard let arView, let anchor = windowAnchor, let frame = arView.session.currentFrame else { return }
            let translation = gesture.translation(in: arView)
            gesture.setTranslation(.zero, in: arView)

            let cam = frame.camera.transform
            let right = SIMD3<Float>(cam.columns.0.x, cam.columns.0.y, cam.columns.0.z)
            let up = SIMD3<Float>(cam.columns.1.x, cam.columns.1.y, cam.columns.1.z)

            let scaleFactor: Float = 0.0022
            let delta = right * Float(translation.x) * scaleFactor - up * Float(translation.y) * scaleFactor
            let next = anchor.position + delta
            anchor.position = next
            targetAnchorPos = next
        }

        @objc func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            if gesture.state == .began {
                touchStartScale = parent.windowScale
            } else if gesture.state == .changed {
                let next = max(0.35, min(2.4, touchStartScale * Float(gesture.scale)))
                DispatchQueue.main.async {
                    self.parent.windowScale = next
                }
                windowEntity?.scale = SIMD3<Float>(next, next, next)
            }
        }

        @objc func handleRotate(_ gesture: UIRotationGestureRecognizer) {
            guard let anchor = windowAnchor else { return }
            if gesture.state == .began {
                touchStartOrientation = anchor.orientation
            } else if gesture.state == .changed {
                let rotQuat = simd_quatf(angle: Float(-gesture.rotation), axis: SIMD3<Float>(0, 1, 0))
                let next = touchStartOrientation * rotQuat
                anchor.orientation = next
                targetOrientation = next
            }
        }

        // MARK: - AR Session Setup

        func startNewRoomSession(in arView: ARView) {
            if let existing = windowAnchor {
                arView.scene.removeAnchor(existing)
                windowAnchor = nil
                windowEntity = nil
            }
            hasAutoPlaced = false
            targetAnchorPos = nil
            targetOrientation = nil
            isHandGrabbing = false

            guard ARWorldTrackingConfiguration.isSupported else {
                DispatchQueue.main.async {
                    self.parent.statusText = "ARWorldTracking not supported"
                }
                return
            }

            let config = ARWorldTrackingConfiguration()
            config.planeDetection = [.horizontal, .vertical]
            config.isAutoFocusEnabled = true

            let formats = ARWorldTrackingConfiguration.supportedVideoFormats
            if let best = formats
                .filter({ $0.framesPerSecond >= 60 })
                .max(by: { $0.imageResolution.width * $0.imageResolution.height < $1.imageResolution.width * $1.imageResolution.height }) {
                config.videoFormat = best
            }

            if ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification) {
                config.sceneReconstruction = .meshWithClassification
            } else if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
                config.sceneReconstruction = .mesh
            }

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
            let targetPos = camPos + flatForward * 0.78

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
            self.targetAnchorPos = targetPos
            self.targetOrientation = orientation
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
            mainPanel.collision = CollisionComponent(shapes: [.generateBox(width: width, height: height, depth: 0.06)])

            let barMesh = MeshResource.generateBox(size: [0.22, 0.012, 0.006], cornerRadius: 0.006)
            let barMat = UnlitMaterial(color: UIColor.white.withAlphaComponent(0.85))
            let grabBar = ModelEntity(mesh: barMesh, materials: [barMat])
            grabBar.position = SIMD3<Float>(0, -height * 0.5 - 0.032, 0.004)
            mainPanel.addChild(grabBar)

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

                let colors = [
                    UIColor(red: 0.03, green: 0.06, blue: 0.20, alpha: 1).cgColor,
                    UIColor(red: 0.07, green: 0.19, blue: 0.44, alpha: 1).cgColor,
                    UIColor(red: 0.02, green: 0.05, blue: 0.14, alpha: 1).cgColor
                ]
                if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 0.55, 1]) {
                    cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
                }

                let borderPath = UIBezierPath(roundedRect: rect.insetBy(dx: 6, dy: 6), cornerRadius: 68)
                UIColor.white.withAlphaComponent(0.38).setStroke()
                borderPath.lineWidth = 4
                borderPath.stroke()

                let kicker = "SPATIAL VISIONOS · LIDAR ENGINE v4"
                kicker.draw(at: CGPoint(x: 96, y: 120), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 28, weight: .semibold),
                    .foregroundColor: UIColor.white.withAlphaComponent(0.75)
                ])

                let title = "Anchored in\nReal Space"
                title.draw(at: CGPoint(x: 96, y: 175), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 92, weight: .bold),
                    .foregroundColor: UIColor.white
                ])

                let body = "Drag / pinch / twist with touch or hands.\nPull closer or push away with LiDAR depth."
                body.draw(at: CGPoint(x: 96, y: 425), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 30, weight: .regular),
                    .foregroundColor: UIColor.white.withAlphaComponent(0.85)
                ])

                let pillPath = UIBezierPath(roundedRect: CGRect(x: 96, y: size.height - 150, width: 470, height: 74), cornerRadius: 37)
                UIColor.white.withAlphaComponent(0.18).setFill()
                pillPath.fill()
                "Touch + Hand + LiDAR Ready".draw(at: CGPoint(x: 132, y: size.height - 127), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 24, weight: .semibold),
                    .foregroundColor: UIColor.white
                ])
            }
            return img.cgImage
        }

        // MARK: - ARSessionDelegate

        func session(_ session: ARSession, didUpdate frame: ARFrame) {
            if parent.enableHandTracking {
                parent.handTracker.process(frame: frame)
            }

            if !hasAutoPlaced, case .normal = frame.camera.trackingState {
                DispatchQueue.main.async {
                    self.placeWindowInFrontOfCamera()
                }
            }

            if parent.enableHandTracking, let anchor = windowAnchor {
                updateHandInteraction(anchor: anchor, frame: frame)
            }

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

            if parent.enableVRMode {
                captureMirrorFrameIfNeeded()
            }
        }

        private var isCapturingMirror = false
        private var lastMirrorTime: TimeInterval = 0

        private func captureMirrorFrameIfNeeded() {
            let now = CACurrentMediaTime()
            guard !isCapturingMirror, now - lastMirrorTime >= 0.045, let arView else { return }
            isCapturingMirror = true
            lastMirrorTime = now
            arView.snapshot(saveToHDR: false) { [weak self] image in
                guard let self else { return }
                self.isCapturingMirror = false
                if let image {
                    DispatchQueue.main.async {
                        self.parent.mirroredEyeImage = image
                    }
                }
            }
        }

        private func updateHandInteraction(anchor: AnchorEntity, frame: ARFrame) {
            let pinching = parent.handTracker.hands.filter { $0.isPinching }

            if pinching.count == 1, let h = pinching.first {
                initialPinchSpan = nil
                let cam = frame.camera.transform

                if !isHandGrabbing {
                    // Lock the reference basis & starting position ONCE at grab start (zero runaway!)
                    isHandGrabbing = true
                    grabStartAnchorPos = anchor.position
                    grabStartHandXY = h.position
                    grabStartDepth = h.depthMeters
                    lastValidDepth = h.depthMeters
                    smoothedDepthDelta = 0.0
                    grabBasisRight = SIMD3<Float>(cam.columns.0.x, cam.columns.0.y, cam.columns.0.z)
                    grabBasisUp = SIMD3<Float>(cam.columns.1.x, cam.columns.1.y, cam.columns.1.z)
                    grabBasisForward = -SIMD3<Float>(cam.columns.2.x, cam.columns.2.y, cam.columns.2.z)
                } else {
                    let dx = Float(h.position.x - grabStartHandXY.x) * 1.1
                    let dy = Float(grabStartHandXY.y - h.position.y) * 0.8
                    var delta = grabBasisRight * dx + grabBasisUp * dy

                    // Spike-filtered LiDAR depth (rejects sudden background wall jumps while allowing brisk hand pulls)
                    if let dNow = h.depthMeters {
                        if grabStartDepth == nil {
                            grabStartDepth = dNow
                            lastValidDepth = dNow
                        } else if let prev = lastValidDepth, abs(dNow - prev) < 0.30 {
                            lastValidDepth = dNow
                            if let dStart = grabStartDepth {
                                // Scale 2.2x so pulling your hand 15cm closer clearly pulls the window 33cm closer
                                let rawDelta = max(-0.90, min(1.10, (dNow - dStart) * 2.2))
                                smoothedDepthDelta += (rawDelta - smoothedDepthDelta) * 0.25
                            }
                        }
                    }
                    delta += grabBasisForward * smoothedDepthDelta
                    targetAnchorPos = grabStartAnchorPos + delta
                }
            } else if pinching.count >= 2 {
                isHandGrabbing = false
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
                    initialGrabOrientation = anchor.orientation
                }

                if let d0 = h0.depthMeters, let d1 = h1.depthMeters {
                    let depthDelta = max(-0.45, min(0.45, d1 - d0))
                    let tilt = simd_quatf(angle: depthDelta * 2.2, axis: SIMD3<Float>(0, 1, 0))
                    targetOrientation = initialGrabOrientation * tilt
                }
            } else {
                isHandGrabbing = false
                initialPinchSpan = nil
                grabStartDepth = nil
                lastValidDepth = nil
                smoothedDepthDelta = 0.0
            }

            // Smooth exponential settle (critically damped — ZERO runaway oscillation or drift)
            if let targetPos = targetAnchorPos {
                anchor.position = anchor.position + (targetPos - anchor.position) * 0.22
            }
            if let targetRot = targetOrientation {
                anchor.orientation = simd_slerp(anchor.orientation, targetRot, 0.20)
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
