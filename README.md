# SpatialVisionOS (iPhone 16 Pro Visor Edition)

A visionOS-inspired spatial browser built specifically for **iPhone 16 Pro** inside a VR/AR phone visor.

## What's Included
- **ARKit 1x Wide + LiDAR 6-DoF Tracking** (`ARSessionManager.swift`) — uses `.smoothedSceneDepth` / `.sceneDepth` (the same LiDAR foundation as Apple's Measure app) plus the sharpest available 60 fps camera format so the floating window stays pinned in space as you move your head.
- **Vision Hand Pinch Tracking** (`HandTracker.swift`) — runs `VNDetectHumanHandPoseRequest` off the main thread with a non-blocking busy flag so it never stalls rendering.
- **Side-by-Side Stereo Visor Mode** (`StereoVisorView.swift`) — splits the landscape screen into Left & Right eyes with configurable **IPD parallax offset** and **Dynamic Island / headset plastic cutout margin**.
- **visionOS-Style Floating Window** (`SpatialWindowView.swift`) — matches the rounded glass window aesthetic with the vertical left glass pill toolbar (`Explore`, `Video`, `Search`) and bottom floating grab bar (`• ▬▬▬▬`) for dragging and resizing.
- **Single-Browser Stereo Mirroring** (`SpatialWebViewModel.swift`) — runs one inline-video-capable `WKWebView` (works for YouTube, web apps, etc.) and mirrors a lightweight snapshot to the second eye so both eyes stay crisp and in sync.

## How to Build & Install on iPhone 16 Pro
### Option A: XcodeGen (fastest on a Mac)
```bash
brew install xcodegen
cd SpatialVisionOS
xcodegen generate
open SpatialVisionOS.xcodeproj
```
Select your Apple Developer team under **Signing & Capabilities**, connect your iPhone 16 Pro, and press **Run (⌘R)**.

### Option B: Manual Xcode Project
1. Create a new **iOS → App** project in Xcode (SwiftUI, iOS 17+).
2. Copy everything from `Sources/` into your Xcode project.
3. Replace your project's `Info.plist` with `Sources/Info.plist`.
4. Add frameworks if prompted: `ARKit`, `RealityKit`, `Vision`, `WebKit`, `Metal`, `MetalKit`, `CoreMotion`, `AVFoundation`.
5. Build & Run on your iPhone 16 Pro.

## Headset Calibration
Tap the small **sliders icon** in the bottom-left safe area to adjust:
- **Stereo Visor Mode** (on for headset, off for handheld testing)
- **Cutout / Plastic Margin** (clears the Dynamic Island and visor plastic)
- **Stereo IPD Offset** (tune eye comfort for your headset lenses)
- **Window Scale** (resize the floating browser)
- **Hand Pinch Tracking** (toggle on/off)
- **Recenter** (locks the window straight ahead)
