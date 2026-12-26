// Include in a macOS test target. Render only a view the test owns, without ordering a window on screen.
import AppKit

@MainActor
enum QuickShotPreview {
    enum CaptureError: Error { case invalidSize, noPixels }

    // Pass a fresh private directory. Submit both files to "quickshot preview".
    static func export(_ view: NSView, to directory: URL, scale: Int = 2) throws {
        let bounds = view.bounds
        guard !bounds.isEmpty, (1...3).contains(scale),
              bounds.width <= 16384, bounds.height <= 16384 else { throw CaptureError.invalidSize }
        let width = Int((bounds.width * CGFloat(scale)).rounded())
        let height = Int((bounds.height * CGFloat(scale)).rounded())
        guard width > 0, height > 0, width * height <= 32_000_000 else { throw CaptureError.invalidSize }
        for name in ["frame.png", "reference.png"] {
            view.layoutSubtreeIfNeeded()
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { throw CaptureError.noPixels }
            rep.size = bounds.size
            view.cacheDisplay(in: bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else { throw CaptureError.noPixels }
            try png.write(to: directory.appendingPathComponent(name), options: .withoutOverwriting)
        }
    }
}
