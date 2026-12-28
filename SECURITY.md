# Security Policy

## Supported Versions

BatonBar is currently in **Beta** (source-only distribution). Security fixes are applied to the latest commit on the `main` branch.

| Version | Supported |
|---|---|
| `main` (latest Beta) | Yes |
| Older commits | No |

## Reporting a Vulnerability

Please **do not** report security vulnerabilities through public GitHub issues.

Instead, use **GitHub Private Vulnerability Reporting** on this repository:
- Open a private report at: `https://github.com/saltnist/batonbar/security/advisories/new`

Include:
- A clear description of the issue and its potential impact.
- Minimal reproduction steps (and macOS version / host AI app version if relevant).
- Never include real API keys, tokens, private transcripts, or personal data in your report.

## Security Model & Scope

BatonBar runs locally on macOS as a user-space app and relies on explicit user grants (Accessibility, host AI hooks, and the optional Antigravity sidecar). Security-relevant areas include:
- Hook installation/uninstallation and config file handling (`Resources/hooks.py`).
- Unix socket message handling and approval gating (`Sources/Hook/`, `Sources/App/Server.swift`, `Sources/App/Model.swift`).
- Antigravity sidecar input validation (`sidecar/batonbar-gui-phieu/gui-phieu.sh`).
- Atomic file operations and Rewind restore safety (`Sources/App/Rewind.swift`, `Sources/App/Transfer.swift`).
