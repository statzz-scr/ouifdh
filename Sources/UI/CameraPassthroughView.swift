import SwiftUI
import UIKit
import CoreImage
import CoreVideo

/// Lightweight, hardware-accelerated camera passthrough view that renders ARKit's CVPixelBuffer.
struct CameraPassthroughView: UIViewRepresentable {
    let pixelBuffer: CVPixelBuffer?

    func makeUIView(context: Context) -> PixelBufferImageView {
        let view = PixelBufferImageView()
        view.contentMode = .scaleAspectFill
        view.clipsToBounds = true
        view.backgroundColor = .black
        return view
    }

    func updateUIView(_ uiView: PixelBufferImageView, context: Context) {
        uiView.render(pixelBuffer: pixelBuffer)
    }
}

final class PixelBufferImageView: UIImageView {
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private var lastBufferPtr: UnsafeMutableRawPointer?

    func render(pixelBuffer: CVPixelBuffer?) {
        guard let pixelBuffer else { return }
        // Convert on GPU via CIContext; fast enough for 60 fps passthrough on iPhone 16 Pro A18 Pro.
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        if let cgImage = ciContext.createCGImage(ciImage, from: rect) {
            self.image = UIImage(cgImage: cgImage)
        }
    }
}
