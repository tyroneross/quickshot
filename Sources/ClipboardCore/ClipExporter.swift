import Foundation
import ImageIO

public enum ClipExportError: Error, Equatable, LocalizedError {
    case missingFile(String)

    public var errorDescription: String? {
        switch self {
        case .missingFile(let name): "\(name) was moved or deleted, so nothing was saved."
        }
    }
}

/// Saves a copy of an item into a folder. The item itself stays where it is.
public enum ClipExporter {
    /// Returns the files written.
    public static func export(_ item: ClipItem, from store: ClipStore, to folder: URL, date: Date = Date()) throws -> [URL] {
        switch item.kind {
        case .text:
            return [try exportText(item.text, to: folder, date: date)]
        case .image:
            guard let source = store.imageURL(for: item) else { return [] }
            return [try exportImage(at: source, to: folder, date: date)]
        case .files:
            return try exportFiles(item.filePaths, to: folder)
        }
    }

    // The three pieces below need no store, so a caller can run them off the
    // main thread with plain values.

    public static func exportText(_ text: String, to folder: URL, date: Date = Date()) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try claimingUniqueName("Clipboard Text \(stamp(date))", "txt", in: folder) { destination in
            // Fails if the name was taken in the meantime, instead of replacing it.
            try Data(text.utf8).write(to: destination, options: .withoutOverwriting)
        }
    }

    public static func exportImage(at source: URL, to folder: URL, date: Date = Date()) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try claimingUniqueName("Clipboard Image \(stamp(date))", "png", in: folder) { destination in
            try FileManager.default.copyItem(at: source, to: destination)
        }
    }

    public static func exportFiles(_ paths: [String], to folder: URL) throws -> [URL] {
        // Check every file first, so a missing one cannot leave a partial export.
        if let missing = paths.first(where: { !FileManager.default.fileExists(atPath: $0) }) {
            throw ClipExportError.missingFile((missing as NSString).lastPathComponent)
        }
        return try paths.map { try copy(URL(fileURLWithPath: $0), to: folder) }
    }

    /// Copies one file into a folder under its own name, never over another file.
    public static func copy(_ source: URL, to folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try claimingUniqueName(source.deletingPathExtension().lastPathComponent, source.pathExtension, in: folder) { destination in
            try FileManager.default.copyItem(at: source, to: destination)
        }
    }

    /// Copies one image into a folder like `copy`, but without the GPS place
    /// it was taken: the copy is what gets dragged and pasted on. An image with
    /// no GPS data is copied byte for byte. Pixels are never re-encoded, and
    /// `source` is never changed. `keptLocation` is true when the image has
    /// GPS data that could not be removed; it is then copied as it is.
    public static func copyImageWithoutLocation(_ source: URL, to folder: URL) throws -> (url: URL, keptLocation: Bool) {
        guard hasLocation(source) else { return (try copy(source, to: folder), false) }
        // Written outside `folder` first: the destination call replaces files.
        // In a folder of its own: a refused write leaves ImageIO's hidden work file.
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("QuickShot-import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let stripped = work.appendingPathComponent(source.lastPathComponent)
        guard writeWithoutLocation(source, to: stripped), !hasLocation(stripped) else {
            return (try copy(source, to: folder), true)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = try claimingUniqueName(source.deletingPathExtension().lastPathComponent, source.pathExtension, in: folder) { destination in
            try FileManager.default.copyItem(at: stripped, to: destination)
        }
        return (url, false)
    }

    /// Whether the image carries a GPS dictionary (EXIF, or the matching XMP tags).
    public static func hasLocation(_ image: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(image as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return false }
        return properties[kCGImagePropertyGPSDictionary] != nil
    }

    /// A lossless copy with the GPS tags left out and the other tags kept.
    /// ImageIO does not do this for every file type (measured on macOS 27:
    /// JPEG, HEIC and TIFF lose their GPS tags; PNG keeps them and GIF is
    /// refused), so the caller checks the result with `hasLocation`.
    private static func writeWithoutLocation(_ image: URL, to output: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(image as CFURL, nil),
              let type = CGImageSourceGetType(source),
              let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil),
              let kept = CGImageMetadataCreateMutableCopy(metadata),
              let writer = CGImageDestinationCreateWithURL(output as CFURL, type, CGImageSourceGetCount(source), nil) else { return false }
        CGImageMetadataEnumerateTagsUsingBlock(metadata, nil, [kCGImageMetadataEnumerateRecursively: true] as CFDictionary) { path, tag in
            if (CGImageMetadataTagCopyName(tag) as String?)?.hasPrefix("GPS") == true {
                CGImageMetadataRemoveTagWithPath(kept, nil, path)
            }
            return true
        }
        // The flag alone drops every other tag from a JPEG and leaves the GPS
        // tags in a HEIC or TIFF; the filtered tags alone are enough for
        // those, and the flag covers a tag this filter does not know.
        let options = [kCGImageDestinationMetadata: kept, kCGImageMetadataShouldExcludeGPS: true] as CFDictionary
        return CGImageDestinationCopyImageSource(writer, source, options, nil)
    }

    /// Writes to a free name. Neither write used here replaces an existing
    /// file, so if another export takes the name first the write fails and
    /// the next free name is tried.
    static func claimingUniqueName(_ base: String, _ ext: String, in folder: URL, write: (URL) throws -> Void) throws -> URL {
        var lastError: Error?
        for _ in 0..<5 {
            let destination = unique(base, ext, in: folder)
            do {
                try write(destination)
                return destination
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                lastError = error
            }
        }
        throw lastError ?? CocoaError(.fileWriteUnknown)
    }

    static func unique(_ base: String, _ ext: String, in folder: URL) -> URL {
        let suffix = ext.isEmpty ? "" : ".\(ext)"
        var candidate = folder.appendingPathComponent(base + suffix)
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(base) (\(counter))\(suffix)")
            counter += 1
        }
        return candidate
    }

    static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return formatter.string(from: date)
    }
}
