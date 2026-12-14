import CoreGraphics
import Foundation
import ImageIO
import Testing
import TestSupport
import UniformTypeIdentifiers
@testable import QuickShotCore

@Suite struct ImageShrinkerTests {
    /// Writes a PNG with the given pixel size and DPI, as the system tool does
    /// for a Retina (144 DPI) or a plain (72 DPI) screen.
    static func makePNG(at url: URL, width: Int, height: Int, dpi: Double) throws {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let writer = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
        try #require(CGImageDestinationFinalize(writer))
    }

    static func size(of url: URL) throws -> (Int, Int, Double) {
        let reader = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(reader, 0, nil) as? [CFString: Any])
        return (properties[kCGImagePropertyPixelWidth] as! Int, properties[kCGImagePropertyPixelHeight] as! Int,
                properties[kCGImagePropertyDPIWidth] as? Double ?? 72)
    }

    // The one shrink-then-encode path the app and the CLI share.

    @Test func preparingAtLowerFidelityAsJPEGLeavesOnlyTheSmallJPEG() throws {
        let folder = try TempFolder()
        let source = folder.url.appendingPathComponent("capture.png")
        try Self.makePNG(at: source, width: 800, height: 600, dpi: 144)

        let prepared = ScreenshotFormat.jpeg.prepare(source, fidelity: .lower)

        #expect(prepared.shrinkFailure == nil && prepared.encodeFailure == nil)
        #expect(prepared.url.lastPathComponent == "capture.1x.jpeg")
        let reader = try #require(CGImageSourceCreateWithURL(prepared.url as CFURL, nil))
        #expect(CGImageSourceGetType(reader) as String? == UTType.jpeg.identifier)
        let (width, height, _) = try Self.size(of: prepared.url)
        #expect(width == 400 && height == 300)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path) == ["capture.1x.jpeg"],
                "the scratch PNG and the 1x PNG are deleted by the helper")
    }

    @Test func preparingAtHighFidelityAsPNGReturnsTheScratchFileUntouched() throws {
        let folder = try TempFolder()
        let source = folder.url.appendingPathComponent("capture.png")
        try Self.makePNG(at: source, width: 800, height: 600, dpi: 144)
        let before = try Data(contentsOf: source)

        let prepared = ScreenshotFormat.png.prepare(source, fidelity: .high, shrink: { _ in
            Issue.record("high fidelity must not shrink"); throw ImageShrinker.Failure.notAnImage
        })

        #expect(prepared.url == source)
        #expect(prepared.shrinkFailure == nil && prepared.encodeFailure == nil)
        #expect(try Data(contentsOf: source) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path) == ["capture.png"])
    }

    @Test func aFailedEncodeIsReportedAndThePNGIsKept() throws {
        let folder = try TempFolder()
        // A PNG signature with no image behind it: nothing can be re-encoded.
        let source = try folder.write(Fixture.png, named: "capture.png")

        let prepared = ScreenshotFormat.jpeg.prepare(source, fidelity: .high)

        #expect(prepared.encodeFailure != nil)
        #expect(prepared.url == source, "the caller still owns the PNG")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path) == ["capture.png"],
                "no half-written JPEG or hidden work file is left behind")
    }

    @Test func aFailedShrinkIsReportedAndTheFullSizeImageIsStillEncoded() throws {
        let folder = try TempFolder()
        let source = folder.url.appendingPathComponent("capture.png")
        try Self.makePNG(at: source, width: 800, height: 600, dpi: 144)

        let prepared = ScreenshotFormat.tiff.prepare(source, fidelity: .lower, shrink: { _ in throw ImageShrinker.Failure.writeFailed })

        #expect(prepared.shrinkFailure as? ImageShrinker.Failure == .writeFailed)
        #expect(prepared.encodeFailure == nil)
        let (width, height, _) = try Self.size(of: prepared.url)
        #expect(width == 800 && height == 600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path) == ["capture.tiff"])
    }

    @Test func aRetinaScreenshotIsHalvedAndTheSourceStays() throws {
        let folder = try TempFolder()
        let source = folder.url.appendingPathComponent("capture.png")
        try Self.makePNG(at: source, width: 800, height: 600, dpi: 144)

        let small = try ImageShrinker.shrink(source)

        #expect(small.lastPathComponent == "capture.1x.png")
        #expect(try Self.size(of: small) == (400, 300, 72))
        #expect(FileManager.default.fileExists(atPath: source.path))
        #expect(CaptureFormat.detect(small) == .png)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path).sorted() == ["capture.1x.png", "capture.png"])
    }

    @Test func aRefusedShrinkLeavesNothingBehind() throws {
        let folder = try TempFolder()
        let source = folder.url.appendingPathComponent("capture.png")
        try Self.makePNG(at: source, width: 800, height: 600, dpi: 144)
        let files = FileManager.default
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.url.path)
        defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.url.path) }
        let before = Set(try files.contentsOfDirectory(atPath: files.temporaryDirectory.path).filter { $0.hasPrefix("QuickShot-shrink-") })

        #expect(throws: ImageShrinker.Failure.writeFailed) { try ImageShrinker.shrink(source) }

        #expect(try files.contentsOfDirectory(atPath: folder.url.path) == ["capture.png"])
        let after = Set(try files.contentsOfDirectory(atPath: files.temporaryDirectory.path).filter { $0.hasPrefix("QuickShot-shrink-") })
        #expect(after.subtracting(before).isEmpty)
    }

    @Test func aPlainScreenshotIsReturnedAsIs() throws {
        let folder = try TempFolder()
        let source = folder.url.appendingPathComponent("capture.png")
        try Self.makePNG(at: source, width: 800, height: 600, dpi: 72)
        #expect(try ImageShrinker.shrink(source) == source)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path) == ["capture.png"])
    }

    @Test func aFileThatIsNotAnImageIsRefused() throws {
        let folder = try TempFolder()
        let text = folder.url.appendingPathComponent("notes.png")
        try Data(Fixture.text).write(to: text)
        #expect(throws: ImageShrinker.Failure.notAnImage) { try ImageShrinker.shrink(text) }
    }
}
