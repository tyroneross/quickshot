import AppKit
import ClipboardCore
import Foundation
import QuickShotCore
import Testing
import TestSupport
@testable import QuickShotCLI

/// The MCP server answers both protocol eras and runs the CLI's own checks.
/// Nothing here touches the real screen or clipboard.
@Suite @MainActor struct MCPServerTests {
    private func server(library: CaptureLibrary = CaptureLibrary(), pasteboard: NSPasteboard? = nil,
                        screen: Bool = false) -> MCPServer {
        var runner = CommandRunner(screenAccess: { screen }, windows: { [] }, capture: { _ in
            Issue.record("captured in a test"); return nil
        })
        runner.library = library
        if let pasteboard { runner.pasteboard = { pasteboard } }
        return MCPServer(runner: runner)
    }

    private func send(_ server: MCPServer, _ object: [String: Any]) async throws -> [String: Any] {
        let line = String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        return try #require(await server.handle(line: line))
    }

    @Test func legacyClientsInitializeAndGetTheirVersion() async throws {
        let reply = try await send(server(), ["jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": ["protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": "t", "version": "1"]]])
        let result = try #require(reply["result"] as? [String: Any])
        #expect(result["protocolVersion"] as? String == "2025-06-18")
        #expect((result["serverInfo"] as? [String: Any])?["name"] as? String == "quickshot")
    }

    @Test func modernClientsDiscover() async throws {
        let reply = try await send(server(), ["jsonrpc": "2.0", "id": "d", "method": "server/discover",
            "params": ["_meta": [MCPServer.versionKey: "2026-07-28"]]])
        let result = try #require(reply["result"] as? [String: Any])
        #expect((result["supportedVersions"] as? [String])?.contains("2026-07-28") == true)
        #expect(result["resultType"] as? String == "complete")
    }

    @Test func anUnknownVersionIsRefusedWithTheSupportedList() async throws {
        let reply = try await send(server(), ["jsonrpc": "2.0", "id": 2, "method": "tools/list",
            "params": ["_meta": [MCPServer.versionKey: "1900-01-01"]]])
        let error = try #require(reply["error"] as? [String: Any])
        #expect(error["code"] as? Int == -32022)
    }

    @Test func notificationsGetNoReply() async {
        #expect(await server().handle(line: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
    }

    @Test func listsSixToolsWithObjectSchemas() async throws {
        let reply = try await send(server(), ["jsonrpc": "2.0", "id": 3, "method": "tools/list"])
        let tools = try #require((reply["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        #expect(tools.count == 6)
        for tool in tools { #expect((tool["inputSchema"] as? [String: Any])?["type"] as? String == "object") }
    }

    /// Permission problems come back as a tool result the agent can read.
    @Test func deniedPermissionIsAToolErrorNotACapture() async throws {
        let reply = try await send(server(screen: false), ["jsonrpc": "2.0", "id": 4, "method": "tools/call",
            "params": ["name": "quickshot_capture_region", "arguments": ["x": 0, "y": 0, "width": 10, "height": 10, "output": "/tmp/never.png"]]])
        let result = try #require(reply["result"] as? [String: Any])
        #expect(result["isError"] as? Bool == true)
        let body = try #require(result["structuredContent"] as? [String: Any])
        #expect((body["error"] as? [String: Any])?["code"] as? String == "permission_denied")
    }

    @Test func copyPutsALibraryCaptureOnTheClipboardAndRefusesOtherFiles() async throws {
        let folder = try TempFolder()
        let library = CaptureLibrary(directory: folder.url)
        let shot = folder.url.appendingPathComponent("shot.png")
        try Data(Fixture.png).write(to: shot)
        let outside = try TempFolder()
        let stranger = outside.url.appendingPathComponent("secret.png")
        try Data(Fixture.png).write(to: stranger)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("quickshot-mcp-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        let mcp = server(library: library, pasteboard: pasteboard)

        let refused = try await send(mcp, ["jsonrpc": "2.0", "id": 5, "method": "tools/call",
            "params": ["name": "quickshot_copy_capture", "arguments": ["path": stranger.path]]])
        #expect((refused["result"] as? [String: Any])?["isError"] as? Bool == true)
        #expect(pasteboard.string(forType: .fileURL) == nil)

        let copied = try await send(mcp, ["jsonrpc": "2.0", "id": 6, "method": "tools/call",
            "params": ["name": "quickshot_copy_capture", "arguments": ["path": shot.path]]])
        #expect((copied["result"] as? [String: Any])?["isError"] as? Bool == false)
        #expect(pasteboard.data(forType: .png) == (try Data(contentsOf: shot)))
        #expect(pasteboard.types?.contains(ClipboardReader.ownWriteType) == true)
    }

    @Test func anOmittedOutputSavesANewFileInTheLibrary() throws {
        let folder = try TempFolder()
        let args = try MCPServer.commandArguments(for: "quickshot_capture_region",
            ["x": 0, "y": 0, "width": 5, "height": 5, "format": "jpeg"], library: CaptureLibrary(directory: folder.url))
        let output = try #require(args.firstIndex(of: "--output").map { args[$0 + 1] })
        #expect(output.hasPrefix(folder.url.path))
        #expect(output.hasSuffix(".jpg"))
    }
}
