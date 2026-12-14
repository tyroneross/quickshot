import AppKit
import ClipboardCore
import CoreGraphics
import Foundation
import ImageIO
import QuickShotCore

struct CaptureWindow {
    let id: UInt32
    let pid: Int32
    let app: String
    let title: String
    let bounds: CGRect

    var json: [String: Any] {
        ["id": id, "pid": pid, "app": app, "title": title,
         "bounds": ["x": bounds.minX, "y": bounds.minY, "width": bounds.width, "height": bounds.height]]
    }
}

struct Reply {
    let body: [String: Any]
    let exit: Int32
}

@MainActor
struct CommandRunner {
    var screenAccess: @MainActor () -> Bool = { CGPreflightScreenCaptureAccess() }
    var windows: @MainActor () throws -> [CaptureWindow] = systemWindows
    var capture: @MainActor (ScreenshotTarget) async -> CaptureResult? = { await CaptureRunner().runScreenshot($0) }

    var library = CaptureLibrary()
    var pasteboard: @MainActor () -> NSPasteboard = { .general }

    func run(_ arguments: [String]) async -> Reply {
        do {
            let command = try Command.parse(arguments)
            let payload: [String: Any]
            switch command {
            case .help:
                payload = ["usage": Command.usage]
            case .status:
                payload = ["screenRecording": screenAccess() ? "granted" : "denied",
                           "accessibilityRequired": false, "daemonRequired": false,
                           "executable": URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path,
                           "permissionHelp": Self.permissionHelp]
            case .library:
                let stamp = ISO8601DateFormatter()
                let items: [CaptureItem]
                do { items = try library.items() }
                catch let error as CocoaError where error.code == .fileReadNoSuchFile { items = [] }
                payload = ["directory": library.directory.path, "items": items.map {
                    ["path": $0.url.path, "kind": $0.kind.rawValue, "byteCount": $0.byteCount,
                     "createdAt": stamp.string(from: $0.created)] as [String: Any]
                }]
            case .copy(let url):
                // Only captures in QuickShot's own folder: an agent cannot use
                // this to put an arbitrary file from the disk on the clipboard.
                let folder = library.directory.resolvingSymlinksInPath().standardizedFileURL
                let file = url.resolvingSymlinksInPath().standardizedFileURL
                guard file.deletingLastPathComponent() == folder,
                      let format = CaptureFormat.detect(file) else {
                    throw Failure(code: "not_a_capture", message: "Copy accepts only a capture listed by quickshot-cli library.", exit: 5)
                }
                guard ClipboardWriter.write(captureFile: file, isImage: format.kind == .image, to: pasteboard()) else {
                    throw Failure(code: "copy_failed", message: "Could not read the capture, so the clipboard was left as it was.", exit: 5)
                }
                payload = ["path": file.path, "kind": format.kind.rawValue, "copied": true]
            case .windows(let pid):
                try requirePermission()
                payload = ["windows": try windows().filter { pid == nil || $0.pid == pid }.map(\.json)]
            case let .capture(target, pid, output, format, fidelity):
                try requirePermission()
                guard !FileManager.default.fileExists(atPath: output.path) else {
                    throw Failure(code: "output_exists", message: "Choose a new output path; existing files are never overwritten.", exit: 5)
                }
                var directory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: output.deletingLastPathComponent().path, isDirectory: &directory), directory.boolValue else {
                    throw Failure(code: "output_directory_missing", message: "Create the output directory first.", exit: 5)
                }
                let selected = try selectedWindow(target, pid: pid)
                guard let result = await capture(target) else {
                    throw Failure(code: "capture_busy", message: "A capture is already running.", exit: 5)
                }
                let files: [URL]
                switch result {
                case .captured(let captured): files = captured
                case .cancelled: throw Failure(code: "capture_cancelled", message: "No image was captured.", exit: 5)
                case .failed(let message): throw Failure(code: "capture_failed", message: message, exit: 5)
                }
                // These are the private scratch outputs returned by CaptureRunner.
                defer {
                    for file in files { try? FileManager.default.removeItem(at: file) }
                    for directory in Set(files.map { $0.deletingLastPathComponent() }) { _ = rmdir(directory.path) }
                }
                guard !Task.isCancelled else { throw Failure(code: "capture_cancelled", message: "Capture was cancelled.", exit: 5) }
                _ = try selectedWindow(target, pid: pid)
                guard files.count == 1, let file = files.first,
                      let source = CGImageSourceCreateWithURL(file as CFURL, nil),
                      CGImageSourceGetType(source) as String? == "public.png",
                      CGImageSourceGetStatus(source) == .statusComplete,
                      let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                      image.width > 0, image.height > 0 else {
                    throw Failure(code: "invalid_image", message: "The capture did not produce one complete PNG image.", exit: 5)
                }
                // The CLI writes what was asked for or nothing: a failed step is an error.
                let prepared = format.prepare(file, fidelity: fidelity)
                let encoded = prepared.url
                defer { try? FileManager.default.removeItem(at: encoded) }
                if let failure = prepared.shrinkFailure ?? prepared.encodeFailure { throw failure }
                guard let final = CGImageSourceCreateWithURL(encoded as CFURL, nil),
                      let dimensions = CGImageSourceCopyPropertiesAtIndex(final, 0, nil) as? [CFString: Any],
                      let width = dimensions[kCGImagePropertyPixelWidth] as? Int,
                      let height = dimensions[kCGImagePropertyPixelHeight] as? Int else { throw CocoaError(.fileReadCorruptFile) }
                // copyItem refuses an existing destination, including one created after preflight.
                try FileManager.default.copyItem(at: encoded, to: output)
                var receipt: [String: Any] = ["path": output.path, "format": format.rawValue, "fidelity": fidelity.rawValue, "pixelWidth": width,
                    "pixelHeight": height, "capturedAt": ISO8601DateFormatter().string(from: Date()),
                    "visualVerification": "not_performed"]
                if let selected { receipt["window"] = selected.json }
                if case let .region(x, y, width, height) = target {
                    receipt["region"] = ["x": x, "y": y, "width": width, "height": height]
                }
                payload = receipt
            }
            return Reply(body: ["schemaVersion": 1, "ok": true, "result": payload], exit: 0)
        } catch let failure as Failure {
            return Reply(body: ["schemaVersion": 1, "ok": false,
                "error": ["code": failure.code, "message": failure.message]], exit: failure.exit)
        } catch {
            return Reply(body: ["schemaVersion": 1, "ok": false,
                "error": ["code": "capture_or_file_error", "message": error.localizedDescription]], exit: 5)
        }
    }

    private func requirePermission() throws {
        guard screenAccess() else { throw Failure(code: "permission_denied", message: Self.permissionHelp, exit: 3) }
    }

    private func selectedWindow(_ target: ScreenshotTarget, pid: Int32?) throws -> CaptureWindow? {
        guard case .window(let id) = target else { return nil }
        guard let window = try windows().first(where: { $0.id == id && $0.pid == pid }) else {
            throw Failure(code: "window_unavailable", message: "Window ID and PID no longer match an onscreen window. Run quickshot-cli windows again.", exit: 4)
        }
        return window
    }

    static let permissionHelp = "Enable Screen & System Audio Recording in System Settings > Privacy & Security for the executable or launching app macOS identifies, then rerun quickshot-cli status. The GUI app's grant may not cover this CLI. This command does not prompt or change permissions."

    static func systemWindows() throws -> [CaptureWindow] {
        guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            throw Failure(code: "window_server_unavailable", message: "No window list is available in this login session.", exit: 4)
        }
        return rows.compactMap { row in
            guard row[kCGWindowLayer as String] as? Int == 0,
                  let id = row[kCGWindowNumber as String] as? UInt32,
                  let pid = row[kCGWindowOwnerPID as String] as? Int32,
                  let rawBounds = row[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: rawBounds as CFDictionary),
                  bounds.width > 0, bounds.height > 0 else { return nil }
            return CaptureWindow(id: id, pid: pid, app: row[kCGWindowOwnerName as String] as? String ?? "",
                                 title: row[kCGWindowName as String] as? String ?? "", bounds: bounds)
        }
    }
}
