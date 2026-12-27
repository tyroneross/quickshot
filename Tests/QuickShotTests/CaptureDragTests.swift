import AppKit
import QuickShotCore
import Testing
import UniformTypeIdentifiers
@testable import QuickShot

@MainActor
struct CaptureDragTests {
    func load(_ provider: NSItemProvider, _ type: UTType) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, error in
                if let data { continuation.resume(returning: data) }
                else { continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
            }
        }
    }

    @Test func screenshotCanDropAsFileOrImage() async throws {
        let harness = try ClipboardHarness()
        let item = try harness.addCapture(named: "Screen shot #1 – 50%.png")
        let source = try Data(contentsOf: item.url)
        for drag in [DragPayload.capture(item), DragPayload.provider(for: .capture(item), store: harness.store)] {
            #expect(drag.suggestedName == item.url.lastPathComponent)
            #expect(drag.hasItemConformingToTypeIdentifier(UTType.image.identifier))
            let bytes = try await load(drag, .png)
            let file = try await load(drag, .fileURL)
            #expect(bytes == source)
            #expect(URL(dataRepresentation: file, relativeTo: nil) == item.url)
            let board = harness.pasteboard
            board.clearContents()
            let entry = NSPasteboardItem()
            entry.setData(file, forType: .fileURL)
            entry.setData(bytes, forType: .png)
            try #require(board.writeObjects([entry]))
            let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
            #expect(files == [item.url])
            #expect(board.data(forType: .png) == source)
        }
    }

    @Test func missingFileCannotBeDragged() throws {
        let harness = try ClipboardHarness()
        let item = try harness.addCapture(named: "removed.png")
        try FileManager.default.removeItem(at: item.url)
        #expect(DragPayload.capture(item).registeredTypeIdentifiers.isEmpty)
    }
}
