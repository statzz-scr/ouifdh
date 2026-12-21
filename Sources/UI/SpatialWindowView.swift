import SwiftUI

struct SpatialWindowView: View {
    @EnvironmentObject var settings: VisorSettings
    @EnvironmentObject var webModel: SpatialWebViewModel
    @EnvironmentObject var arManager: ARSessionManager

    /// True for the primary (interactive) eye; false for the mirrored stereo eye.
    let isPrimaryEye: Bool
    /// Viewport size available inside the eye cutout safe region.
    let viewportSize: CGSize

    @State private var dragStartOffset: CGSize = .zero
    @State private var showURLBar: Bool = false

    private var windowWidth: CGFloat {
        min(viewportSize.width * 0.72, viewportSize.height * 1.18) * settings.windowScale
    }

    private var windowHeight: CGFloat {
        windowWidth * 0.62
    }

    private var cornerRadius: CGFloat {
        max(14, windowHeight * 0.11)
    }

    var body: some View {
        HStack(alignment: .center, spacing: max(8, windowWidth * 0.032)) {
            // Left floating vertical glass pill toolbar (exact visionOS look from reference)
            glassTabBar

            // Main window + bottom grab bar stack
            VStack(spacing: max(6, windowHeight * 0.035)) {
                windowSurface
                bottomWindowControls
            }
        }
        .shadow(color: .black.opacity(0.45), radius: 22, x: 0, y: 12)
        .opacity(arManager.isUserLookingAway ? 0.55 : 1.0)
        .animation(.easeOut(duration: 0.2), value: arManager.isUserLookingAway)
    }

    // MARK: - Left Vertical Glass Pill Toolbar

    private var glassTabBar: some View {
        VStack(spacing: max(8, windowHeight * 0.045)) {
            ForEach(SpatialWebViewModel.SpatialTab.allCases, id: \.self) { tab in
                Button {
                    webModel.switchTab(tab)
                    if tab == .search {
                        showURLBar.toggle()
                    } else {
                        showURLBar = false
                    }
                } label: {
                    let isSelected = webModel.selectedTab == tab
                    Image(systemName: tab.systemImage)
                        .font(.system(size: max(11, windowHeight * 0.055), weight: .semibold))
                        .foregroundStyle(isSelected ? .white : .white.opacity(0.75))
                        .frame(
                            width: max(22, windowHeight * 0.13),
                            height: max(22, windowHeight * 0.13)
                        )
                        .background(
                            Circle()
                                .fill(isSelected ? Color.white.opacity(0.28) : Color.clear)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, max(6, windowHeight * 0.03))
        .padding(.horizontal, max(4, windowHeight * 0.018))
        .background(
            Capsule()
                .fill(.ultraThinMaterial)
                .overlay(
                    Capsule()
                        .stroke(
                            LinearGradient(
                                colors: [.white.opacity(0.55), .white.opacity(0.15)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.8
                        )
                )
        )
    }

    // MARK: - Main Rounded Spatial Window

    private var windowSurface: some View {
        ZStack(alignment: .top) {
            Group {
                if isPrimaryEye {
                    SpatialWebViewRepresentable(webView: webModel.webView)
                } else if let mirrored = webModel.mirroredFrame {
                    Image(uiImage: mirrored)
                        .resizable()
                        .scaledToFill()
                } else {
                    Color.black.opacity(0.5)
                        .overlay(
                            ProgressView()
                                .tint(.white.opacity(0.8))
                        )
                }
            }
            .frame(width: windowWidth, height: windowHeight)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))

            if isPrimaryEye && showURLBar {
                HStack(spacing: 6) {
                    TextField("Enter URL or search…", text: $settings.currentURLString)
                        .font(.system(size: 12))
                        .foregroundStyle(.white)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .onSubmit {
                            webModel.load(urlString: settings.currentURLString)
                            showURLBar = false
                        }
                    Button("Go") {
                        webModel.load(urlString: settings.currentURLString)
                        showURLBar = false
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(.top, 10)
                .padding(.horizontal, 16)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [.white.opacity(0.45), .white.opacity(0.08), .white.opacity(0.25)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.0
                )
        )
        .gesture(
            MagnificationGesture()
                .onChanged { value in
                    let clamped = max(0.55, min(1.12, settings.windowScale * Double(value)))
                    settings.windowScale = clamped
                }
        )
    }

    // MARK: - Bottom Floating Grab Bar (• ▬▬▬▬)

    private var bottomWindowControls: some View {
        HStack(spacing: 10) {
            // Small circular recenter/close dot
            Button {
                arManager.recenter()
                settings.resetWindowPlacement()
            } label: {
                Circle()
                    .fill(Color.white.opacity(0.75))
                    .frame(width: max(6, windowHeight * 0.032), height: max(6, windowHeight * 0.032))
            }
            .buttonStyle(.plain)

            // Long draggable pill bar
            Capsule()
                .fill(Color.white.opacity(0.75))
                .frame(width: max(48, windowWidth * 0.24), height: max(4, windowHeight * 0.022))
                .gesture(
                    DragGesture()
                        .onChanged { value in
                            settings.windowOffset = CGSize(
                                width: dragStartOffset.width + value.translation.width,
                                height: dragStartOffset.height + value.translation.height
                            )
                        }
                        .onEnded { _ in
                            dragStartOffset = settings.windowOffset
                        }
                )
        }
        .padding(.vertical, 3)
    }
}
