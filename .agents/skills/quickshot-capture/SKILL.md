---
name: quickshot-capture
description: Take an explicitly targeted macOS window or region screenshot with Quickshot's one-shot CLI or its stdio MCP server (quickshot-cli mcp), and put a capture on the clipboard for pasting. Use for agent-requested capture; image inspection and UI correctness checks remain separate.
---

# Quickshot capture

Use the available `quickshot-cli` executable. A packaged copy lives at
`QuickShot.app/Contents/Helpers/quickshot-cli`; a source build is located with
`swift build --show-bin-path` from the Quickshot repository. Build only when
implementation/build work is authorized. Do not install or restart the GUI just
to locate the CLI.

1. Run `quickshot-cli status`. If `result.screenRecording` is `denied`, stop
   capture and report the permission block. The owner grants access to the
   executable or launching app macOS identifies. Another app's grant is not
   evidence of access here. Accessibility is not required for this CLI.
2. Run `quickshot-cli windows --pid PID` for the authorized app (omit the filter
   only when the PID is unknown). Select the intended window from its returned
   title, app, ID, PID and bounds; do not assume the first window is correct.
3. Run `quickshot-cli capture --window ID --pid PID --output /absolute/new.png`.
   For an explicitly requested screen region, use
   `capture --region X,Y,WIDTH,HEIGHT --output /absolute/new.png`; coordinates
   are global display points and the image includes visible overlapping windows.
4. Require exit 0 and `ok: true`. Read and inspect `result.path`. The receipt's
   `visualVerification: not_performed` means decoding succeeded, not that the
   UI passed. Bind verification to the running app revision and viewport.

Use `library` to list saved captures without screen permission. For new captures the output extension selects PNG, JPEG, or TIFF. Add `--fidelity lower` for smaller Retina images or keep the native-pixel default.

To paste a capture into another app, run `copy --path /absolute/capture` with a
path from `library` (only files in the QuickShot folder are accepted). Hosts that
speak MCP can start `quickshot-cli mcp` instead; its tools mirror these commands
(see docs/agent-capture.md).

Replies are JSON with `schemaVersion: 1`. Exit 2 means invalid arguments,
3 permission denied, 4 window unavailable/mismatched, 5 capture/file failure.
The parent output directory must exist. Files are never overwritten. Apart from
`copy`, no clipboard, recording, permission mutation, network, mouse or keyboard actions
are exposed. Use existing UI testing tools when interaction is needed.
