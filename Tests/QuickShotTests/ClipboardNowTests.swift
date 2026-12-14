import AppKit
import ClipboardCore
import Foundation
import QuickShotCore
import TestSupport
import Testing
@testable import QuickShot

/// "On clipboard" says exactly what QuickShot put there, and describes other
/// apps' copies by type only. Every test uses a private pasteboard.
@MainActor
@Suite struct ClipboardNowTests {
    private func scratch() -> NSPasteboard {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("quickshot-now-test-\(UUID().uuidString)"))
        pasteboard.clearContents()
        return pasteboard
    }

    @Test func aCaptureQuickShotCopiedIsNamedAndFoundOnItsCard() throws {
        let pasteboard = scratch()
        defer { pasteboard.releaseGlobally() }
        let now = ClipboardNow(pasteboard: pasteboard)
        let url = URL(fileURLWithPath: "/tmp/Screenshot 2026-12-07 at 02.03.15.png")
        pasteboard.clearContents()
        pasteboard.setString(url.absoluteString, forType: .fileURL)

        now.didWrite(.capture(url), to: pasteboard)

        #expect(now.content == .capture(url))
        #expect(now.content.line == "Screenshot 2026-12-07 at 02.03.15")
        #expect(now.content.captureURL == url)
    }

    @Test func aWriteToAnotherPasteboardIsIgnored() {
        let watched = scratch(), other = scratch()
        defer { watched.releaseGlobally(); other.releaseGlobally() }
        let now = ClipboardNow(pasteboard: watched)
        other.setString("x", forType: .string)

        now.didWrite(.own(title: "x", kind: "Text"), to: other)

        #expect(now.content == .empty)
    }

    /// Another app's copy replaces QuickShot's; its text is never read.
    @Test func anotherAppsCopyIsDescribedByTypeOnly() {
        let pasteboard = scratch()
        defer { pasteboard.releaseGlobally() }
        let now = ClipboardNow(pasteboard: pasteboard)
        pasteboard.setString("ours", forType: .string)
        now.didWrite(.own(title: "ours", kind: "Text"), to: pasteboard)

        pasteboard.clearContents()
        pasteboard.setString("hunter2", forType: .string)
        now.refresh()

        #expect(now.content == .other(.text))
        #expect(!now.content.line.contains("hunter2"))
    }

    @Test func aPrivateCopyIsCalledPrivate() {
        let pasteboard = scratch()
        defer { pasteboard.releaseGlobally() }
        let item = NSPasteboardItem()
        item.setString("secret", forType: .string)
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        pasteboard.writeObjects([item])

        let now = ClipboardNow(pasteboard: pasteboard)

        #expect(now.content == .other(.secret))
        #expect(now.content.line == "Something private from another app")
    }

    /// QuickShot was quit and reopened: its earlier copy is still recognised.
    @Test func aCaptureCopiedBeforeRelaunchIsRecognised() throws {
        let folder = try TempFolder()
        let url = folder.url.appendingPathComponent("shot.png")
        try writeRealPNG(to: url, hue: 0.5)
        let item = CaptureItem(url: url, kind: .image, created: Date(), byteCount: 1)
        let pasteboard = scratch()
        defer { pasteboard.releaseGlobally() }
        #expect(CaptureActions.copy(item, to: pasteboard))

        let now = ClipboardNow(pasteboard: pasteboard)

        #expect(now.content.captureURL?.standardizedFileURL == url.standardizedFileURL)
    }

    /// History recorded this copy, so its own words can be shown.
    @Test func aRecordedCopyShowsItsTitleUntilTheClipboardChanges() {
        let pasteboard = scratch()
        defer { pasteboard.releaseGlobally() }
        let now = ClipboardNow(pasteboard: pasteboard)
        pasteboard.setString("Meeting notes\nline two", forType: .string)

        now.didRecord(.own(title: "Meeting notes", kind: "Text"), changeCount: pasteboard.changeCount, on: pasteboard)
        #expect(now.content.line == "Text: Meeting notes")

        // A stale record (an older change count) is not applied.
        now.didRecord(.own(title: "Old", kind: "Text"), changeCount: pasteboard.changeCount - 1, on: pasteboard)
        #expect(now.content.line == "Text: Meeting notes")
    }

    @Test(arguments: [
        ([String](), PasteboardSummary.empty),
        ([NSPasteboard.PasteboardType.fileURL.rawValue, NSPasteboard.PasteboardType.string.rawValue], .files),
        ([NSPasteboard.PasteboardType.png.rawValue], .image),
        ([NSPasteboard.PasteboardType.rtf.rawValue, NSPasteboard.PasteboardType.tiff.rawValue], .text),
        (["com.example.custom"], .other),
        (["com.agilebits.onepassword", NSPasteboard.PasteboardType.string.rawValue], .secret),
    ])
    func summaryJudgesFromTypeNames(types: [String], expected: PasteboardSummary) {
        #expect(PasteboardSummary.of(types: types) == expected)
    }
}
