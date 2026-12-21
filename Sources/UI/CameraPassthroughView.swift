import SwiftUI
import UIKit
import CoreImage
import CoreVideo

/// Hardware-accelerated camera passthrough view with un-zoomed FOV rendering.
struct CameraPassthroughView: UIViewRepresentable {
    let pixelBuffer: CVPixelBuffer?

    func makeUIView(context: Context) -> PixelBufferImageView {
        let view = PixelBufferImageView()
        // Use scaleAspectFit so each half-screen stereo eye shows the full un-zoomed camera FOV
        // instead of cropping way into the middle.
        view.contentMode = .scaleAspectFit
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

    func render(pixelBuffer: CVPixelBuffer?) {
        guard let pixelBuffer else { return }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        if let cgImage = ciContext.createCGImage(ciImage, from: rect) {
            self.image = UIImage(cgImage: cgImage)
        }
    }
}
