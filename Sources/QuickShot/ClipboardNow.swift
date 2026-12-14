import AppKit
import ClipboardCore
import Observation
import QuickShotCore

/// What a paste would put down right now.
enum ClipboardContent: Equatable {
    case empty
    /// A QuickShot capture file (screenshot, marked copy or recording).
    case capture(URL)
    /// A history item QuickShot put back, or a copy history recorded.
    case own(title: String, kind: String)
    /// Copied in another app; described by type only, never read.
    case other(PasteboardSummary)

    /// One line for the window: what is there, in words.
    var line: String {
        switch self {
        case .empty: "Nothing"
        case .capture(let url): url.deletingPathExtension().lastPathComponent
        case .own(let title, let kind): "\(kind): \(title)"
        case .other(let summary):
            switch summary {
            case .empty: "Nothing"
            case .secret: "Something private from another app"
            case .files: "Files from another app"
            case .image: "An image from another app"
            case .text: "Text from another app"
            case .other: "Something from another app"
            }
        }
    }

    var symbol: String {
        switch self {
        case .empty: "clipboard"
        case .capture(let url): CaptureFormat.kind(forExtension: url.pathExtension) == .video ? "video" : "photo"
        case .own: "doc.on.clipboard"
        case .other(let summary):
            switch summary {
            case .secret: "lock"
            case .files: "doc"
            case .image: "photo"
            default: "doc.on.clipboard"
            }
        }
    }

    var captureURL: URL? {
        if case .capture(let url) = self { url } else { nil }
    }
}

/// Watches one pasteboard and says what is on it.
///
/// QuickShot knows exactly what it wrote, so its own copies are named. A copy
/// from another app is described from its type names only: its content is
/// never read, so a password copied in a manager stays unopened. Only the
/// change counter is polled, which costs nothing while nothing changes.
@MainActor
@Observable
final class ClipboardNow {
    static let shared = ClipboardNow()
    static let interval: TimeInterval = 0.5

    // Settable inside the module so render tests can show a state without
    // touching the real clipboard.
    internal(set) var content: ClipboardContent = .empty

    @ObservationIgnored let pasteboard: NSPasteboard
    @ObservationIgnored private var lastOwnWrite: (count: Int, content: ClipboardContent)?
    @ObservationIgnored private var lastCount = Int.min
    @ObservationIgnored private var timer: Timer?

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
        refresh()
    }

    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer?.tolerance = Self.interval / 5
    }

    /// QuickShot just wrote `content` to `pasteboard`. Writes to any other
    /// pasteboard (tests, drags) are not what a paste would use.
    func didWrite(_ content: ClipboardContent, to pasteboard: NSPasteboard) {
        guard pasteboard.name == self.pasteboard.name else { return }
        lastOwnWrite = (pasteboard.changeCount, content)
        lastCount = Int.min
        refresh()
    }

    /// History read and kept this copy (it was not private), so its words
    /// can be shown instead of "Text from another app".
    func didRecord(_ content: ClipboardContent, changeCount: Int, on pasteboard: NSPasteboard) {
        guard pasteboard.name == self.pasteboard.name, changeCount == pasteboard.changeCount else { return }
        lastOwnWrite = (changeCount, content)
        lastCount = Int.min
        refresh()
    }

    func refresh() {
        let count = pasteboard.changeCount
        guard count != lastCount else { return }
        lastCount = count
        let new: ClipboardContent
        if let own = lastOwnWrite, own.count == count {
            new = own.content
        } else {
            lastOwnWrite = nil
            new = Self.describe(pasteboard)
        }
        if new != content { content = new }
    }

    /// A copy QuickShot made before it was last opened still carries its
    /// marker; its file link is QuickShot's own data, so that one is read.
    static func describe(_ pasteboard: NSPasteboard) -> ClipboardContent {
        let types = (pasteboard.types ?? []).map(\.rawValue)
        if types.contains(ClipboardReader.ownWriteType.rawValue),
           let raw = pasteboard.string(forType: .fileURL),
           let url = URL(string: raw), url.isFileURL,
           CaptureFormat.kind(forExtension: url.pathExtension) != nil {
            return .capture(url)
        }
        let summary = PasteboardSummary.of(types: types)
        return summary == .empty ? .empty : .other(summary)
    }
}
