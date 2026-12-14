import Foundation
import QuickShotCore

/// A Model Context Protocol server over stdio: one JSON-RPC message per line
/// on stdin, one reply per line on stdout. Every tool runs the same command
/// the CLI runs, so the checks (permission, PID guard, no overwrite, library
/// folder only) are the same whichever way an agent comes in.
///
/// Speaks both eras: 2026-07-28 clients probe with `server/discover` and send
/// the version in each request's `_meta`; older clients send `initialize`.
@MainActor
struct MCPServer {
    static let modernVersions = ["2026-07-28"]
    static let legacyVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    static let versionKey = "io.modelcontextprotocol/protocolVersion"
    static let serverInfo: [String: Any] = ["name": "quickshot", "title": "QuickShot", "version": "1.1.0"]
    static let instructions = """
    QuickShot takes macOS screenshots and puts captures on the clipboard. Call quickshot_status first; \
    if screenRecording is denied, report it and stop. Pick a window from quickshot_list_windows by app and \
    title, never the first one blindly. Captures default to new files in the QuickShot folder, where the \
    person sees them in the app. quickshot_copy_capture puts a capture on the clipboard so it can be pasted.
    """

    var runner = CommandRunner()

    /// Reads requests until stdin closes (the host's shutdown signal).
    func serve() async {
        do {
            for try await line in FileHandle.standardInput.bytes.lines {
                guard let reply = await handle(line: line) else { continue }
                let data = (try? JSONSerialization.data(withJSONObject: reply, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
                FileHandle.standardOutput.write(data + Data([10]))
            }
        } catch {
            FileHandle.standardError.write(Data("quickshot mcp: stdin failed: \(error)\n".utf8))
        }
    }

    /// One message in, at most one reply out. Notifications get no reply.
    func handle(line: String) async -> [String: Any]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        guard let message = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any],
              let method = message["method"] as? String else {
            return Self.error(id: NSNull(), code: -32700, message: "Parse error: send one JSON-RPC object per line.")
        }
        guard let id = message["id"], !(id is NSNull) else { return nil }
        let params = message["params"] as? [String: Any] ?? [:]
        let requested = (params["_meta"] as? [String: Any])?[Self.versionKey] as? String
        if let requested, !(Self.modernVersions + Self.legacyVersions).contains(requested) {
            return Self.error(id: id, code: -32022, message: "Unsupported protocol version",
                              data: ["supported": Self.modernVersions + Self.legacyVersions, "requested": requested])
        }
        let modern = requested.map(Self.modernVersions.contains) ?? false

        switch method {
        case "server/discover":
            return Self.result(id: id, [
                "resultType": "complete",
                "supportedVersions": Self.modernVersions + Self.legacyVersions,
                "capabilities": ["tools": [:] as [String: Any]],
                "_meta": ["io.modelcontextprotocol/serverInfo": Self.serverInfo],
                "instructions": Self.instructions,
                "ttlMs": 3_600_000, "cacheScope": "public",
            ])
        case "initialize":
            let asked = params["protocolVersion"] as? String ?? ""
            return Self.result(id: id, [
                "protocolVersion": Self.legacyVersions.contains(asked) ? asked : Self.legacyVersions[0],
                "capabilities": ["tools": [:] as [String: Any]],
                "serverInfo": Self.serverInfo,
                "instructions": Self.instructions,
            ])
        case "ping":
            return Self.result(id: id, [:])
        case "tools/list":
            var body: [String: Any] = ["tools": Self.tools]
            if modern { body.merge(["resultType": "complete", "ttlMs": 3_600_000, "cacheScope": "public"]) { $1 } }
            return Self.result(id: id, body)
        case "tools/call":
            guard let name = params["name"] as? String else {
                return Self.error(id: id, code: -32602, message: "tools/call needs a tool name.")
            }
            var body = await call(name, arguments: params["arguments"] as? [String: Any] ?? [:])
            if modern { body["resultType"] = "complete" }
            return Self.result(id: id, body)
        default:
            return Self.error(id: id, code: -32601, message: "Method not found: \(method)")
        }
    }

    /// Runs a tool. Problems an agent can fix (bad arguments, permission,
    /// a gone window) come back as `isError` results it can read, not as
    /// protocol errors.
    func call(_ name: String, arguments: [String: Any]) async -> [String: Any] {
        let args: [String]
        do { args = try Self.commandArguments(for: name, arguments, library: runner.library) }
        catch let failure as Failure { return Self.toolResult(["schemaVersion": 1, "ok": false, "error": ["code": failure.code, "message": failure.message]], image: nil) }
        catch { return Self.toolResult(["ok": false, "error": ["code": "invalid_arguments", "message": "\(error)"]], image: nil) }

        let reply = await runner.run(args)
        var image: (Data, String)?
        if arguments["return_image"] as? Bool == true, reply.exit == 0,
           let path = (reply.body["result"] as? [String: Any])?["path"] as? String,
           let attrs = try? FileManager.default.attributesOfItem(atPath: path),
           (attrs[.size] as? Int ?? .max) <= Self.maxInlineImageBytes,
           let data = FileManager.default.contents(atPath: path) {
            image = (data, Self.mimeType(for: path))
        }
        return Self.toolResult(reply.body, image: image)
    }

    /// Larger pictures stay on disk; the receipt gives their path.
    static let maxInlineImageBytes = 4 * 1024 * 1024

    static func commandArguments(for name: String, _ a: [String: Any], library: CaptureLibrary) throws -> [String] {
        func int(_ key: String) throws -> String {
            if let value = a[key] as? Int { return String(value) }
            if let value = a[key] as? Double, value.rounded() == value { return String(Int(value)) }
            throw Failure(code: "invalid_arguments", message: "\(key) must be a whole number.", exit: 2)
        }
        func output() throws -> [String] {
            let path: String
            if let given = a["output"] as? String {
                path = given
            } else {
                // A new file in the QuickShot folder, so the person sees it in the app.
                try library.ensureDirectory()
                let format = (a["format"] as? String).flatMap(ScreenshotFormat.init(extension:)) ?? .png
                path = library.directory.appendingPathComponent("Agent capture \(Self.stamp()).\(format == .jpeg ? "jpg" : format.rawValue)").path
            }
            var args = ["--output", path]
            if let fidelity = a["fidelity"] as? String { args += ["--fidelity", fidelity] }
            return args
        }
        switch name {
        case "quickshot_status": return ["status"]
        case "quickshot_list_captures": return ["library"]
        case "quickshot_list_windows": return a["pid"] == nil ? ["windows"] : ["windows", "--pid", try int("pid")]
        case "quickshot_capture_window":
            return ["capture", "--window", try int("window_id"), "--pid", try int("pid")] + (try output())
        case "quickshot_capture_region":
            return ["capture", "--region", [try int("x"), try int("y"), try int("width"), try int("height")].joined(separator: ",")] + (try output())
        case "quickshot_copy_capture":
            guard let path = a["path"] as? String else { throw Failure(code: "invalid_arguments", message: "path is required.", exit: 2) }
            return ["copy", "--path", path]
        default:
            throw Failure(code: "unknown_tool", message: "No tool named \(name). Call tools/list.", exit: 2)
        }
    }

    static func stamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss.SSS"
        return formatter.string(from: Date())
    }

    static func mimeType(for path: String) -> String {
        switch ScreenshotFormat(extension: URL(fileURLWithPath: path).pathExtension) {
        case .jpeg: "image/jpeg"
        case .tiff: "image/tiff"
        default: "image/png"
        }
    }

    static func toolResult(_ body: [String: Any], image: (Data, String)?) -> [String: Any] {
        let text = (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes]))
            .map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        var content: [[String: Any]] = [["type": "text", "text": text]]
        if let (data, mime) = image { content.append(["type": "image", "data": data.base64EncodedString(), "mimeType": mime]) }
        return ["content": content, "structuredContent": body, "isError": (body["ok"] as? Bool) != true]
    }

    static func result(id: Any, _ result: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    static func error(id: Any, code: Int, message: String, data: [String: Any]? = nil) -> [String: Any] {
        var error: [String: Any] = ["code": code, "message": message]
        if let data { error["data"] = data }
        return ["jsonrpc": "2.0", "id": id, "error": error]
    }

    // MARK: Tool definitions

    private static let fidelity: [String: Any] = ["type": "string", "enum": ["high", "lower"],
        "description": "high (default) keeps every pixel; lower halves Retina captures."]
    private static let outputPath: [String: Any] = ["type": "string",
        "description": "Optional absolute path for a NEW file ending in .png, .jpg, .jpeg, .tif or .tiff; its folder must exist. Omit to save in the QuickShot folder, where the person sees it."]
    private static let format: [String: Any] = ["type": "string", "enum": ["png", "jpeg", "tiff"],
        "description": "File type when output is omitted. Default png."]
    private static let returnImage: [String: Any] = ["type": "boolean",
        "description": "Also return the picture inline (up to 4 MB) so you can look at it."]
    private static let readOnly: [String: Any] = ["readOnlyHint": true, "destructiveHint": false, "openWorldHint": false]
    private static let writes: [String: Any] = ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": false, "openWorldHint": false]

    private static func schema(_ properties: [String: Any] = [:], required: [String] = []) -> [String: Any] {
        ["type": "object", "properties": properties, "required": required, "additionalProperties": false]
    }

    static let tools: [[String: Any]] = [
        ["name": "quickshot_status", "title": "Check capture permission",
         "description": "Reports whether this process has Screen Recording permission. Never prompts. Call first.",
         "inputSchema": schema(), "annotations": readOnly],
        ["name": "quickshot_list_windows", "title": "List windows",
         "description": "Lists onscreen windows with app, title, window ID, PID and bounds in global points. Needs Screen Recording.",
         "inputSchema": schema(["pid": ["type": "integer", "description": "Only this app's windows."]]),
         "annotations": readOnly],
        ["name": "quickshot_capture_window", "title": "Screenshot a window",
         "description": "Captures one window (no shadow) by the window ID and PID from quickshot_list_windows. Fails if they no longer match. Never overwrites a file.",
         "inputSchema": schema(["window_id": ["type": "integer"], "pid": ["type": "integer"],
                                "output": outputPath, "format": format, "fidelity": fidelity, "return_image": returnImage],
                               required: ["window_id", "pid"]),
         "annotations": writes],
        ["name": "quickshot_capture_region", "title": "Screenshot a region",
         "description": "Captures a rectangle of the screen in global points (negative origins reach other displays), including any windows over it. Never overwrites a file.",
         "inputSchema": schema(["x": ["type": "integer"], "y": ["type": "integer"],
                                "width": ["type": "integer", "minimum": 1], "height": ["type": "integer", "minimum": 1],
                                "output": outputPath, "format": format, "fidelity": fidelity, "return_image": returnImage],
                               required: ["x", "y", "width", "height"]),
         "annotations": writes],
        ["name": "quickshot_list_captures", "title": "List captures",
         "description": "Lists the screenshots and recordings in the QuickShot folder, newest first. No permission needed.",
         "inputSchema": schema(), "annotations": readOnly],
        ["name": "quickshot_copy_capture", "title": "Put a capture on the clipboard",
         "description": "Puts one capture from the QuickShot folder on the clipboard (file link plus picture), replacing what was there, so it can be pasted into another app. The QuickShot window then shows it as On clipboard. Only files listed by quickshot_list_captures are accepted.",
         "inputSchema": schema(["path": ["type": "string", "description": "Absolute path from quickshot_list_captures."]], required: ["path"]),
         "annotations": writes],
    ]
}
