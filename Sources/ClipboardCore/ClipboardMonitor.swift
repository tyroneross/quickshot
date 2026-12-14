import AppKit

/// Watches a pasteboard and records each new copy.
///
/// macOS has no "clipboard changed" event, so the monitor reads the change
/// counter on a timer. A tick that finds the counter unchanged does nothing else.
@MainActor
public final class ClipboardMonitor {
    public enum State: Sendable, Equatable {
        case running
        case paused
        /// macOS is set to deny this app the clipboard ("Paste from Other Apps").
        case blocked
    }

    public static let interval: TimeInterval = 0.5

    public private(set) var state: State = .running
    /// The last copy recorded and the change count it was read at. While the
    /// count still matches, that item is what a paste would put down.
    public private(set) var lastRecorded: (changeCount: Int, item: ClipItem)?
    private let pasteboard: NSPasteboard
    private let store: ClipStore
    private let frontmostApp: () -> String?
    private let accessDenied: () -> Bool
    private let read: Read
    private let onChange: () -> Void
    private var lastChangeCount: Int
    private var timer: Timer?
    private var activationObserver: NSObjectProtocol?
    /// Apps that came to the front since the last check.
    private var appsSinceLastTick: Set<String> = []

    /// The app in front right now, by bundle identifier.
    public static let systemFrontmostApp: () -> String? = {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    }

    /// - Parameters:
    ///   - frontmostApp: bundle identifier of the app in front, used as the
    ///     source of a copy. A copy made by a background app is attributed to
    ///     whatever is in front.
    ///   - accessDenied: whether macOS denies this app the clipboard.
    ///   - onChange: called after an item is recorded or the state changes.
    /// Reads one copy from a pasteboard: the pasteboard, the app the copy is
    /// attributed to, and the apps in front since the last check.
    public typealias Read = (NSPasteboard, String?, Set<String>) -> ClipboardReader.Outcome

    public init(
        pasteboard: NSPasteboard = .general,
        store: ClipStore,
        frontmostApp: @escaping () -> String? = ClipboardMonitor.systemFrontmostApp,
        accessDenied: (() -> Bool)? = nil,
        read: @escaping Read = { ClipboardReader.read($0, sourceApp: $1, recentApps: $2) },
        onChange: @escaping () -> Void
    ) {
        self.pasteboard = pasteboard
        self.store = store
        self.frontmostApp = frontmostApp
        self.accessDenied = accessDenied ?? { Self.systemDenies(pasteboard) }
        self.read = read
        self.onChange = onChange
        // What was copied before launch is not history.
        lastChangeCount = pasteboard.changeCount
        noteActivated(frontmostApp())
    }

    isolated deinit { stop() }

    public func start() {
        stop()
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        timer?.tolerance = Self.interval / 5
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            Task { @MainActor in self?.noteActivated(app) }
        }
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        activationObserver = nil
    }

    /// Records that an app came to the front. A copy made in one app is often
    /// noticed only after the person has switched to another, so every app
    /// seen since the last check counts when deciding whether to skip it.
    public func noteActivated(_ bundleIdentifier: String?) {
        if let bundleIdentifier { appsSinceLastTick.insert(bundleIdentifier) }
    }

    public var isPaused: Bool {
        get { state == .paused }
        set {
            guard newValue != isPaused else { return }
            // Copies made while paused are not picked up afterwards.
            lastChangeCount = pasteboard.changeCount
            setState(newValue ? .paused : .running)
            // Resuming says "running" only until the next tick confirms access.
            if !newValue { ticksSinceAccessCheck = Self.accessCheckEvery }
        }
    }

    /// Idle ticks between access checks (at two ticks a second, five seconds).
    static let accessCheckEvery = 10
    private var ticksSinceAccessCheck = accessCheckEvery

    /// Makes the next tick check access, for example when the app comes to
    /// the front after the person may have changed the setting.
    public func checkAccessSoon() {
        ticksSinceAccessCheck = Self.accessCheckEvery
    }

    /// One check of the pasteboard. The timer calls this; tests call it directly.
    public func tick() {
        guard state != .paused else { return }
        // Front-app tracking has to run every tick (an app in front between
        // copies still counts); the access check is dearer and only matters
        // when there is a new copy to judge, or every so often while idle.
        let current = frontmostApp()
        let recentApps = appsSinceLastTick
        // The next interval starts with whatever is in front now: an app that
        // stays in front across a check still counts for the copy that follows.
        appsSinceLastTick = current.map { [$0] } ?? []
        let count = pasteboard.changeCount
        ticksSinceAccessCheck += 1
        guard count != lastChangeCount || ticksSinceAccessCheck >= Self.accessCheckEvery else { return }
        ticksSinceAccessCheck = 0
        if accessDenied() {
            setState(.blocked)
            return
        }
        setState(.running)
        guard count != lastChangeCount else { return }
        lastChangeCount = count
        let outcome = read(pasteboard, current, recentApps)
        // The checks and the content must describe the same copy. If the
        // clipboard changed while it was being read, drop this read; the next
        // check sees the new copy and judges it on its own.
        guard pasteboard.changeCount == count else { return }
        guard case .item(let candidate) = outcome else { return }
        if let recorded = try? store.record(candidate) {
            lastRecorded = (count, recorded)
            onChange()
        }
    }

    private func setState(_ new: State) {
        guard new != state else { return }
        state = new
        onChange()
    }

    private static func systemDenies(_ pasteboard: NSPasteboard) -> Bool {
        if #available(macOS 15.4, *) { return pasteboard.accessBehavior == .alwaysDeny }
        return false
    }
}
