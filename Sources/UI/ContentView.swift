import SwiftUI

struct ContentView: View {
    @EnvironmentObject var settings: VisorSettings
    @EnvironmentObject var arManager: ARSessionManager

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            StereoVisorView()

            // Minimal HUD button tucked inside the visible area
            HStack(spacing: 8) {
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        settings.showCalibration.toggle()
                    }
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(10)
                        .background(.ultraThinMaterial, in: Circle())
                }

                Button {
                    arManager.recenter()
                } label: {
                    Image(systemName: "scope")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(10)
                        .background(.ultraThinMaterial, in: Circle())
                }

                Text(arManager.trackingStatusText)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.8))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
            }
            .padding(.leading, 18)
            .padding(.bottom, 14)

            if settings.showCalibration {
                calibrationPanel
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onChange(of: settings.enableHandTracking) { _, enabled in
            arManager.setHandTrackingEnabled(enabled)
        }
    }

    private var calibrationPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Visor Calibration")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Button("Done") {
                    withAnimation { settings.showCalibration = false }
                }
                .font(.system(size: 13, weight: .semibold))
            }

            Toggle("Stereo Visor Mode (Side-by-Side)", isOn: $settings.enableStereoMode)
                .font(.system(size: 12))
            Toggle("Hand Pinch Tracking (Vision)", isOn: $settings.enableHandTracking)
                .font(.system(size: 12))

            VStack(alignment: .leading, spacing: 2) {
                Text("Cutout / Plastic Margin: \(Int(settings.cutoutPadding)) pt")
                    .font(.system(size: 11))
                Slider(value: $settings.cutoutPadding, in: 0...60, step: 1)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("Stereo IPD Offset: \(Int(settings.ipdOffsetPoints)) pt")
                    .font(.system(size: 11))
                Slider(value: $settings.ipdOffsetPoints, in: -20...30, step: 1)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("Window Scale: \(Int(settings.windowScale * 100))%")
                    .font(.system(size: 11))
                Slider(value: $settings.windowScale, in: 0.55...1.12, step: 0.02)
            }

            if let depth = arManager.centerDepthMeters {
                Text(String(format: "LiDAR Center Depth: %.2f m", depth))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Button("Reset Window & Recenter") {
                settings.resetWindowPlacement()
                arManager.recenter()
            }
            .font(.system(size: 12, weight: .semibold))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.15), in: Capsule())
        }
        .foregroundStyle(.white)
        .padding(14)
        .frame(width: 280)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .padding(.leading, 18)
        .padding(.bottom, 62)
    }
}
