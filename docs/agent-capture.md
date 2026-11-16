# Quickshot agent capture

Use the `quickshot-cli` executable for one-shot screenshots. It starts no daemon,
HTTP server, clipboard monitor, or GUI session. No MCP server is required.
The agent host runs the command as a process and parses its JSON reply.

## Build and locate

```sh
swift build --product quickshot-cli
CLI="$(swift build --show-bin-path)/quickshot-cli"
"$CLI" status
```

`scripts/build-app.sh` also bundles and signs the CLI at
`build/QuickShot.app/Contents/Helpers/quickshot-cli`. After an owner-approved app
installation it is at `/Applications/QuickShot.app/Contents/Helpers/quickshot-cli`.
Building does not replace the running app or install a global command.
Use a stable signing identity via `QUICKSHOT_CODESIGN_IDENTITY` for release builds;
an ad-hoc build's permission identity can change on rebuild.

## Agent instructions

1. Run `quickshot-cli status`. If `screenRecording` is `denied`, report the block.
   Do not retry capture, request permission automatically, or silently use
   another app's credentials. The person grants Screen & System Audio Recording
   to the process macOS identifies in System Settings > Privacy & Security.
   A GUI grant does not establish that a terminal-launched CLI has permission.
2. Run `quickshot-cli windows --pid PID` for the app the person authorized. If its
   PID is not known, `quickshot-cli windows` lists onscreen windows. Read the returned
   app, title, PID, window ID and bounds. Do not choose the first window blindly.
3. Capture that exact window with the returned PID and ID:

   ```sh
   quickshot-cli capture --window WINDOW_ID --pid PID --output /absolute/new.png
   ```

   For a user-authorized region, use:

   ```sh
   quickshot-cli capture --region X,Y,WIDTH,HEIGHT --output /absolute/new.png
   ```

   Coordinates are global screen points, with negative origins permitted for
   other displays. A region captures visible content, including overlapping
   windows. Window mode captures the selected window without its shadow.
4. Require exit code 0 and `ok: true`. Read the file at `result.path` and inspect
   its actual pixels. A valid PNG receipt is capture evidence, not proof that the
   UI is correct. `visualVerification` remains `not_performed` in the receipt.
5. For a build check, record the app revision, window size and screenshot path.
   Check the changed UI at normal and constrained widths. A capture of the old
   installed app cannot verify a source-only candidate.

All commands emit one JSON object with `schemaVersion: 1` to stdout. Failures
emit `ok: false` and `error.code`/`error.message`. Exit codes: 0 success, 2 invalid
arguments, 3 permission denied, 4 unavailable/mismatched window, 5 capture/file
failure. Status succeeds even when its reported permission is denied.

The output parent directory must exist, the output must be an absolute `.png`
path, and existing files are never overwritten. Window capture checks the
PID/ID pair before and after capture. No clipboard reads/writes, keyboard or
mouse control, recording, permission mutation, or network access are exposed.
Accessibility is not required for these commands; it is still needed for IBR's
native UI interaction and Accessibility-tree checks.

## Implementation references

- [Apple: permission preflight](https://developer.apple.com/documentation/coregraphics/cgpreflightscreencaptureaccess())
- [Apple: window metadata](https://developer.apple.com/documentation/coregraphics/cgwindowlistcopywindowinfo(_:_:))
- [Apple: image decoding](https://developer.apple.com/documentation/imageio/cgimagesourcecreateimageatindex(_:_:_:))
- The host's `/usr/sbin/screencapture` usage documents `-l`, `-R`, `-o`, `-x`, and `-t`.
