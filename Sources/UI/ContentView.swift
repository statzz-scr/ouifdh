import SwiftUI

struct ContentView: View {
    @EnvironmentObject var handTracker: HandTracker

    @State private var showRoomMesh = false
    @State private var enableHandTracking = true
    @State private var enableVRMode = false
    @State private var mirroredEyeImage: UIImage?
    @State private var windowScale: Float = 1.0
    @State private var statusText = "Initializing LiDAR…"
    @State private var lidarDepthText = "LiDAR: scanning…"
    @State private var placeTrigger = 0
    @State private var resetRoomTrigger = 0
    @State private var showSettings = false

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if enableVRMode {
                HStack(spacing: 2) {
                    RealitySpatialView(
                        handTracker: handTracker,
                        showRoomMesh: $showRoomMesh,
                        enableHandTracking: $enableHandTracking,
                        windowScale: $windowScale,
                        statusText: $statusText,
                        lidarDepthText: $lidarDepthText,
                        placeTrigger: $placeTrigger,
                        resetRoomTrigger: $resetRoomTrigger,
                        enableVRMode: $enableVRMode,
                        mirroredEyeImage: $mirroredEyeImage
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()

                    Group {
                        if let img = mirroredEyeImage {
                            Image(uiImage: img)
                                .resizable()
                                .scaledToFill()
                        } else {
                            Color.black
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                }
                .ignoresSafeArea()
            } else {
                RealitySpatialView(
                    handTracker: handTracker,
                    showRoomMesh: $showRoomMesh,
                    enableHandTracking: $enableHandTracking,
                    windowScale: $windowScale,
                    statusText: $statusText,
                    lidarDepthText: $lidarDepthText,
                    placeTrigger: $placeTrigger,
                    resetRoomTrigger: $resetRoomTrigger,
                    enableVRMode: $enableVRMode,
                    mirroredEyeImage: $mirroredEyeImage
                )
                .ignoresSafeArea()
            }

            // Crisp live hand pinch reticles (0, 1, or 2 hands)
            GeometryReader { geo in
                ForEach(handTracker.hands) { hand in
                    Circle()
                        .strokeBorder(hand.isPinching ? Color.cyan : Color.white.opacity(0.8), lineWidth: hand.isPinching ? 3 : 1.5)
                        .background(
                            Circle().fill(hand.isPinching ? Color.cyan.opacity(0.35) : Color.clear)
                        )
                        .frame(width: hand.isPinching ? 18 : 26, height: hand.isPinching ? 18 : 26)
                        .position(
                            x: hand.position.x * geo.size.width,
                            y: hand.position.y * geo.size.height
                        )
                }
            }
            .allowsHitTesting(false)
            .ignoresSafeArea()

            // Minimal bottom-left HUD
            HStack(spacing: 8) {
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        showSettings.toggle()
                    }
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(10)
                        .background(.ultraThinMaterial, in: Circle())
                }

                Button {
                    placeTrigger += 1
                } label: {
                    Label("Pin Here", systemImage: "pin.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                }

                Button {
                    enableVRMode.toggle()
                } label: {
                    Label(enableVRMode ? "VR ON" : "VR OFF", systemImage: "eyeglasses")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(enableVRMode ? .cyan : .white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                }

                Button {
                    showRoomMesh.toggle()
                } label: {
                    Label(showRoomMesh ? "Mesh ON" : "Mesh OFF", systemImage: "cube.transparent")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(showRoomMesh ? .cyan : .white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                }

                Text("\(statusText) · \(lidarDepthText)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
            }
            .padding(.leading, 18)
            .padding(.bottom, 14)

            if showSettings {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("LiDAR Room Settings")
                            .font(.system(size: 14, weight: .semibold))
                        Spacer()
                        Button("Done") {
                            withAnimation { showSettings = false }
                        }
                        .font(.system(size: 13, weight: .semibold))
                    }

                    Toggle("VR Headset Mode", isOn: $enableVRMode)
                        .font(.system(size: 12))
                    Toggle("Show LiDAR Room Mesh", isOn: $showRoomMesh)
                        .font(.system(size: 12))
                    Toggle("2-Hand Pinch & Tilt", isOn: $enableHandTracking)
                        .font(.system(size: 12))

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Window Size: \(Int(windowScale * 100))%")
                            .font(.system(size: 11))
                        Slider(value: $windowScale, in: 0.45...2.0, step: 0.05)
                    }

                    Button("Reset Room Map & Anchors") {
                        resetRoomTrigger += 1
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(Color.white.opacity(0.16), in: Capsule())
                }
                .foregroundStyle(.white)
                .padding(14)
                .frame(width: 280)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .padding(.leading, 18)
                .padding(.bottom, 62)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }
}
