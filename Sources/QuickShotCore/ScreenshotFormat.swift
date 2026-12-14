import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum ScreenshotFormat: String, CaseIterable, Sendable {
    case png, jpeg, tiff

    public init?(extension ext: String) {
        switch ext.lowercased() {
        case "jpg", "jpeg": self = .jpeg
        case "tif", "tiff": self = .tiff
        default: self.init(rawValue: ext.lowercased())
        }
    }

    /// The input is a validated PNG in the capture's private scratch folder.
    public func encode(_ input: URL) throws -> URL {
        guard self != .png else { return input }
        let output = input.deletingPathExtension().appendingPathExtension(rawValue)
        let type = self == .jpeg ? UTType.jpeg : UTType.tiff
        guard let source = CGImageSourceCreateWithURL(input as CFURL, nil),
              let writer = CGImageDestinationCreateWithURL(output as CFURL, type.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        let settings = self == .jpeg ? [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary : nil
        CGImageDestinationAddImageFromSource(writer, source, 0, settings)
        guard CGImageDestinationFinalize(writer) else {
            try? FileManager.default.removeItem(at: output)
            // A failed write also leaves ImageIO's empty hidden work file
            // (".<name>-XXXXXX") beside it, which would keep the scratch
            // folder from being removed.
            let folder = output.deletingLastPathComponent()
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            where name.hasPrefix(".\(output.lastPathComponent)-") {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
            throw CocoaError(.fileWriteUnknown)
        }
        return output
    }

    /// What `prepare` produced. `url` is always a file that exists: the
    /// requested image, or the best earlier stage when a step failed.
    public struct Prepared: @unchecked Sendable {
        public let url: URL
        /// Set when the 1x copy could not be made; `url` is then full size.
        public let shrinkFailure: Error?
        /// Set when the file type could not be written; `url` is then a PNG.
        public let encodeFailure: Error?
    }

    /// The one shrink-then-encode path for the app and the CLI. `scratch` is a
    /// validated PNG in a private scratch folder. Every earlier stage that
    /// `url` replaces is deleted here, the scratch PNG included, so the caller
    /// owns exactly one file afterwards. Nothing is thrown: each caller reads
    /// the failures and applies its own policy.
    public func prepare(
        _ scratch: URL, fidelity: ScreenshotFidelity,
        shrink: (URL) throws -> URL = ImageShrinker.shrink
    ) -> Prepared {
        var shrinkFailure: Error?
        var encodeFailure: Error?
        var current = scratch
        if fidelity == .lower {
            do { current = try shrink(scratch) } catch { shrinkFailure = error }
        }
        if current != scratch { try? FileManager.default.removeItem(at: scratch) }
        do {
            let encoded = try encode(current)
            if encoded != current { try? FileManager.default.removeItem(at: current) }
            current = encoded
        } catch { encodeFailure = error }
        return Prepared(url: current, shrinkFailure: shrinkFailure, encodeFailure: encodeFailure)
    }
}
