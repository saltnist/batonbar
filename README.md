# BatonBar

**Hand off tasks between AI coding agents, review changes, and stay in control.**

BatonBar is a lightweight native macOS menu-bar / notch companion app (written in Swift & AppKit) for developers who coordinate multiple AI coding assistants (**Claude Code**, **Codex**, and **Antigravity**) side by side.

> **Beta & UI language notice:** BatonBar is currently distributed as **source code only** while Apple Developer ID notarization for prebuilt `.dmg` releases is pending. The in-app user interface is currently in **Vietnamese** (an English UI localization is planned separately).

## Key Features
- **Live Agent Monitor:** Tracks active turns, background tasks, and open chat sessions across Claude, Codex, and Antigravity.
- **Human-in-the-Loop Approvals:** Review tool requests directly from the top bar; requests truncated past 20,000 characters disable one-click approval so you always inspect the full command in the host AI app.
- **Controlled Ticket Handoff & Project Groups:** Pair one chat per AI into a project group (`du-an: <project>`), queue handoffs when a target session is busy, auto-dismiss pending tickets when you manually paste a handoff line into the target AI app, and use best-effort at-most-once delivery (records each ticket before sending and flags uncertain deliveries for manual verification instead of auto-retrying).
- **Local Checkpoints (Rewind):** Per-turn file snapshots using `clonefile` on APFS so you can inspect diffs and roll back recent edits (see *Rewind Limitations* below; not a replacement for Git or regular backups).
- **Utilities:** Quick window switcher, opt-in in-memory clipboard history, Markdown scratchpad notes, keep-awake toggle, media/brightness HUD, and optional media/render helpers.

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
- **Accessibility:** Required for pasting into host apps, window switching, global hotkeys, and media HUD. Open **System Settings → Privacy & Security → Accessibility** and enable `BatonBar.app` (and re-enable it after ad-hoc rebuilds if macOS resets the grant).
- **Automation / App Hooks:** You explicitly enable hooks or the optional Antigravity sidecar (`sidecar/batonbar-gui-phieu`); BatonBar never auto-approves permissions or auto-sends tickets on its own.

## Build from Source
```bash
./build.sh
```
The compiled app bundle is written to `build/BatonBar.app` (bundle identifier `io.github.saltnist.batonbar`). If no local signing certificate named `"BatonBar Local Signing"` exists on your Mac, `build.sh` falls back to ad-hoc signing (`codesign -s -`). Because macOS does not always prompt automatically on first launch for ad-hoc signed builds, open **System Settings → Privacy & Security → Accessibility** and enable `BatonBar.app` manually if Accessibility features do not work.

## Run the Isolated Test Suite
```bash
./thu-nghiem/chay.sh
```
The test harness builds a debug copy into a temporary directory under `/private/tmp/`, uses isolated `CFFIXED_USER_HOME` and bundle identifiers, and runs 70 automated tests covering Claude, Codex, the Antigravity sidecar, manual-paste ticket dismissal, and data-directory consistency without touching live app settings or clipboards.

## Privacy & Data Access

BatonBar is a local-only app designed around explicit user control:

- **Host AI config files modified (only when you enable/disable hooks in BatonBar Settings):**
  - `~/.claude/settings.json`
  - `~/.gemini/config/hooks.json` (under the `"batonbar"` key)
  - `~/.codex/hooks.json`
  - Before the first modification, BatonBar saves a clean backup alongside each file with the `.batonbar-backup` suffix and preserves all unrelated entries.
- **Host AI data inspected (read-only):**
  - **Claude:** `~/.claude/sessions/<pid>.json`, `~/.claude/projects/`, and `~/Library/Application Support/Claude/claude-code-sessions/`.
  - **Codex:** `~/.codex/config.toml` (to check whether hooks are trusted), `~/.codex/session_index.jsonl`, and `~/.codex/.codex-global-state.sqlite` (opened read-only).
  - **Antigravity:** `~/.gemini/antigravity/conversation_summaries.db` (opened read-only), `~/.gemini/antigravity/annotations/*.pbtxt`, and the optional sidecar data directory under `~/.gemini/antigravity/sidecar_data/batonbar-gui-phieu/data/`.
  - *Compatibility note:* Reading these internal local files depends on each host AI app's undocumented storage layout and may stop working when Claude, Codex, or Antigravity update.
- **Local data stored by BatonBar & retention:**
  - `~/Library/Application Support/BatonBar/`: helper binaries (`batonbar-hook`, `batonbar-ctl`), Unix socket (`hook.sock`), Claude waiter sockets (`cho/`), and Rewind APFS snapshots (automatically pruned after **7 days**).
  - `UserDefaults` (`io.github.saltnist.batonbar`): app preferences, project groups, pinned tray folders, watched Rewind folder paths, and ticket ledgers (`ticketsSent`, `ticketsDone`, pruned against tickets still present in `~/Claude/trao-doi/`).
  - **Clipboard history (opt-in, off by default):** held **in memory only** and cleared when BatonBar quits. Skips password-manager / concealed pasteboard types (`org.nspasteboard.ConcealedType`, `TransientType`, `AutoGeneratedType`, `com.agilebits.onepassword`).
  - **Scratchpad notes:** plain Markdown file at `~/Ghi chú nhanh.md` (override with `BATONBAR_NOTES`), kept until you edit or delete it.
  - **Ticket folder:** `~/Claude/trao-doi/` — BatonBar reads Markdown tickets newer than 7 days and never modifies or deletes your ticket files.
- **Network usage:** BatonBar itself makes **no** network connections. Network access only occurs if you manually run the optional external `yt-dlp` URL download tool.

## Uninstall

To remove BatonBar cleanly, follow this order:

1. **Disconnect hooks** for Claude Code, Antigravity, and Codex from BatonBar's Settings panel (or restore the `.batonbar-backup` copies of `~/.claude/settings.json`, `~/.gemini/config/hooks.json`, and `~/.codex/hooks.json`).
2. **Stop and remove the optional Antigravity sidecar** (`batonbar-gui-phieu`) if you enabled it.
3. **Quit BatonBar** (`Thoát BatonBar` in Settings).
4. **Delete the app and local data:**
   ```bash
   rm -rf /Applications/BatonBar.app ~/Library/Application\ Support/BatonBar
   defaults delete io.github.saltnist.batonbar
   ```
5. **Revoke Accessibility permission:** remove `BatonBar.app` from **System Settings → Privacy & Security → Accessibility**.

**What is permanently deleted vs. preserved:**
- Deleting `~/Library/Application Support/BatonBar` **permanently removes all Rewind checkpoints**, helper binaries, and sockets.
- Running `defaults delete io.github.saltnist.batonbar` removes project groups, preferences, and ticket ledgers.
- Your Markdown notes (`~/Ghi chú nhanh.md`) and ticket files (`~/Claude/trao-doi/`) are **not** deleted automatically; remove them manually only if you no longer need them.

## Known Limitations
- **macOS Apple Silicon only:** Not tested on Intel Macs or macOS < 14.
- **Vietnamese UI:** Interface labels and messages are currently in Vietnamese.
- **No self-contained `.dmg` yet:** Build locally from source with `./build.sh`.
- **Single instance per macOS user account:** Do not run two companion instances simultaneously on the same account, as both monitor global hotkeys and the shared ticket/notes paths.
- **No silent auto-send or automatic paste fallback:** Every handoff requires an explicit user click. If direct delivery is **refused or fails before sending**, the ticket stays open so you can retry or use **Paste** manually. If delivery status is **uncertain** (for example, the target app did not confirm receipt in time or its internal format changed), BatonBar locks direct send and does **not** auto-retry or auto-paste — check the target session first before manually pasting to avoid duplicate messages. **Paste** never presses `Enter` automatically.
- **Rewind limitations:**
  - Snapshots copy individual regular files via `clonefile` (`CLONE_NOFOLLOW`, symlinks are not followed) on the same **APFS** volume.
  - Skipped directories: `.git`, `node_modules`, `.venv`, `build`, `.build`, `__pycache__`.
  - Limits: up to **20,000 files**, skips file contents over **50 MB** or dataless cloud files, requires at least **5 GB** free disk space, and retains snapshots for up to **7 days**.
  - Snapshotting or restoring can fail on non-APFS / cross-volume paths (`EXDEV` / `ENOTSUP`), low disk space, permission errors, timeouts, or concurrent edits during atomic swap (`renamex_np`).
  - **Diff view vs. restore:** In-app diff preview only reads regular files up to **2 MB** (and not dataless), whereas restore covers snapshotted files up to 50 MB (newly added files are moved to Trash). Always keep independent Git commits or backups.

## Contributing & Reporting Issues
- Open an issue with your macOS version, steps to reproduce, and relevant logs (never include personal API keys, tokens, or private transcripts).
- For security vulnerabilities, please follow [SECURITY.md](SECURITY.md) instead of opening a public issue.
- Pull requests should keep changes minimal and pass `./thu-nghiem/chay.sh` (`70 / 70, 0 failures`).

## License
Licensed under the [MIT License](LICENSE). All source code and the app icon (`Resources/BatonBar.icns`) are original to this project and rely only on built-in macOS frameworks and the Python standard library.
