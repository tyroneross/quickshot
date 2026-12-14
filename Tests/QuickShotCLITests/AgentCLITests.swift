import CoreGraphics
import Foundation
import ImageIO
import Testing
import TestSupport
import QuickShotCore
@testable import QuickShotCLI

@Suite @MainActor struct AgentCLITests {
    let window = CaptureWindow(id: 42, pid: 123, app: "Test fixture", title: "Fixture", bounds: CGRect(x: 0, y: 0, width: 100, height: 80))

    @Test func parsesExplicitScopesAndRejectsAmbiguousOrInvalidRequests() throws {
        #expect(try Command.parse(["capture", "--window", "42", "--pid", "123", "--output", "/tmp/a.png"]) == .capture(target: .window(42), pid: 123, output: URL(fileURLWithPath: "/tmp/a.png"), format: .png))
        #expect(try Command.parse(["capture", "--region", "-100,0,50,60", "--output", "/tmp/a.png"]) == .capture(target: .region(x: -100, y: 0, width: 50, height: 60), pid: nil, output: URL(fileURLWithPath: "/tmp/a.png"), format: .png))
        for args in [
            ["capture"], ["capture", "--window", "42", "--output", "/tmp/a.png"],
            ["capture", "--region", "0,0,0,20", "--output", "/tmp/a.png"],
            ["capture", "--region", "0,0,20,20", "--pid", "123", "--output", "/tmp/a.png"],
            ["capture", "--region", "0,0,20,20", "--output", "relative.png"],
            ["capture", "--region", "0,0,20,20", "--output", "/tmp/a.exe"],
            ["capture", "--region", "0,0,20,20", "--output", "/tmp/a.png", "--region", "1,2,3,4"],
            ["capture", "--region", "\(Int.max),0,20,20", "--output", "/tmp/a.png"],
            ["windows", "--pid", "-1"], ["status", "--pid", "123"], ["unknown"]
        ] {
            #expect(throws: Failure.self) { try Command.parse(args) }
        }
    }

    @Test func deniedPermissionNeverEnumeratesOrCaptures() async {
        let runner = CommandRunner(screenAccess: { false }, windows: { Issue.record("enumerated without permission"); return [] }, capture: { _ in Issue.record("captured without permission"); return nil })
        let status = await runner.run(["status"])
        #expect(status.exit == 0)
        #expect((status.body["result"] as? [String: Any])?["screenRecording"] as? String == "denied")
        #expect(await runner.run(["windows"]).exit == 3)
        #expect(await runner.run(["capture", "--window", "42", "--pid", "123", "--output", "/tmp/not-created.png"]).exit == 3)
    }

    @Test func wrongPIDNeverCaptures() async throws {
        let folder = try TempFolder()
        let runner = CommandRunner(screenAccess: { true }, windows: { [window] }, capture: { _ in Issue.record("wrong target captured"); return nil })
        #expect(await runner.run(arguments(folder, pid: "456")).exit == 4)
    }

    @Test func completePNGProducesReceiptWithoutOverwriting() async throws {
        let folder = try TempFolder()
        let scratch = try TempFolder()
        let image = scratch.url.appendingPathComponent("capture.png")
        try makePNG(image)
        let runner = CommandRunner(screenAccess: { true }, windows: { [window] }, capture: { target in
            #expect(target == .window(42))
            return .captured([image])
        })
        let result = await runner.run(arguments(folder))
        #expect(result.exit == 0)
        let receipt = try #require(result.body["result"] as? [String: Any])
        #expect(receipt["pixelWidth"] as? Int == 12)
        #expect(receipt["pixelHeight"] as? Int == 8)
        #expect(receipt["visualVerification"] as? String == "not_performed")
        #expect(!FileManager.default.fileExists(atPath: image.path))
        let output = folder.url.appendingPathComponent("output.png")
        let before = try Data(contentsOf: output)
        #expect(await runner.run(arguments(folder)).exit == 5)
        #expect(try Data(contentsOf: output) == before)
        #expect(JSONSerialization.isValidJSONObject(result.body))
    }

    @Test func retinaJPEGAndTIFFUseRequestedFormatAndReportFinalDimensions() async throws {
        for (ext, type) in [("jpg", "public.jpeg"), ("tif", "public.tiff")] {
            let folder = try TempFolder()
            let scratch = try TempFolder()
            let image = scratch.url.appendingPathComponent("capture.png")
            try makePNG(image)
            let output = folder.url.appendingPathComponent("capture." + ext)
            let runner = CommandRunner(screenAccess: { true }, windows: { [] }, capture: { _ in .captured([image]) })
            let result = await runner.run(["capture", "--region", "0,0,12,8", "--output", output.path, "--fidelity", "lower"])
            let receipt = try #require(result.body["result"] as? [String: Any])
            #expect(receipt["pixelWidth"] as? Int == 6)
            #expect(receipt["pixelHeight"] as? Int == 4)
            let source = try #require(CGImageSourceCreateWithURL(output as CFURL, nil))
            #expect(CGImageSourceGetType(source) as String? == type)
            #expect(!FileManager.default.fileExists(atPath: scratch.url.path))
        }
    }

    @Test func libraryListsOnlyCapturesWithoutScreenAccess() async throws {
        let folder = try TempFolder()
        try makePNG(folder.url.appendingPathComponent("one.png"))
        _ = try folder.write([], named: "notes.txt")
        var runner = CommandRunner(screenAccess: { false })
        runner.library = CaptureLibrary(directory: folder.url)
        let result = await runner.run(["library"])
        let receipt = try #require(result.body["result"] as? [String: Any])
        let items = try #require(receipt["items"] as? [[String: Any]])
        #expect(items.count == 1)
        #expect(items.first?["kind"] as? String == "image")
    }

    @Test func invalidImageAndWindowChangesNeverPublish() async throws {
        for changedWindow in [false, true] {
            let folder = try TempFolder()
            let scratch = try TempFolder()
            let image = try scratch.write(Fixture.png, named: "bad.png")
            var calls = 0
            let runner = CommandRunner(screenAccess: { true }, windows: {
                calls += 1
                return changedWindow && calls > 1 ? [] : [window]
            }, capture: { _ in .captured([image]) })
            #expect(await runner.run(arguments(folder)).exit == (changedWindow ? 4 : 5))
            #expect(!FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("output.png").path))
            #expect(!FileManager.default.fileExists(atPath: image.path))
        }
    }

    @Test func outputCreatedDuringCaptureIsPreserved() async throws {
        let folder = try TempFolder()
        let scratch = try TempFolder()
        let image = scratch.url.appendingPathComponent("capture.png")
        try makePNG(image)
        let output = folder.url.appendingPathComponent("output.png")
        let runner = CommandRunner(screenAccess: { true }, windows: { [window] }, capture: { _ in
            try! Data("keep me".utf8).write(to: output)
            return .captured([image])
        })
        #expect(await runner.run(arguments(folder)).exit == 5)
        #expect(try String(contentsOf: output, encoding: .utf8) == "keep me")
    }

    @Test func targetedSystemCommandIsNoninteractiveAndFailedProcessIsNotSuccess() async throws {
        let folder = try TempFolder()
        let tool = try folder.script("\(Fixture.pngPrintf) > \"$OUT\"; exit 7")
        let runner = CaptureRunner(executable: tool, scratchRoot: folder.url)
        guard case .failed(let message)? = await runner.runScreenshot(.window(42)) else {
            Issue.record("nonzero capture exit accepted"); return
        }
        #expect(message.contains("7"))
        let output = URL(fileURLWithPath: "/tmp/file with spaces.png")
        #expect(ScreenshotTarget.window(42).arguments(output: output) == ["-x", "-t", "png", "-l42", "-o", output.path])
        #expect(ScreenshotTarget.region(x: -10, y: 0, width: 20, height: 30).arguments(output: output) == ["-x", "-t", "png", "-R-10,0,20,30", output.path])
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path) == ["fake-capture"])
    }

    private func arguments(_ folder: TempFolder, pid: String = "123") -> [String] {
        ["capture", "--window", "42", "--pid", pid, "--output", folder.url.appendingPathComponent("output.png").path]
    }

    private func makePNG(_ url: URL) throws {
        let context = try #require(CGContext(data: nil, width: 12, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 12, height: 8))
        let image = try #require(context.makeImage())
        let writer = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, [kCGImagePropertyDPIWidth: 144, kCGImagePropertyDPIHeight: 144] as CFDictionary)
        try #require(CGImageDestinationFinalize(writer))
    }
}
