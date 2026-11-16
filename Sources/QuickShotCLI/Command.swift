import Foundation
import QuickShotCore

enum Command: Equatable {
    case help
    case status
    case windows(pid: Int32?)
    case capture(target: ScreenshotTarget, pid: Int32?, output: URL)

    static let usage = """
    quickshot-cli — one capture per command; no daemon
      quickshot-cli status
      quickshot-cli windows [--pid PID]
      quickshot-cli capture --window ID --pid PID --output /absolute/new.png
      quickshot-cli capture --region X,Y,WIDTH,HEIGHT --output /absolute/new.png
    All replies are JSON. Status never prompts. Capture requires Screen Recording.
    Window IDs come from windows; PID guards against selecting another app.
    Regions use global display coordinates in points and include visible content.
    Existing output files are never overwritten. No clipboard access or UI actions.
    Exit codes: 0 success, 2 arguments, 3 permission, 4 target, 5 capture or file error.
    """

    static func parse(_ arguments: [String]) throws -> Command {
        guard let verb = arguments.first else { return .help }
        if arguments == ["--help"] || arguments == ["help"] { return .help }
        guard ["status", "windows", "capture"].contains(verb) else {
            throw Failure(code: "invalid_arguments", message: "Unknown command. Run quickshot-cli --help.", exit: 2)
        }
        var flags: [String: String] = [:]
        var i = 1
        while i < arguments.count {
            let key = arguments[i]
            guard ["--pid", "--window", "--region", "--output"].contains(key),
                  i + 1 < arguments.count, flags[key] == nil else { throw invalid() }
            flags[key] = arguments[i + 1]
            i += 2
        }
        func pid() throws -> Int32? {
            guard let raw = flags["--pid"] else { return nil }
            guard let value = Int32(raw), value > 0 else { throw invalid() }
            return value
        }
        switch verb {
        case "status":
            guard flags.isEmpty else { throw invalid() }
            return .status
        case "windows":
            guard flags.keys.allSatisfy({ $0 == "--pid" }) else { throw invalid() }
            return .windows(pid: try pid())
        default:
            guard let path = flags["--output"], path.hasPrefix("/"),
                  URL(fileURLWithPath: path).pathExtension.lowercased() == "png" else {
                throw Failure(code: "invalid_arguments", message: "Use --output with an absolute path ending in .png.", exit: 2)
            }
            let output = URL(fileURLWithPath: path).standardizedFileURL
            if let raw = flags["--window"], let id = UInt32(raw), id > 0,
               flags["--region"] == nil, let owner = try pid() {
                return .capture(target: .window(id), pid: owner, output: output)
            }
            if let raw = flags["--region"], flags["--window"] == nil, flags["--pid"] == nil {
                let parts = raw.split(separator: ",", omittingEmptySubsequences: false)
                let values = parts.compactMap { Int($0) }
                if parts.count == 4, values.count == 4, values[2] > 0, values[3] > 0,
                   !values[0].addingReportingOverflow(values[2]).overflow,
                   !values[1].addingReportingOverflow(values[3]).overflow {
                    return .capture(target: .region(x: values[0], y: values[1], width: values[2], height: values[3]), pid: nil, output: output)
                }
            }
            throw invalid()
        }
    }

    private static func invalid() -> Failure {
        Failure(code: "invalid_arguments", message: "Use either --window ID --pid PID or --region X,Y,WIDTH,HEIGHT. Run quickshot-cli --help.", exit: 2)
    }
}

struct Failure: Error {
    let code: String
    let message: String
    let exit: Int32
}
