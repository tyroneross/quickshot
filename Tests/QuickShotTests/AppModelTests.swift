import AppKit
import ImageIO
import Foundation
import QuickShotCore
import TestSupport
import Testing
@testable import QuickShot

@MainActor
@Suite struct AppModelTests {
    @Test func aCaptureIsFiledListedAndSelected() async throws {
        let harness = try Harness(tool: Tool.writesPNG)
        harness.model.start()

        harness.model.capture(.area)
        #expect(harness.model.isCapturing)
        try await harness.waitUntilIdle()

        #expect(harness.model.items.count == 1)
        let item = try #require(harness.model.items.first)
        #expect(item.kind == .image)
        #expect(item.url.lastPathComponent.hasPrefix("Screenshot "))
        #expect(item.url.deletingLastPathComponent().standardizedFileURL == harness.captures.url.standardizedFileURL)
        #expect(harness.model.selection == item.id)
        #expect(harness.model.notice == nil)
    }

    @Test func theLibraryWindowHidesDuringACaptureAndReturnsAfter() async throws {
        let harness = try Harness(tool: Tool.writesPNG)
        harness.model.start()

        harness.model.capture(.area)
        #expect(!harness.windowVisible, "the window must be out of the picture while the picker is open")
        try await harness.waitUntilIdle()

        #expect(harness.windowEvents == ["hide", "show"])
        #expect(harness.windowVisible)
    }

    @Test func withoutScreenAccessNothingIsCapturedAndThePersonIsTold() async throws {
        let harness = try Harness(tool: Tool.writesPNG, granted: false)
        harness.model.start()
        #expect(harness.model.notice == .permissionNeeded, "the need is stated at launch")
        #expect(harness.access.requests == 0, "no system prompt until a capture is asked for")
        #expect(!harness.model.askedForAccess, "the first step shown is turning it on")

        harness.model.capture(.area)
        try await Task.sleep(for: .milliseconds(200))

        #expect(!harness.model.isCapturing)
        #expect(!harness.toolRan, "the tool must not run without access")
        #expect(harness.access.requests == 1)
        #expect(harness.model.askedForAccess, "after asking, the step shown is reopening the app")
        #expect(harness.model.notice == .permissionNeeded)
        #expect(harness.model.items.isEmpty)
        #expect(harness.windowEvents == ["show"])
    }

    /// Reopen starts a new copy first and quits this one only when that worked.
    @Test func reopenQuitsOnlyAfterTheNewCopyStartsAndIgnoresASecondClick() throws {
        let harness = try Harness(tool: Tool.writesPNG, granted: false)
        var launches: [@MainActor (String?) -> Void] = []
        var quits = 0
        harness.model.launchNewInstance = { launches.append($0) }
        harness.model.quit = { quits += 1 }

        harness.model.reopen()
        harness.model.reopen() // a second click while the first is still starting
        #expect(launches.count == 1, "a second click started a second copy")
        #expect(quits == 0, "this copy quit before the new one was running")

        launches[0](nil)
        #expect(quits == 1)
    }

    /// A capture and a reopen must never overlap, or quitting could be
    /// cancelled and leave two copies of the app running.
    @Test func captureAndReopenExcludeEachOther() async throws {
        let reopening = try Harness(tool: Tool.writesPNG)
        var launches = 0
        reopening.model.launchNewInstance = { _ in launches += 1 }
        reopening.model.start()
        reopening.model.reopen()
        reopening.model.capture(.area)
        #expect(!reopening.model.isCapturing, "a capture started while the app was reopening")
        #expect(!reopening.toolRan)

        let capturing = try Harness(tool: Tool.waits)
        var secondLaunches = 0
        capturing.model.launchNewInstance = { _ in secondLaunches += 1 }
        capturing.model.start()
        capturing.model.capture(.recording)
        try await capturing.waitUntil { capturing.toolRan }
        capturing.model.reopen()
        #expect(secondLaunches == 0, "a reopen started during a capture")
        #expect(!capturing.model.isReopening)
        capturing.model.cancelCapture()
        try await capturing.waitUntilIdle()
        #expect(launches == 1)
    }

    @Test func aFailedReopenKeepsTheAppRunningAndSaysWhy() throws {
        let harness = try Harness(tool: Tool.writesPNG, granted: false)
        var quits = 0
        harness.model.launchNewInstance = { $0("The application cannot be opened.") }
        harness.model.quit = { quits += 1 }

        harness.model.reopen()

        #expect(quits == 0, "the only running copy quit after a failed relaunch")
        #expect(!harness.model.isReopening, "a retry must be possible")
        guard case .problem(let message, _)? = harness.model.notice else {
            Issue.record("expected a problem notice")
            return
        }
        #expect(message.contains("The application cannot be opened."))
    }

    @Test func thePermissionNoticeClearsOnceAccessIsGranted() throws {
        let harness = try Harness(tool: Tool.writesPNG, granted: false)
        harness.model.start()

        harness.model.refreshAccess()
        #expect(harness.model.notice == .permissionNeeded)

        harness.access.setGranted(true)
        harness.model.refreshAccess()
        #expect(harness.model.notice == nil)
    }

    @Test func aCancelledCaptureSaysNothingWasSavedAndRestoresTheWindow() async throws {
        let harness = try Harness(tool: Tool.cancels, windowVisible: true)
        harness.model.start()

        harness.model.capture(.recording)
        try await harness.waitUntilIdle()

        #expect(harness.model.notice == .nothingSaved)
        #expect(harness.model.items.isEmpty)
        #expect(harness.windowEvents == ["hide", "show"])
    }

    @Test func aCancelledCaptureLeavesAClosedWindowClosed() async throws {
        let harness = try Harness(tool: Tool.cancels, windowVisible: false)
        harness.model.start()

        harness.model.capture(.area)
        try await harness.waitUntilIdle()

        #expect(harness.windowEvents == ["hide"])
        #expect(!harness.windowVisible)
    }

    @Test func aFailedCaptureShowsTheToolsOwnMessage() async throws {
        let harness = try Harness(tool: Tool.fails)
        harness.model.start()

        harness.model.capture(.area)
        try await harness.waitUntilIdle()

        #expect(harness.model.notice == .problem("Capture failed. The system capture tool reported: could not create image from display"))
        #expect(harness.windowVisible)
    }

    @Test func aSecondCaptureRequestIsIgnoredWhileOneRuns() async throws {
        let harness = try Harness(tool: Tool.waits)
        harness.model.start()

        harness.model.capture(.area)
        try await harness.waitUntil { harness.toolRan }
        harness.model.capture(.recording)
        #expect(harness.windowEvents == ["hide"], "the second request must not touch the window")

        harness.model.cancelCapture()
        try await harness.waitUntilIdle()
        #expect(!harness.model.isCapturing)
        #expect(harness.model.notice == .nothingSaved)
    }

    /// Quick is the default; a Quick recording is handed to the shrink step
    /// and only the small file is kept.
    @Test func aQuickRecordingIsShrunkAndOnlyTheSmallFileIsFiled() async throws {
        let harness = try Harness(tool: Tool.recordsUntilInterrupted)
        harness.model.start()
        #expect(harness.model.recordingPreset == .quick)
        let shrunk = Counter()
        let original = harness.model.shrink
        harness.model.shrink = { source in shrunk.add(); return try await original(source) }

        harness.model.capture(.recording)
        try await harness.waitUntil { harness.toolRan }
        harness.model.stopRecording()
        try await harness.waitUntilIdle()

        #expect(shrunk.count == 1)
        #expect(harness.model.items.count == 1, "the full-size movie must not be filed beside the small one")
        #expect(harness.model.items.first?.kind == .video)
        #expect(harness.model.notice == nil)
    }

    /// Codex, 2026-11-09: while the shrunk copy is being written the UI still
    /// said "Recording", so a second Stop (or Stop, Save and Quit) cancelled
    /// the export and filed the full-size movie. Stop and Cancel now do
    /// nothing in that phase, and the phase is visible.
    @Test func stopAndCancelDoNothingWhileTheRecordingIsBeingSaved() async throws {
        let harness = try Harness(tool: Tool.recordsUntilInterrupted)
        harness.model.start()
        let gate = Gate()
        let completed = Counter()
        let original = harness.model.shrink
        harness.model.shrink = { source in
            await gate.wait()
            try Task.checkCancellation()
            let small = try await original(source)
            completed.add()
            return small
        }

        harness.model.capture(.recording)
        try await harness.waitUntil { harness.toolRan }
        harness.model.stopRecording()
        try await harness.waitUntil { harness.model.isSavingRecording }
        #expect(harness.model.activeCapture == .recording, "still busy: the window stays out of it")

        harness.model.stopRecording()
        harness.model.cancelCapture()
        gate.open()
        try await harness.waitUntilIdle()

        #expect(!harness.model.isSavingRecording)
        #expect(harness.model.items.count == 1)
        #expect(completed.count == 1, "the export ran to the end: neither Stop nor Cancel reached it")
        #expect(harness.model.notice == nil)
    }

    /// The window is not pulled forward after a capture: a notification says
    /// it was saved. The window returns only if it was open before.
    @Test func aCaptureNotifiesAndLeavesAClosedWindowClosed() async throws {
        let harness = try Harness(tool: Tool.writesPNG, windowVisible: false)
        harness.model.start()
        let notified = Notified()
        harness.model.notify = { item, _ in notified.record(item); return true }

        harness.model.capture(.area)
        try await harness.waitUntilIdle()
        try await harness.waitUntil { !notified.items.isEmpty }

        #expect(notified.items.count == 1)
        #expect(notified.items.first?.kind == .image)
        #expect(notified.items.first?.id == harness.model.selection)
        #expect(!harness.windowVisible, "a closed window stays closed; the notification did the telling")
    }

    /// Codex, 2026-11-09: with the window closed and notifications not
    /// allowed, a capture gave no signal at all.
    @Test func whenNoNotificationCanBeShownTheWindowIsShownInstead() async throws {
        let harness = try Harness(tool: Tool.writesPNG, windowVisible: false)
        harness.model.start()
        harness.model.notify = { _, _ in false }
        harness.model.capture(.area)
        try await harness.waitUntilIdle()
        try await harness.waitUntil { harness.windowVisible }
        #expect(harness.windowVisible)
    }

    /// Codex, 2026-11-09: a failed shrink set a problem notice that stayed
    /// behind a closed window while the notification said "saved".
    @Test func aProblemAfterACaptureBringsTheWindowForward() async throws {
        let harness = try Harness(tool: Tool.recordsUntilInterrupted, windowVisible: false)
        harness.model.start()
        harness.model.shrink = { _ in throw MovieShrinker.Failure.exportFailed("no encoder") }
        harness.model.notify = { _, _ in Issue.record("a problem is shown in the window, not hidden behind a notification"); return true }
        harness.model.capture(.recording)
        try await harness.waitUntil { harness.toolRan }
        harness.model.stopRecording()
        try await harness.waitUntilIdle()
        #expect(harness.windowVisible)
        guard case .problem? = harness.model.notice else { Issue.record("expected the shrink problem"); return }
    }

    @Test func aCaptureBringsBackAWindowThatWasOpen() async throws {
        let harness = try Harness(tool: Tool.writesPNG, windowVisible: true)
        harness.model.start()
        harness.model.capture(.area)
        #expect(!harness.windowVisible)
        try await harness.waitUntilIdle()
        #expect(harness.windowVisible)
    }

    @Test func anAppRecordingUsesTheWindowRecorderAndIsFiledLikeAnyOther() async throws {
        let harness = try Harness(tool: Tool.fails)
        harness.model.start()

        harness.model.record(.app)
        try await harness.waitUntil { harness.appRecorder.started == 1 }
        #expect(harness.model.activeCapture == .recording)
        #expect(!harness.toolRan, "the system tool plays no part in an app recording")
        harness.model.stopRecording()
        try await harness.waitUntilIdle()

        #expect(harness.model.items.count == 1)
        #expect(harness.model.items.first?.kind == .video)
        #expect(harness.model.recordingTarget == .app, "the shortcut repeats the last choice")
        #expect(harness.model.notice == nil)
    }

    /// Codex, 2026-11-09: Stop in the instant after Record, before the
    /// recorder had the request, was lost and the recording went ahead.
    @Test func stopBeforeAnAppRecordingHasStartedCancelsIt() async throws {
        let harness = try Harness(tool: Tool.fails)
        harness.model.start()
        harness.model.record(.app)
        harness.model.stopRecording()
        try await harness.waitUntilIdle()
        #expect(harness.appRecorder.started == 0, "nothing was recorded")
        #expect(harness.model.items.isEmpty)
    }

    @Test func cancellingAnAppRecordingKeepsNothing() async throws {
        let harness = try Harness(tool: Tool.fails)
        harness.model.start()
        harness.model.record(.app)
        try await harness.waitUntil { harness.appRecorder.started == 1 }
        harness.model.cancelCapture()
        try await harness.waitUntilIdle()
        #expect(harness.model.items.isEmpty)
        #expect(harness.model.notice == .nothingSaved)
    }

    @Test func theCountdownRunsBeforeTheRecorderAndCancelStopsIt() async throws {
        let harness = try Harness(tool: Tool.recordsUntilInterrupted)
        harness.model.start()
        harness.model.countsDown = true

        harness.model.capture(.recording)
        try await harness.waitUntil { harness.model.countdown != nil }
        #expect(harness.model.countdown == AppModel.countdownSeconds)
        #expect(!harness.toolRan, "nothing records during the count")
        harness.model.stopRecording() // Stop during the count means: do not start.
        try await harness.waitUntilIdle()

        #expect(!harness.toolRan)
        #expect(harness.model.countdown == nil)
        #expect(harness.model.items.isEmpty)
    }

    @Test func theCountdownEndsAndTheRecordingStarts() async throws {
        let harness = try Harness(tool: Tool.recordsUntilInterrupted)
        harness.model.start()
        harness.model.countsDown = true
        harness.model.capture(.recording)
        try await harness.waitUntil { harness.toolRan }
        #expect(harness.model.countdown == nil)
        harness.model.stopRecording()
        try await harness.waitUntilIdle()
        #expect(harness.model.items.count == 1)
    }

    @Test func anAppRecordingCountsDownAfterThePick() async throws {
        let harness = try Harness(tool: Tool.fails)
        harness.model.start()
        harness.model.countsDown = true
        harness.model.record(.app)
        try await harness.waitUntil { harness.appRecorder.countedDown }
        try await harness.waitUntil { harness.appRecorder.started == 1 }
        harness.model.stopRecording()
        try await harness.waitUntilIdle()
        #expect(harness.model.items.count == 1)
    }

    @Test func theTargetAndCountdownAreRememberedBetweenLaunches() throws {
        let suite = "QuickShotTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let first = AppModel(screenAccess: ScreenAccess(isGranted: { false }, request: {}), defaults: defaults)
        #expect(first.recordingTarget == .screen && first.countsDown == true, "defaults: the screen, with a countdown")
        first.recordingTarget = .area
        first.countsDown = false
        let second = AppModel(screenAccess: ScreenAccess(isGranted: { false }, request: {}), defaults: defaults)
        #expect(second.recordingTarget == .area && second.countsDown == false)
        defaults.removePersistentDomain(forName: suite)
    }

    @Test func aScreenshotFlashesAndGoesToTheClipboardARecordingDoesNotFlash() async throws {
        let harness = try Harness(tool: Tool.writesPNG)
        harness.model.start()
        #expect(harness.model.copiesToClipboard && harness.model.fidelity == .lower, "defaults: copy on, lower fidelity")

        harness.model.capture(.area)
        try await harness.waitUntilIdle()
        #expect(harness.flashes == 1)
        #expect(harness.flashRects == [nil], "no mouse was seen in a test, so the area is unknown and every screen is framed")
        #expect(harness.copied.count == 1)
        #expect(harness.copied.first?.id == harness.model.selection)
        #expect(harness.model.copiedItem == harness.model.selection, "the card says Copied")

        let recorder = try Harness(tool: Tool.recordsUntilInterrupted)
        recorder.model.start()
        recorder.model.capture(.recording)
        try await recorder.waitUntil { recorder.toolRan }
        recorder.model.stopRecording()
        try await recorder.waitUntilIdle()
        #expect(recorder.flashes == 0, "a recording ends with Stop, not a flash")
        #expect(recorder.copied.count == 1)
    }

    @Test func copyingToTheClipboardCanBeTurnedOff() async throws {
        let harness = try Harness(tool: Tool.writesPNG)
        harness.model.start()
        harness.model.copiesToClipboard = false
        harness.model.capture(.area)
        try await harness.waitUntilIdle()
        #expect(harness.copied.isEmpty)
        #expect(harness.model.items.count == 1)
    }

    @Test func lowerFidelityShrinksAScreenshotAndHighKeepsIt() async throws {
        let lower = try Harness(tool: Tool.writesPNG)
        lower.model.start()
        let shrunk = Counter()
        lower.model.shrinkImage = { source in
            shrunk.add()
            let small = source.deletingPathExtension().appendingPathExtension("1x").appendingPathExtension("png")
            try FileManager.default.copyItem(at: source, to: small)
            return small
        }
        lower.model.capture(.area)
        try await lower.waitUntilIdle()
        #expect(shrunk.count == 1)
        #expect(lower.model.items.count == 1, "only the small copy is filed")

        let high = try Harness(tool: Tool.writesPNG)
        high.model.start()
        high.model.fidelity = .high
        high.model.shrinkImage = { _ in Issue.record("high fidelity must not shrink"); throw ImageShrinker.Failure.notAnImage }
        high.model.capture(.area)
        try await high.waitUntilIdle()
        #expect(high.model.items.count == 1)
    }

    /// The 1x copy and the re-encode run off the capture task. A cancel in
    /// that moment used to be lost, and the screenshot was saved anyway.
    @Test func cancellingWhileAScreenshotIsBeingPreparedSavesNothing() async throws {
        let harness = try Harness(tool: Tool.writesPNG)
        harness.model.start()
        let entered = Counter()
        let release = DispatchSemaphore(value: 0)
        harness.model.shrinkImage = { source in
            entered.add()
            release.wait()
            let small = source.deletingPathExtension().appendingPathExtension("1x").appendingPathExtension("png")
            try FileManager.default.copyItem(at: source, to: small)
            return small
        }
        harness.model.capture(.area)
        try await harness.waitUntil { entered.count == 1 }
        #expect(harness.model.activeCapture == .area, "still cancellable while preparing")

        harness.model.cancelCapture()
        release.signal()
        try await harness.waitUntilIdle()

        #expect(harness.model.items.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: harness.captures.url.path).isEmpty)
        #expect(harness.copied.isEmpty, "nothing goes to the clipboard")
        #expect(harness.flashes == 0)
        #expect(harness.model.notice == .nothingSaved)
        let left = (FileManager.default.enumerator(at: harness.scratch.url, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { $0.pathExtension == "png" }
        #expect(left.isEmpty, "the prepared file is deleted from scratch")
    }

    @Test func fidelityAndClipboardChoicesAreRemembered() throws {
        let suite = "QuickShotTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let first = AppModel(screenAccess: ScreenAccess(isGranted: { false }, request: {}), defaults: defaults)
        first.fidelity = .high
        first.copiesToClipboard = false
        let second = AppModel(screenAccess: ScreenAccess(isGranted: { false }, request: {}), defaults: defaults)
        #expect(second.fidelity == .high && second.copiesToClipboard == false)
        defaults.removePersistentDomain(forName: suite)
    }

    /// The shrink step may hand back the recording itself (already small):
    /// that file must then be filed, not deleted.
    @Test func aRecordingThatNeedsNoShrinkIsFiledNotDeleted() async throws {
        let harness = try Harness(tool: Tool.recordsUntilInterrupted)
        harness.model.start()
        harness.model.shrink = { $0 }
        harness.model.capture(.recording)
        try await harness.waitUntil { harness.toolRan }
        harness.model.stopRecording()
        try await harness.waitUntilIdle()
        #expect(harness.model.items.count == 1)
        #expect(harness.model.notice == nil)
    }

    @Test func aDemoRecordingIsKeptAsRecorded() async throws {
        let harness = try Harness(tool: Tool.recordsUntilInterrupted)
        harness.model.start()
        harness.model.recordingPreset = .demo
        harness.model.shrink = { _ in Issue.record("a Demo recording must not be shrunk"); throw CocoaError(.fileNoSuchFile) }

        harness.model.capture(.recording)
        try await harness.waitUntil { harness.toolRan }
        harness.model.stopRecording()
        try await harness.waitUntilIdle()

        #expect(harness.model.items.count == 1)
        #expect(harness.model.notice == nil)
    }

    /// A failed shrink loses nothing: the recording is filed as made and the
    /// person is told why it is large.
    @Test func aFailedShrinkKeepsTheFullSizeRecordingAndSaysSo() async throws {
        let harness = try Harness(tool: Tool.recordsUntilInterrupted)
        harness.model.start()
        harness.model.shrink = { _ in throw MovieShrinker.Failure.exportFailed("no encoder") }

        harness.model.capture(.recording)
        try await harness.waitUntil { harness.toolRan }
        harness.model.stopRecording()
        try await harness.waitUntilIdle()

        #expect(harness.model.items.count == 1)
        #expect(harness.model.items.first?.kind == .video)
        guard case .problem(let text, _)? = harness.model.notice else { Issue.record("expected a notice"); return }
        #expect(text.contains("Kept the full-size recording") && text.contains("no encoder"))
    }

    @Test func theRecordingPresetIsRememberedBetweenLaunches() throws {
        let suite = "QuickShotTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let first = AppModel(screenAccess: ScreenAccess(isGranted: { false }, request: {}), defaults: defaults)
        #expect(first.recordingPreset == .quick)
        first.recordingPreset = .demo
        let second = AppModel(screenAccess: ScreenAccess(isGranted: { false }, request: {}), defaults: defaults)
        #expect(second.recordingPreset == .demo)
        defaults.removePersistentDomain(forName: suite)
    }

    /// The window leaves the screen first, and only then does the tool run,
    /// so QuickShot is not in its own full-screen picture.
    @Test func aFullScreenCaptureHidesTheWindowBeforeTheToolRuns() async throws {
        let harness = try Harness(tool: Tool.writesPNG)
        harness.model.start()
        let started = ContinuousClock.now

        harness.model.capture(.fullScreen)
        #expect(harness.model.activeCapture == .fullScreen)
        #expect(!harness.windowVisible)
        #expect(!harness.toolRan, "the tool must wait for the window to go")
        try await harness.waitUntil { harness.toolRan }
        #expect(ContinuousClock.now - started >= AppModel.fullScreenDelay)
        try await harness.waitUntilIdle()

        #expect(harness.model.items.count == 1)
        #expect(harness.model.items.first?.kind == .image)
        #expect(harness.windowVisible)
    }

    @Test func stoppingARecordingFilesTheMovieAndSelectsIt() async throws {
        let harness = try Harness(tool: Tool.recordsUntilInterrupted)
        harness.model.start()

        harness.model.capture(.recording)
        try await harness.waitUntil { harness.toolRan }
        #expect(harness.model.activeCapture == .recording)
        #expect(!harness.windowVisible, "the window must stay out of the recording")

        harness.model.stopRecording()
        try await harness.waitUntilIdle()

        let item = try #require(harness.model.items.first)
        #expect(item.kind == .video)
        #expect(item.url.lastPathComponent.hasPrefix("Recording "))
        #expect(harness.model.selection == item.id)
        #expect(harness.model.notice == nil)
        #expect(harness.windowVisible)
    }

    /// Stop pressed in the same instant as Record (a double press of the
    /// shortcut, or quitting at once): the request must not be lost.
    @Test func stoppingBeforeTheRecorderHasStartedLeavesNothingRunning() async throws {
        let harness = try Harness(tool: Tool.recordsUntilInterrupted)
        harness.model.start()

        harness.model.capture(.recording)
        harness.model.stopRecording()
        try await harness.waitUntilIdle()
        try await Task.sleep(for: .milliseconds(300))

        #expect(harness.model.activeCapture == nil, "the recording kept going after Stop")
        #expect(!harness.toolRan, "the recorder was started after it had been stopped")
        #expect(harness.model.items.isEmpty)
    }

    /// The record shortcut is one key for both: start, then stop.
    @Test func toggleRecordingStartsThenStops() async throws {
        let harness = try Harness(tool: Tool.recordsUntilInterrupted)
        harness.model.start()

        harness.model.toggleRecording()
        try await harness.waitUntil { harness.toolRan }
        #expect(harness.model.activeCapture == .recording)

        harness.model.toggleRecording()
        try await harness.waitUntilIdle()
        #expect(harness.model.items.map(\.kind) == [.video])
    }

    @Test func stopRecordingDoesNothingWhileAScreenshotIsBeingChosen() async throws {
        let harness = try Harness(tool: Tool.recordsUntilInterrupted)
        harness.model.start()
        harness.model.capture(.area)
        try await harness.waitUntil { harness.toolRan }

        harness.model.stopRecording()
        try await Task.sleep(for: .milliseconds(300))
        #expect(harness.model.activeCapture == .area, "the screenshot picker must not be interrupted by Stop Recording")

        harness.model.cancelCapture()
        try await harness.waitUntilIdle()
        #expect(harness.model.items.isEmpty)
    }

    /// Quitting waits on this: the result of the cancelled capture is filed
    /// before the waiting action runs.
    @Test func whenIdleRunsAfterTheCancelledCaptureHasBeenFiled() async throws {
        let harness = try Harness(tool: Tool.writesMovieWhenTerminated)
        harness.model.start()
        harness.model.capture(.recording)
        try await harness.waitUntil { harness.toolRan }

        var itemsSeenByWaiter: [String]?
        harness.model.whenIdle { itemsSeenByWaiter = harness.model.items.map(\.kind.rawValue) }
        #expect(itemsSeenByWaiter == nil, "must not run while the capture is still going")

        harness.model.cancelCapture()
        try await harness.waitUntil { itemsSeenByWaiter != nil }

        #expect(itemsSeenByWaiter == ["video"], "the movie written on the way out must already be filed")
        #expect(!harness.model.isCapturing)
    }

    @Test func whenIdleRunsImmediatelyIfNothingIsCapturing() throws {
        let harness = try Harness(tool: Tool.writesPNG)
        harness.model.start()
        var ran = false
        harness.model.whenIdle { ran = true }
        #expect(ran)
    }

    @Test func aDeletedCapturesFolderIsCreatedAgainAndStillWatched() async throws {
        let harness = try Harness(tool: Tool.writesPNG)
        harness.model.start()
        try FileManager.default.removeItem(at: harness.captures.url)

        harness.model.reload()

        #expect(FileManager.default.fileExists(atPath: harness.captures.url.path))
        #expect(harness.model.notice == nil)
        try writeRealPNG(to: harness.captures.url.appendingPathComponent("after.png"), hue: 0.5)
        try await harness.waitUntil { !harness.model.items.isEmpty }
        #expect(harness.model.items.map(\.name) == ["after"], "the re-created folder must be watched")
    }

    @Test func anUnreadableCapturesFolderIsReportedNotShownAsEmpty() throws {
        let harness = try Harness(tool: Tool.writesPNG)
        harness.model.start()
        // Replace the folder with a plain file so it can be neither read nor re-created.
        try FileManager.default.removeItem(at: harness.captures.url)
        try Data("x".utf8).write(to: harness.captures.url)
        defer { try? FileManager.default.removeItem(at: harness.captures.url) }

        harness.model.reload()

        guard case .problem(let message, _)? = harness.model.notice else {
            Issue.record("expected a problem notice, got \(String(describing: harness.model.notice))")
            return
        }
        #expect(message.contains(harness.captures.url.path))
        #expect(harness.model.items.isEmpty)
    }

    /// Cancel pressed in the same instant as the capture request: the tool
    /// must never start.
    @Test func cancellingImmediatelyAfterRequestingNeverStartsTheTool() async throws {
        let harness = try Harness(tool: Tool.waits)
        harness.model.start()

        harness.model.capture(.area)
        harness.model.cancelCapture()
        try await harness.waitUntilIdle()
        try await Task.sleep(for: .milliseconds(300))

        #expect(!harness.toolRan, "the picker was opened after it had been cancelled")
        #expect(!harness.model.isCapturing)
        #expect(harness.model.notice == .nothingSaved)
    }

    /// The folder is moved away and a new one appears at the same path: the
    /// model must watch the new one.
    @Test func aReplacedCapturesFolderIsWatchedAgain() async throws {
        let harness = try Harness(tool: Tool.writesPNG)
        harness.model.start()
        let original = harness.captures.url
        let aside = original.deletingLastPathComponent().appendingPathComponent("aside-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: aside) }

        try FileManager.default.moveItem(at: original, to: aside)
        try FileManager.default.createDirectory(at: original, withIntermediateDirectories: true)
        try await Task.sleep(for: .milliseconds(800)) // let the folder-gone event arrive

        try writeRealPNG(to: original.appendingPathComponent("in-new-folder.png"), hue: 0.2)
        try await harness.waitUntil { !harness.model.items.isEmpty }

        #expect(harness.model.items.map(\.name) == ["in-new-folder"])
    }

    @Test func aFileAddedInFinderAppearsWithoutACapture() async throws {
        let harness = try Harness(tool: Tool.writesPNG)
        harness.model.start()
        #expect(harness.model.items.isEmpty)

        try writeRealPNG(to: harness.captures.url.appendingPathComponent("dropped.png"), hue: 0.6)
        try await harness.waitUntil { !harness.model.items.isEmpty }

        #expect(harness.model.items.map(\.name) == ["dropped"])
    }

    @Test func trashingRemovesTheItemAndClearsTheSelection() async throws {
        let harness = try Harness(tool: Tool.writesPNG)
        try writeRealPNG(to: harness.captures.url.appendingPathComponent("one.png"), hue: 0.1)
        harness.model.start()
        let item = try #require(harness.model.items.first)
        harness.model.selection = item.id

        harness.model.trash(item)

        #expect(harness.model.items.isEmpty)
        #expect(harness.model.selection == nil)
        #expect(harness.model.selectedItem == nil)
        #expect(!FileManager.default.fileExists(atPath: item.url.path))
    }
}

@MainActor
@Suite struct CaptureActionsTests {
    @Test func copyPutsTheFileAndTheImageDataOnTheClipboard() throws {
        let folder = try TempFolder()
        let url = folder.url.appendingPathComponent("shot.png")
        try writeRealPNG(to: url, hue: 0.3)
        let item = CaptureItem(url: url, kind: .image, created: Date(), byteCount: 1)
        // A private pasteboard, so the test never touches the real clipboard.
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("quickshot-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }

        #expect(CaptureActions.copy(item, to: pasteboard))

        #expect(pasteboard.string(forType: .fileURL) == url.absoluteString)
        let png = try #require(pasteboard.data(forType: .png))
        #expect(png == (try Data(contentsOf: url)))
        #expect(NSImage(data: png)?.size == NSSize(width: 640, height: 400))
    }

    /// The file was removed in Finder before the list refreshed.
    @Test func copyingAMissingFileFailsAndLeavesTheClipboardAlone() throws {
        let folder = try TempFolder()
        let gone = folder.url.appendingPathComponent("gone.png")
        let item = CaptureItem(url: gone, kind: .image, created: Date(), byteCount: 1)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("quickshot-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("what was there before", forType: .string)

        #expect(!CaptureActions.copy(item, to: pasteboard))

        #expect(pasteboard.string(forType: .string) == "what was there before")
        #expect(pasteboard.string(forType: .fileURL) == nil)
    }

    @Test func copyingARecordingPutsOnlyTheFileOnTheClipboard() throws {
        let folder = try TempFolder()
        let url = try folder.write(Fixture.mov, named: "clip.mov")
        let item = CaptureItem(url: url, kind: .video, created: Date(), byteCount: 1)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("quickshot-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }

        #expect(CaptureActions.copy(item, to: pasteboard))

        #expect(pasteboard.string(forType: .fileURL) == url.absoluteString)
        #expect(pasteboard.data(forType: .png) == nil)
        #expect(pasteboard.data(forType: .tiff) == nil)
    }
}

/// A thread-safe tally for closures that run off the main actor.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func add() { lock.withLock { value += 1 } }
    var count: Int { lock.withLock { value } }
}

/// Holds an async step open until the test opens it.
final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func open() {
        let pending = lock.withLock { opened = true; let w = waiters; waiters = []; return w }
        pending.forEach { $0.resume() }
    }
    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumeNow = lock.withLock { opened ? true : { waiters.append(continuation); return false }() }
            if resumeNow { continuation.resume() }
        }
    }
}

@MainActor
final class Notified {
    private(set) var items: [CaptureItem] = []
    func record(_ item: CaptureItem) { items.append(item) }
}

@MainActor
@Suite struct SelectionTrackerTests {
    @Test func aDragGivesTheRectangleBetweenPressAndRelease() {
        let rect = SelectionTracker.rect(from: NSPoint(x: 300, y: 500), to: NSPoint(x: 100, y: 200))
        #expect(rect == NSRect(x: 100, y: 200, width: 200, height: 300))
    }

    @Test func nothingSeenMeansNoArea() {
        #expect(SelectionTracker().selection() == nil)
    }

    /// The pointer is sampled, so the release can be a few points off; the
    /// image's own size fixes the frame, anchored where the drag began.
    @Test func anImageSizeMakesTheFrameExactFromTheDragsStartCorner() {
        let size = NSSize(width: 200, height: 100)
        let start = NSPoint(x: 500, y: 400)
        // Up and right: the start is the bottom-left corner.
        #expect(SelectionTracker(pressed: start, released: NSPoint(x: 697, y: 503)).selection(imageSize: size)
                == NSRect(x: 500, y: 400, width: 200, height: 100))
        // Down and left: the start is the top-right corner.
        #expect(SelectionTracker(pressed: start, released: NSPoint(x: 303, y: 297)).selection(imageSize: size)
                == NSRect(x: 300, y: 300, width: 200, height: 100))
        // Down and right: the start is the top-left corner.
        #expect(SelectionTracker(pressed: start, released: NSPoint(x: 703, y: 297)).selection(imageSize: size)
                == NSRect(x: 500, y: 300, width: 200, height: 100))
        // Up and left: the start is the bottom-right corner.
        #expect(SelectionTracker(pressed: start, released: NSPoint(x: 297, y: 503)).selection(imageSize: size)
                == NSRect(x: 300, y: 400, width: 200, height: 100))
        // Without a size the sampled corners are all there is.
        #expect(SelectionTracker(pressed: start, released: NSPoint(x: 697, y: 503)).selection()
                == NSRect(x: 500, y: 400, width: 197, height: 103))
    }

    @Test func aRetinaImageIsMeasuredInPoints() throws {
        let folder = try TempFolder()
        let file = folder.url.appendingPathComponent("capture.png")
        try ImageShrinkerTestsSupport.makePNG(at: file, width: 800, height: 600, dpi: 144)
        #expect(AppModel.pointSize(of: file) == NSSize(width: 400, height: 300))
        try ImageShrinkerTestsSupport.makePNG(at: file, width: 800, height: 600, dpi: 72)
        #expect(AppModel.pointSize(of: file) == NSSize(width: 800, height: 600))
    }
}

enum ImageShrinkerTestsSupport {
    static func makePNG(at url: URL, width: Int, height: Int, dpi: Double) throws {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        let writer = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
        try #require(CGImageDestinationFinalize(writer))
    }
}
