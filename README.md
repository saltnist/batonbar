# BatonBar

**Hand off tasks between AI coding agents, review changes, and stay in control.**

BatonBar is a lightweight native macOS menu-bar / notch companion app (written in Swift & AppKit) for developers who coordinate multiple AI coding assistants (**Claude Code**, **Codex**, and **Antigravity**) side by side.

> **Beta status:** BatonBar is distributed as source code only while Apple Developer ID notarization for prebuilt `.dmg` releases is pending.

## Key Features
- **Live Agent Monitor:** Tracks active turns, background tasks, and open chat sessions across Claude, Codex, and Antigravity.
- **Human-in-the-Loop Approvals:** Review tool requests directly from the top bar; requests truncated past 20,000 characters disable one-click approval so you always inspect the full command in the host AI app.
- **Controlled Ticket Handoff & Project Groups:** Pair one chat per AI into a project group (`du-an: <project>`), queue handoffs when a target session is busy, and use best-effort at-most-once delivery (records each ticket before sending and flags uncertain deliveries for manual verification instead of auto-retrying).
- **Local Checkpoints (Rewind):** Snapshot workspace changes per turn on APFS volumes so you can inspect diffs and roll back safely.
- **Utilities:** Quick window switcher, clipboard history, scratchpad notes, keep-awake toggle, and media/brightness HUD.

## Requirements
- **macOS 14.0+** on **Apple Silicon** (`arm64`)
- **Xcode Command Line Tools** (`xcode-select --install`) — full Xcode is **not** required
- **Permissions (granted manually by you in System Settings):**
  - *Accessibility* — required for pasting into host apps and global hotkeys / media HUD.
  - *Automation / App Hooks* — you explicitly enable hooks or the optional Antigravity sidecar (`sidecar/notchy-gui-phieu`); BatonBar never auto-approves permissions or auto-sends tickets on its own.

## Build from Source
```bash
./build.sh
```
The compiled app bundle is written to `build/Notchy.app`. If no local signing certificate named `"Notchy Local Signing"` exists on your Mac, `build.sh` falls back to ad-hoc signing (`codesign -s -`), so macOS will prompt you to grant Accessibility permission on first launch.

## Run the Isolated Test Suite
```bash
./thu-nghiem/chay.sh
```
The test harness builds a debug copy into a temporary directory under `/private/tmp/`, uses isolated `CFFIXED_USER_HOME` and bundle identifiers, and runs 62 automated tests covering Claude, Codex, and the Antigravity sidecar without touching live app settings or clipboards.

## Known Limitations
- **macOS Apple Silicon only:** Not tested on Intel Macs or macOS < 14.
- **No self-contained `.dmg` yet:** Build locally from source with `./build.sh`.
- **No silent auto-send:** Every handoff requires an explicit user click. When direct delivery is unavailable, refused, or an AI app changes its internal SQLite or hook format, BatonBar fails safe and falls back to clipboard copy/paste (it never presses Enter automatically).
- **Internal identifiers:** Some source files and scripts retain internal `Notchy` identifiers for backwards compatibility with existing macOS Accessibility grants during transition.

## Contributing & Reporting Issues
- Open an issue with your macOS version, steps to reproduce, and relevant logs (never include personal API keys, tokens, or private transcripts).
- Pull requests should keep changes minimal and pass `./thu-nghiem/chay.sh` (`62 / 62, 0 failures`).

## License
Licensed under the [MIT License](LICENSE). All source code and the app icon (`Resources/Notchy.icns`) are original to this project and rely only on built-in macOS frameworks and the Python standard library.
