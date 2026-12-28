# BatonBar

**Hand off tasks between AI coding agents, review changes, and stay in control.**

BatonBar is a lightweight native macOS menu-bar / notch companion app (written in Swift & AppKit) for developers who coordinate multiple AI coding assistants (**Claude Code**, **Codex**, and **Antigravity**) side by side.

> **Beta & UI language notice:** BatonBar is currently distributed as **source code only** — prebuilt `.dmg` releases are **not notarized yet**. Builds without a local signing certificate use ad-hoc signing (`codesign -s -`), so macOS may require re-granting Accessibility permission after rebuilds. The in-app user interface is currently in **Vietnamese** (an English UI localization is planned separately).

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
External CLI tools looked up at fixed Homebrew paths under `/opt/homebrew/bin/` (`Sources/App/Tools.swift`):
- **`yt-dlp`** (`/opt/homebrew/bin/yt-dlp`) — used for downloading media from URLs. If missing, URL download actions are unavailable.
- **`ffmpeg` & `ffprobe`** (`/opt/homebrew/bin/ffmpeg`, `/opt/homebrew/bin/ffprobe`) — used for HEVC video compression and stream/codec inspection. If missing, video compression and media probing are unavailable.

Optional DaVinci Resolve integration:
- **DaVinci Resolve `fusionscript.so`** — located inside the running DaVinci Resolve application bundle at `Contents/Libraries/Fusion/fusionscript.so` and loaded via Resolve's bundled Python by `Resources/render_watch.py` (`Sources/App/Helpers.swift`) to display live render progress. If DaVinci Resolve is not installed or scripting is unavailable, render tracking is simply inactive.

### Permissions (Granted Manually by You)
- **Accessibility:** Required for pasting into host apps, window switching, global hotkeys, and media HUD. Open **System Settings → Privacy & Security → Accessibility** and enable `BatonBar.app` (and re-enable it after ad-hoc rebuilds if macOS resets the grant).
- **Automation / App Hooks:** You explicitly enable hooks or the optional Antigravity sidecar (`sidecar/batonbar-gui-phieu`); BatonBar never auto-approves permissions or auto-sends tickets on its own.

## Quick Start

Because the in-app UI is currently in Vietnamese, Vietnamese button and menu labels are shown below alongside English explanations.

### 1. Clone, Build, Install, and Launch
```bash
git clone https://github.com/saltnist/batonbar.git
cd batonbar
./build.sh
cp -R build/BatonBar.app /Applications/
open /Applications/BatonBar.app
```
`./build.sh` compiles `build/BatonBar.app` (bundle identifier `io.github.saltnist.batonbar`). If no local signing certificate named `"BatonBar Local Signing"` exists in your keychain, `build.sh` falls back to ad-hoc signing (`codesign -s -`).

### 2. Grant Accessibility Permission
Because macOS does not always show an automatic prompt on first launch for ad-hoc signed builds:
1. Open **System Settings → Privacy & Security → Accessibility**.
2. Click `+` (or toggle the entry if already listed) and enable `/Applications/BatonBar.app`.

### 3. Connect Host AI Hooks
1. Open the BatonBar panel from the top notch / menu bar and click the gear icon **`Cài đặt`** (*Settings*).
2. Click **`Nối`** (*Connect*) next to each AI you use (**Claude Code**, **Antigravity**, **Codex (ChatGPT)**). A green dot indicates the hook is connected.
3. **Codex trust step:** After connecting Codex, the row shows an orange dot with **`Codex: chờ bạn tin cậy`** (*Codex: waiting for you to trust*) — this is normal and not an error. Open **ChatGPT → Settings → Hooks** and trust the `batonbar-hook` entries. Until you trust them, Codex ignores the hooks; once trusted, Codex records trust status in `~/.codex/config.toml` and the dot turns green.

### 4. Optional: Install, Enable, and Verify the Antigravity Sidecar
Only needed if you want to use **`Gửi luôn`** (*Send now*) directly into an Antigravity session (without the sidecar, you can still use **`Dán`** / *Paste*).
1. Copy the sidecar definition into Antigravity's sidecars folder and make the script executable:
   ```bash
   mkdir -p ~/.gemini/config/sidecars
   cp -R sidecar/batonbar-gui-phieu ~/.gemini/config/sidecars/batonbar-gui-phieu
   chmod +x ~/.gemini/config/sidecars/batonbar-gui-phieu/gui-phieu.sh
   ```
2. Open Antigravity and enable the sidecar named **`BatonBar: gửi phiếu`** (*BatonBar: send ticket*).
3. Verify the sidecar is running and listening on its named pipe:
   ```bash
   [ -p ~/.gemini/antigravity/sidecar_data/batonbar-gui-phieu/data/hop-thu ] && echo "Sidecar pipe ready"
   pgrep -fl "batonbar-gui-phieu/gui-phieu.sh"
   ```

### 5. First Ticket Handoff Example
1. **Create the ticket folder first** (on a fresh macOS account it does not exist yet):
   ```bash
   mkdir -p "$HOME/Claude/trao-doi"
   ```
   The source AI needs write access to `$HOME/Claude/trao-doi` to create the ticket file, and the receiving AI needs read access to read it. If an AI app prompts for folder access, verify the exact path (`$HOME/Claude/trao-doi`) and grant only the access needed.
2. **Open the cloned `batonbar` folder in the receiving AI session** (for example, Codex) and ask the source AI (for example, Claude Code) to write a harmless read-only ticket (include `"phiếu"` or `"phieu"` so the hook injects the ticket format instructions; see *AI Prompt Context Injection* below):
   > *"Viết phiếu cho Codex mở `README.md` trong thư mục `batonbar` vừa clone và tóm tắt 3 tính năng chính, không sửa file."*
3. **Expected ticket file:** The source AI creates a new Markdown file under `~/Claude/trao-doi/`, for example `~/Claude/trao-doi/2026-01-15-0930-summarize-readme.md`:
   ```markdown
   ---
   tu: Claude
   gui: Codex
   viec: Read README.md and summarize three key features
   du-an: batonbar-test
   ---

   ## Task
   Open `README.md` in the cloned `batonbar` folder and summarize three key features in plain language. Do not edit any files.

   ## Verification
   Reply with a short summary of three features from `README.md` and confirm no files were modified.
   ```
   *(Omit `du-an:` if you are not using a project group; when you pair sessions into a project group, `du-an:` must match the project group name configured in BatonBar, case-insensitively. If a ticket omits `du-an:` or the name does not match, **`Dán`** pastes into whichever chat window is currently open in the target app instead of blocking a mismatched session. Ticket filenames must end in `.md`, be at most 200 UTF-8 bytes, not start with `.` or a space, and contain only letters including Vietnamese, digits, regular spaces, `.`, `_`, or `-`; files with other characters such as quotes are ignored and never modified or deleted.)*
4. **Pick the right target session:** BatonBar detects the new ticket (after 2 seconds) and shows it in the toast and in the **`Tổng quan`** (*Overview*) tab with the matched target session line `Claude gửi Codex · vào “<session name>”` (or `Claude gửi Codex · batonbar-test · vào “<session name>”` when grouped).
5. **Deliver the ticket:**
   - Click **`Gửi luôn`** (*Send now*) to send the handoff message directly into the matched session without pressing Enter.
   - Or click **`Dán`** (*Paste*) — or **`Đưa sang Codex`** (*Hand off to Codex*) when direct send is unavailable — to focus the target app and paste `Xem phiếu này của Claude: "~/Claude/trao-doi/2026-01-15-0930-summarize-readme.md"`. Always check the target chat window and press `Enter` yourself.
6. **Confirm receipt and ticket dismissal:**
   - With **`Gửi luôn`**, BatonBar watches the target session log (and `ket-qua.txt` for Antigravity) and dismisses the ticket automatically once delivery is confirmed. Confirm the receiving AI replies with the 3-feature summary from `README.md`. If receipt cannot be confirmed in time, BatonBar shows **`Chưa rõ Codex đã nhận`** (*Uncertain whether Codex received it*) in orange and disables direct resend so you can check the chat manually first.
   - With **`Dán`** or **`Đưa sang Codex`**, BatonBar hides the ticket as soon as pasting starts — **before** you press `Enter` (though certain conditions such as switching chats or a clipboard change can reopen the ticket). Because hiding happens before submission, the ticket disappearing does **not** confirm the AI received it; verify the target chat window, press `Enter`, and confirm the receiving AI replies with the 3-feature summary.
   - When you **paste the handoff line manually** yourself, `batonbar-hook` auto-dismisses the pending ticket only after the submitted prompt in the matching target AI app contains the expected handoff format.

## Run the Isolated Test Suite
```bash
./thu-nghiem/chay.sh
```
The test harness builds a debug copy into a temporary directory under `/private/tmp/`, uses isolated `CFFIXED_USER_HOME` and bundle identifiers, and runs 78 automated tests covering Claude, Codex, the Antigravity sidecar, ticket filename validation, release-build hardening, manual-paste ticket dismissal, and data-directory consistency without touching live app settings or clipboards.

## Privacy & Data Access

BatonBar is a local-first app designed around explicit user control, with no telemetry or cloud backend of its own:

- **Host AI config files modified (only when you enable/disable hooks in BatonBar Settings):**
  - `~/.claude/settings.json`
  - `~/.gemini/config/hooks.json` (under the `"batonbar"` key)
  - `~/.codex/hooks.json`
  - If a config file already exists before BatonBar first adds its hook, BatonBar saves a snapshot alongside it with the `.batonbar-backup` suffix; if the config file did not exist yet when hooks were enabled, no `.batonbar-backup` file is created. Disconnecting hooks from BatonBar Settings removes only BatonBar's hook entries and preserves unrelated settings.
- **AI Prompt Context Injection (not ticket sending):**
  - When hooks are enabled and your prompt contains `"phiếu"` or `"phieu"` (case- and diacritic-insensitive), `batonbar-hook` returns a short instruction block to the host AI's prompt context (`additionalContext` for Claude Code / Codex; `injectSteps` for Antigravity).
  - The injected instructions describe the ticket folder path (`~/Claude/trao-doi`), the Markdown filename and frontmatter format (`tu`, `gui`, `viec`, plus `du-an` if the session belongs to a project group), handling rules (do not edit another AI's ticket, treat incoming tickets as proposals to verify independently, only edit files when the user asks, and follow `LUAT-CHUNG.md` if present), and remind the AI that **the user** transfers tickets via BatonBar rather than the AI sending them itself.
  - Injecting these instructions into prompt context is **separate from sending a ticket** — it does not create or send a ticket on its own. (If Rewind is configured for watched folders, BatonBar may still create a separate Rewind checkpoint during the same turn.)
  - Note: the English word `"ticket"` alone does **not** currently trigger this convention injection (only `"phiếu"` / `"phieu"`).
- **Keep Awake (`Giữ máy thức`) & Power Management:**
  - When you toggle **`Giữ máy thức`** (*Keep awake*) on in **`Cài đặt`** (*Settings*), in addition to standard IOKit power assertions, BatonBar may run `sudo -n /usr/bin/pmset -a disablesleep 1` to prevent sleep across all power sources (`-a`), including when the lid is closed.
  - Because `-n` (non-interactive) is used, this command **never prompts for a password** and fails silently if no matching sudo permission already exists on the machine. BatonBar does not ask you to relax `sudo` rules and we do not recommend modifying `sudoers` for this feature.
  - BatonBar attempts to restore normal sleep (`sudo -n /usr/bin/pmset -a disablesleep 0`) when you turn **`Giữ máy thức`** off, when you quit BatonBar, and on next launch if the previous run exited unexpectedly (and retries periodically if `SleepDisabled` remains set). Because restoration depends on system permissions and other apps, BatonBar cannot guarantee that `disablesleep` is always restored to `0`.
- **Host AI data inspected (read-only):**
  - **Claude:** `~/.claude/sessions/<pid>.json`, `~/.claude/projects/`, and `~/Library/Application Support/Claude/claude-code-sessions/`.
  - **Codex:** `~/.codex/config.toml` (to check whether hooks are trusted), `~/.codex/session_index.jsonl`, `~/.codex/.codex-global-state.sqlite` (opened read-only), `~/.codex/state_5.sqlite` (opened read-only to locate each thread's session log), `~/.codex/queue_1.sqlite` (opened read-only to check queued items), and the Codex session log file (`rollout_path`) to confirm ticket delivery.
  - **Antigravity:** `~/.gemini/antigravity/conversation_summaries.db` (opened read-only), `~/.gemini/antigravity/annotations/*.pbtxt`, and `~/.gemini/antigravity/brain/<session-id>/.system_generated/logs/transcript.jsonl` (read-only, to confirm ticket delivery and detect new user input).
  - *Compatibility note:* Reading these internal local files depends on each host AI app's undocumented storage layout and may stop working when Claude, Codex, or Antigravity update.
- **Optional Antigravity sidecar IPC (read & write):**
  - Under `~/.gemini/antigravity/sidecar_data/batonbar-gui-phieu/data/`, BatonBar **reads** `ket-qua.txt` for delivery status and **writes** the target session ID and ticket filename to the named pipe `hop-thu` when you explicitly trigger a handoff.
- **Local data stored by BatonBar & retention:**
  - `~/Library/Application Support/BatonBar/`: helper binaries (`batonbar-hook`, `batonbar-ctl`), Unix socket (`hook.sock`), Claude waiter sockets (`cho/`), and Rewind APFS snapshots. Completed Rewind snapshots are pruned after **7 days**, and may also be pruned **before 7 days** once the estimated total size of snapshotted file versions that differ from the current files on disk exceeds **1,000,000,000 bytes**; the newest completed snapshot per watched folder is exempt from the size cap, but still subject to the 7-day age limit.
  - `UserDefaults` (`io.github.saltnist.batonbar`): app preferences, project groups, pinned tray folders, watched Rewind folder paths, and ticket ledgers (`ticketsSent`, `ticketsDone`, pruned against tickets still present in `~/Claude/trao-doi/`).
  - **Clipboard history (opt-in, off by default):** held **in memory only** and cleared when BatonBar quits. Skips password-manager / concealed pasteboard types (`org.nspasteboard.ConcealedType`, `TransientType`, `AutoGeneratedType`, `com.agilebits.onepassword`).
  - **Scratchpad notes:** plain Markdown file at `~/Ghi chú nhanh.md` (override with `BATONBAR_NOTES`), kept until you edit or delete it.
  - **Ticket folder:** `~/Claude/trao-doi/` — BatonBar reads Markdown tickets newer than 7 days whose filenames match the allowed pattern (`.md`, ≤ 200 UTF-8 bytes, letters including Vietnamese, digits, regular spaces, `.`, `_`, `-`, not starting with `.` or a space). Files with invalid names are ignored (not shown, sent, pasted, renamed, or deleted), and BatonBar never modifies or deletes your ticket files.
- **Local processing vs. network activity:** BatonBar processes state locally on your Mac and does not implement telemetry or an upload client, but it is **not** strictly offline:
  - **Direct thumbnail fetch by BatonBar:** When you open the format chooser for a video/audio URL, BatonBar fetches the preview thumbnail directly via SwiftUI `AsyncImage` from the `thumbnail` URL returned in the media metadata.
  - **Optional `yt-dlp` CLI:** Probing or downloading a media URL invokes `yt-dlp`, which connects to the target site.
  - **Host AI apps:** When you hand off a ticket to Claude, Codex, or Antigravity, the host AI app may send prompts, file paths, or read file contents to its own backend service.
  - **Cloud-synced folders:** If you copy or move files into a cloud-synced folder, third-party sync providers such as iCloud Drive or Google Drive may upload those files in the background (BatonBar only queries upload status via macOS and does not upload files itself).

## Uninstall

To remove BatonBar cleanly, follow this order:

1. **Disconnect hooks inside BatonBar Settings before quitting the app:** open **`Cài đặt`** (*Settings*) and click **`Ngắt`** (*Disconnect*) for Claude Code, Antigravity, and Codex. This removes only BatonBar's entries and preserves any other settings you added later.
   - *Manual recovery only (if you cannot disconnect in-app):* Do **not** blindly overwrite your current config with `.batonbar-backup`, as that can erase settings added after hooks were first enabled (and no `.batonbar-backup` exists if the config file did not exist when you first connected). Instead, back up your current config first, diff it against `.batonbar-backup` (if present), and merge only the entries you need.
2. **Disable Launch at Login (if enabled):** in **`Cài đặt`** (*Settings*), toggle **`Tự mở khi đăng nhập`** (*Launch at login*) to **`Tắt`** (*Off*), or remove BatonBar from **System Settings → General → Login Items**.
3. **Stop and remove the optional Antigravity sidecar (if installed):**
   - Disable/stop **`BatonBar: gửi phiếu`** inside Antigravity.
   - Remove the sidecar definition and runtime data directories:
     ```bash
     rm -rf ~/.gemini/config/sidecars/batonbar-gui-phieu \
            ~/.gemini/antigravity/sidecar_data/batonbar-gui-phieu
     ```
4. **Quit BatonBar:** click **`Thoát BatonBar`** (*Quit BatonBar*) in **`Cài đặt`**.
5. **Delete the app and BatonBar-owned local data:**
   ```bash
   rm -rf /Applications/BatonBar.app ~/Library/Application\ Support/BatonBar
   defaults delete io.github.saltnist.batonbar
   ```
   *(If `defaults delete` prints `Domain 'io.github.saltnist.batonbar' not found`, that is normal and means no preferences domain remains.)*
6. **Revoke Accessibility permission:** remove `BatonBar.app` from **System Settings → Privacy & Security → Accessibility**.

**What is permanently deleted vs. preserved:**
- Deleting `~/Library/Application Support/BatonBar` **permanently removes all Rewind checkpoints**, helper binaries, and sockets.
- Running `defaults delete io.github.saltnist.batonbar` removes project groups, preferences, and ticket ledgers.
- **Remaining backup files (`.batonbar-backup`):** any `.batonbar-backup` files created alongside `~/.claude/settings.json`, `~/.gemini/config/hooks.json`, or `~/.codex/hooks.json` are kept for safety. After confirming your active AI configs work without BatonBar hooks, you may delete those `.batonbar-backup` files manually (never copy them back blindly over newer configs).
- **Remaining user files (`~/Ghi chú nhanh.md` and `~/Claude/trao-doi/`):** these are **not** deleted automatically. Only remove them manually if you are sure no other app or workflow (such as a separate personal companion install) shares them.

## Known Limitations
- **macOS Apple Silicon only:** Not tested on Intel Macs or macOS < 14.
- **Vietnamese UI:** Interface labels and messages are currently in Vietnamese.
- **No self-contained `.dmg` yet (not notarized):** Build locally from source with `./build.sh`. Ad-hoc builds (`codesign -s -`) may require re-granting Accessibility permission after rebuilds.
- **Single instance per macOS user account:** Do not run two companion instances simultaneously on the same account, as both monitor global hotkeys and the shared ticket/notes paths.
- **No silent auto-send or automatic paste fallback:** Every handoff requires an explicit user click. If direct delivery is **refused or fails before sending**, the ticket stays open so you can retry or use **Paste** manually. If delivery status is **uncertain** (for example, the target app did not confirm receipt in time or its internal format changed), BatonBar locks direct send and does **not** auto-retry or auto-paste — check the target session first before manually pasting to avoid duplicate messages. **Paste** never presses `Enter` automatically.
- **Rewind limitations:**
  - Snapshots copy individual regular files via `clonefile` (`CLONE_NOFOLLOW`, symlinks are not followed) on the same **APFS** volume.
  - Skipped directories: `.git`, `node_modules`, `.venv`, `build`, `.build`, `__pycache__`.
  - Limits: up to **20,000 files**, skips file contents over **50 MB** or dataless cloud files, requires at least **5 GB** free disk space.
  - Retention & pruning: completed snapshots are retained for up to **7 days**, and may be pruned **before 7 days** when the estimated total size of snapshotted file versions that differ from the current files on disk exceeds **1,000,000,000 bytes**. The newest completed snapshot per watched folder is exempt from the size cap, but still subject to the 7-day age limit.
  - Snapshotting or restoring can fail on non-APFS / cross-volume paths (`EXDEV` / `ENOTSUP`), low disk space, permission errors, timeouts, or concurrent edits during atomic swap (`renamex_np`).
  - **Diff view vs. restore:** In-app diff preview only reads regular files up to **2 MB** (and not dataless), whereas restore covers snapshotted files up to 50 MB (newly added files are moved to Trash). Always keep independent Git commits or backups.

## Contributing & Reporting Issues
- Open an issue with your macOS version, steps to reproduce, and relevant logs (never include personal API keys, tokens, or private transcripts).
- For security vulnerabilities, please follow [SECURITY.md](SECURITY.md) instead of opening a public issue.
- Pull requests should keep changes minimal and pass `./thu-nghiem/chay.sh` (`70 / 70, 0 failures`).

## License
Licensed under the [MIT License](LICENSE). All source code and the app icon (`Resources/BatonBar.icns`) are original to this project and rely only on built-in macOS frameworks and the Python standard library.
