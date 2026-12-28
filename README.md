# BatonBar

**Hand off tasks between AI coding agents, review changes, and stay in control.**

BatonBar is a lightweight native macOS menu-bar / notch companion app (written in Swift & AppKit) for developers who coordinate multiple AI coding assistants (**Claude Code**, **Codex**, and **Antigravity**) side by side.

> **Beta status:** BatonBar is distributed as source code only while Apple Developer ID notarization for prebuilt `.dmg` releases is pending.

## Key Features
- **Live Agent Monitor:** Tracks active turns, background tasks, and open chat sessions across Claude, Codex, and Antigravity.
- **Human-in-the-Loop Approvals:** Review tool requests directly from the top bar; requests truncated past 20,000 characters disable one-click approval so you always inspect the full command in the host AI app.
- **Controlled Ticket Handoff & Project Groups:** Pair one chat per AI into a project group (`du-an: <project>`), queue handoffs when a target session is busy, and use best-effort at-most-once delivery (records each ticket before sending and flags uncertain deliveries for manual verification instead of auto-retrying).
- **Local Checkpoints (Rewind):** Per-turn file snapshots using `clonefile` on APFS so you can inspect diffs and roll back recent edits (see *Rewind Limitations* below; not a replacement for Git or regular backups).
- **Utilities:** Quick window switcher, clipboard history, scratchpad notes, keep-awake toggle, media/brightness HUD, and optional media/render helpers.

## Requirements

### Build Requirements
- **macOS 14.0+** on **Apple Silicon** (`arm64`)
- **Xcode Command Line Tools** (`xcode-select --install`) — full Xcode is **not** required
- Zero third-party Swift or Python packages required to compile.

### Optional Runtime Tools
All external binaries are optional and looked up at fixed Homebrew paths under `/opt/homebrew/bin/` (`Sources/App/Tools.swift`):
- **`yt-dlp`** (`/opt/homebrew/bin/yt-dlp`) — used for downloading media from URLs. If missing, URL download actions are unavailable.
- **`ffmpeg` & `ffprobe`** (`/opt/homebrew/bin/ffmpeg`, `/opt/homebrew/bin/ffprobe`) — used for HEVC video compression and stream/codec inspection. If missing, video compression and media probing are unavailable.
- **DaVinci Resolve `fusionscript.so`** (`Resources/render_watch.py`) — optional Resolve scripting bridge used to display live render progress. If DaVinci Resolve is not installed or scripting is unavailable, render tracking is simply inactive.

### Permissions (Granted Manually by You)
- **Accessibility:** Required for pasting into host apps, window switching, global hotkeys, and media HUD. Open **System Settings → Privacy & Security → Accessibility** and enable `Notchy.app` (and re-enable it after ad-hoc rebuilds if macOS resets the grant).
- **Automation / App Hooks:** You explicitly enable hooks or the optional Antigravity sidecar (`sidecar/notchy-gui-phieu`); BatonBar never auto-approves permissions or auto-sends tickets on its own.

## Build from Source
```bash
./build.sh
```
The compiled app bundle is written to `build/Notchy.app`. If no local signing certificate named `"Notchy Local Signing"` exists on your Mac, `build.sh` falls back to ad-hoc signing (`codesign -s -`). Because macOS does not always prompt automatically on first launch for ad-hoc signed builds, open **System Settings → Privacy & Security → Accessibility** and enable `Notchy.app` manually if Accessibility features do not work.

## Run the Isolated Test Suite
```bash
./thu-nghiem/chay.sh
```
The test harness builds a debug copy into a temporary directory under `/private/tmp/`, uses isolated `CFFIXED_USER_HOME` and bundle identifiers, and runs 62 automated tests covering Claude, Codex, and the Antigravity sidecar without touching live app settings or clipboards.

## Known Limitations
- **macOS Apple Silicon only:** Not tested on Intel Macs or macOS < 14.
- **No self-contained `.dmg` yet:** Build locally from source with `./build.sh`.
- **No silent auto-send or automatic paste fallback:** Every handoff requires an explicit user click. If direct delivery is **refused or fails before sending**, the ticket stays open so you can retry or use **Paste** manually. If delivery status is **uncertain** (for example, the target app did not confirm receipt in time or its internal format changed), BatonBar locks direct send and does **not** auto-retry or auto-paste — check the target session first before manually pasting to avoid duplicate messages. **Paste** never presses `Enter` automatically.
- **Rewind limitations:**
  - Snapshots copy individual regular files via `clonefile` (`CLONE_NOFOLLOW`, symlinks are not followed) on the same **APFS** volume.
  - Skipped directories: `.git`, `node_modules`, `.venv`, `build`, `.build`, `__pycache__`.
  - Limits: up to **20,000 files**, skips file contents over **50 MB** or dataless cloud files, requires at least **5 GB** free disk space, and retains snapshots for up to **7 days**.
  - Snapshotting or restoring can fail on non-APFS / cross-volume paths (`EXDEV` / `ENOTSUP`), low disk space, permission errors, timeouts, or concurrent edits during atomic swap (`renamex_np`).
  - **Diff view vs. restore:** In-app diff preview only reads regular files up to **2 MB** (and not dataless), whereas restore covers snapshotted files up to 50 MB (newly added files are moved to Trash). Always keep independent Git commits or backups.
- **Internal identifiers:** Some source files and scripts retain internal `Notchy` identifiers for backwards compatibility with existing macOS Accessibility grants during transition.

## Contributing & Reporting Issues
- Open an issue with your macOS version, steps to reproduce, and relevant logs (never include personal API keys, tokens, or private transcripts).
- Pull requests should keep changes minimal and pass `./thu-nghiem/chay.sh` (`62 / 62, 0 failures`).

## License
Licensed under the [MIT License](LICENSE). All source code and the app icon (`Resources/Notchy.icns`) are original to this project and rely only on built-in macOS frameworks and the Python standard library.
