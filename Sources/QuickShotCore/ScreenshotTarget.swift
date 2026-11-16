import Foundation

/// Explicit scopes; neither opens a picker nor copies to the clipboard.
public enum ScreenshotTarget: Sendable, Equatable {
    case window(UInt32)
    /// Global display coordinates in points, including negative origins.
    case region(x: Int, y: Int, width: Int, height: Int)

    public func arguments(output: URL) -> [String] {
        let scope: [String]
        switch self {
        case .window(let id): scope = ["-l\(id)", "-o"]
        case let .region(x, y, width, height): scope = ["-R\(x),\(y),\(width),\(height)"]
        }
        return ["-x", "-t", "png"] + scope + [output.path]
    }
}
