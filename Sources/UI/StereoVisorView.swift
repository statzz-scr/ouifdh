import SwiftUI

struct StereoVisorView: View {
    @EnvironmentObject var settings: VisorSettings
    @EnvironmentObject var arManager: ARSessionManager
    @EnvironmentObject var handTracker: HandTracker

    var body: some View {
        GeometryReader { geo in
            let safe = geo.safeAreaInsets
            let extraPad = CGFloat(settings.cutoutPadding)
            // Strictly respect Dynamic Island / safe area insets and configurable headset plastic margin.
            let usableWidth = max(200, geo.size.width - safe.leading - safe.trailing - extraPad * 2)
            let usableHeight = max(160, geo.size.height - safe.top - safe.bottom - extraPad)

            ZStack {
                Color.black.ignoresSafeArea()

                if settings.enableStereoMode {
                    let eyeWidth = usableWidth / 2.0
                    let stereoShift = CGFloat(settings.ipdOffsetPoints)
                    let focal = min(eyeWidth, usableHeight) * 0.92

                    HStack(spacing: 0) {
                        eyeViewport(
                            size: CGSize(width: eyeWidth, height: usableHeight),
                            isPrimaryEye: true,
                            stereoParallaxX: stereoShift
                        )
                        .frame(width: eyeWidth, height: usableHeight)
                        .clipped()

                        eyeViewport(
                            size: CGSize(width: eyeWidth, height: usableHeight),
                            isPrimaryEye: false,
                            stereoParallaxX: -stereoShift
                        )
                        .frame(width: eyeWidth, height: usableHeight)
                        .clipped()
                    }
                    .onAppear { arManager.focalLengthPoints = focal }
                    .onChange(of: geo.size) { _, _ in arManager.focalLengthPoints = focal }
                    .padding(.leading, safe.leading + extraPad)
                    .padding(.trailing, safe.trailing + extraPad)
                    .padding(.top, safe.top + extraPad * 0.5)
                    .padding(.bottom, safe.bottom + extraPad * 0.5)
                } else {
                    eyeViewport(
                        size: CGSize(width: usableWidth, height: usableHeight),
                        isPrimaryEye: true,
                        stereoParallaxX: 0
                    )
                    .frame(width: usableWidth, height: usableHeight)
                    .padding(.leading, safe.leading + extraPad)
                    .padding(.trailing, safe.trailing + extraPad)
                    .padding(.top, safe.top + extraPad * 0.5)
                    .padding(.bottom, safe.bottom + extraPad * 0.5)
                }
            }
        }
        .ignoresSafeArea()
    }

    @ViewBuilder
    private func eyeViewport(size: CGSize, isPrimaryEye: Bool, stereoParallaxX: CGFloat) -> some View {
        ZStack {
            // Crisp live ARKit passthrough background
            CameraPassthroughView(pixelBuffer: arManager.currentPixelBuffer)
                .frame(width: size.width, height: size.height)
                .clipped()

            // Subtle vignette so headset plastic edges blend softly
            RadialGradient(
                colors: [.clear, .black.opacity(0.35)],
                center: .center,
                startRadius: min(size.width, size.height) * 0.35,
                endRadius: max(size.width, size.height) * 0.65
            )
            .allowsHitTesting(false)

            // Floating visionOS spatial window pinned in real 3D space (unclamped — moves off-screen when you look away!)
            if arManager.isWindowInFront {
                SpatialWindowView(isPrimaryEye: isPrimaryEye, viewportSize: size)
                    .offset(
                        x: settings.windowOffset.width + arManager.projectedOffset.width + stereoParallaxX,
                        y: settings.windowOffset.height + arManager.projectedOffset.height
                    )
                    .rotationEffect(.degrees(arManager.rollDegrees))
            }

            // Optional Vision hand-tracking pinch cursor reticle
            if settings.enableHandTracking, let normalized = handTracker.cursorPosition {
                Circle()
                    .strokeBorder(handTracker.isPinching ? Color.cyan : Color.white.opacity(0.85), lineWidth: handTracker.isPinching ? 3 : 1.5)
                    .background(
                        Circle().fill(handTracker.isPinching ? Color.cyan.opacity(0.35) : Color.clear)
                    )
                    .frame(width: handTracker.isPinching ? 16 : 22, height: handTracker.isPinching ? 16 : 22)
                    .position(
                        x: normalized.x * size.width,
                        y: normalized.y * size.height
                    )
                    .allowsHitTesting(false)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: settings.enableStereoMode ? 22 : 0, style: .continuous))
    }
}
