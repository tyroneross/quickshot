# QuickShot with IBR

Use **Control Option S** to select an area or press Space to pick a window. **Control Option F** captures every screen. **Control Option R** repeats the last recording mode. The installed app starts at sign-in. Captures stay on the Mac that made them.

The local `quickshot` command saves a new PNG to `~/Pictures/QuickShot`. Use `--output FILE.png` to keep test evidence elsewhere. It prints a JSON receipt with the pixel source, path and dimensions. A successful capture still needs visual review.

## Capture without a desktop

The Mac must be awake and able to run the target. A locked session can render a web page, an app-owned view or a running simulator. The output covers that surface only. It excludes macOS menus, other windows and physical display processing.

| Target | Command |
|---|---|
| Running website | `quickshot web http://localhost:3000 --viewport 1440x900` |
| Local HTML | `quickshot web ./index.html --viewport 3440x1440` |
| Mobile browser | `quickshot web ./index.html --viewport mobile --wait-for main` |
| Part of a page | `quickshot web ./index.html --selector main` |
| Entire scrolling page | `quickshot web ./index.html --full-page` |
| Live Rune or WebKit adapter | `quickshot app rune "$BRIDGE"` or `quickshot app webkit "$BRIDGE"` |
| AppKit or SwiftUI test export | `quickshot preview frame.png reference.png --size 800x280` |
| Booted Apple simulator | `quickshot simulator "$UDID"` |

Web capture uses IBR and a local headless Chrome session. A custom width and height set a desktop viewport at 1×. Use `mobile` to emulate a 390×844 viewport at 3×. The PNG measures 1170×2532 pixels. Use a ready selector to avoid capturing a loading state. A new session may need its own sign-in.

For a cooperating app, start its test adapter and pass its private directory. IBR requests two frames and checks that their decoded pixels match. See [IBR app sessions](https://github.com/tyroneross/interface-built-right/blob/52b08e963fe442cd2e3ba1a73c6ee357aa7a806d/docs/native-session-cli-reference.md#app-owned-headless-sessions).

For a macOS test target, include [QuickShotPreview.swift](../scripts/QuickShotPreview.swift). From the main actor, set the view's bounds and call `try QuickShotPreview.export(view, to: privateDirectory, scale: 2)`. The helper accepts an NSView, including an NSHostingView wrapping SwiftUI. Use an empty private directory. For a 400×140 point view, pass the two exported files to `quickshot preview` with `--size 800x280`. Check the rendered content. Repeated renders can share the same defect, and GPU or video layers may require an app-specific renderer.

## Capture a visible Mac window

Run `quickshot status`, then `quickshot windows --pid PID`. Check the title and bounds before running `quickshot window PID WINDOW_ID`. QuickShot captures that window. IBR compares it with a separate ScreenCaptureKit frame. If the frame changes, wait for the app to settle before a fresh capture.

Screen Recording permission depends on the launching process. If denied, review **System Settings → Privacy & Security → Screen & System Audio Recording** on that Mac. A locked desktop cannot stand in for an app export. See the [upstream CLI guide](agent-capture.md) for region capture, library, copy and MCP.

## Installation layout and checks

The app contains the upstream CLI. The local wrapper lives in `~/.local/bin/quickshot` and loads `~/.local/share/quickshot/quickshot.cjs`. Its sibling `ibr` link resolves to the local IBR source with its dependencies. The sibling `ibr-ax-extract` helper is built from the same revision under `src/native/swift/ibr-ax-extract`. The login agent at `~/Library/LaunchAgents/ai.rosslabs.quickshot.plist` opens the app once per graphical login. It does not run a screenshot service.

Run `node --test scripts/test-capture.cjs` from this repository to test the installed command, including synthetic app bridges. Run `swift test` for the app and its bundled CLI. Recheck both Mac installations after a QuickShot or IBR update.
