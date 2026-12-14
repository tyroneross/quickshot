import AppKit

/// What kind of thing is on a pasteboard, judged from its type names alone.
///
/// Used to say "On clipboard: text from another app" without reading the
/// text: a copy QuickShot did not make is never opened to describe it.
public enum PasteboardSummary: Sendable, Equatable {
    case empty
    /// Marked private, short-lived or machine-made by the app that copied it.
    case secret
    case files
    case image
    case text
    /// Something QuickShot has no word for (a custom app format).
    case other

    public static func of(types: [String]) -> PasteboardSummary {
        let set = Set(types)
        if set.isEmpty { return .empty }
        if !set.isDisjoint(with: ClipboardReader.markerTypes) { return .secret }
        if set.contains(NSPasteboard.PasteboardType.fileURL.rawValue) { return .files }
        // Rich text apps add a picture of the text; that copy is text.
        let rich = set.contains(NSPasteboard.PasteboardType.rtf.rawValue)
            || set.contains(NSPasteboard.PasteboardType.html.rawValue)
        if !rich, set.contains(NSPasteboard.PasteboardType.png.rawValue)
            || set.contains(NSPasteboard.PasteboardType.tiff.rawValue) { return .image }
        if rich || set.contains(NSPasteboard.PasteboardType.string.rawValue) { return .text }
        return .other
    }

    public static func of(_ pasteboard: NSPasteboard) -> PasteboardSummary {
        of(types: (pasteboard.types ?? []).map(\.rawValue))
    }
}
