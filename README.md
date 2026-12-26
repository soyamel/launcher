# Launcher

A tiny Alfred-like launcher for macOS, written in a single Swift file.
No dependencies, no Powerpack.

## Features

- **App search** — fuzzy (subsequence) matching, ranked by match quality
- **Calculator** — type an expression like `123*456`, Enter copies the result
- **Translation** — type `tr` + text for Chinese ⇄ English (auto-detected),
  Enter copies the translation; the source text is shown under the result

## Install (double-click)

1. Clone or download this repo
2. Double-click **`install.command`**
   - If macOS blocks it: right-click → Open, or run
     `xattr -d com.apple.quarantine install.command` once
3. In **System Settings → Privacy & Security → Accessibility**, enable **Launcher**
   (required for the double-tap Command hotkey)

The installer compiles `Launcher.swift`, packages it as
`~/Applications/Launcher.app`, signs it (Apple Development identity if
available, otherwise ad-hoc), adds it to Login Items, and launches it.

Requires Xcode Command Line Tools (`swiftc`): `xcode-select --install`.

## Usage

| Action | How |
|---|---|
| Show / hide | Double-tap **⌘ Command**, or **⌃⌥L** (no permission needed) |
| Search apps | Type the name, e.g. `crm` matches Chrome |
| Calculate | Type `123*456` |
| Translate | Type `tr hello` or `tr 你好` |
| Navigate | ↑ / ↓ |
| Confirm | Enter (opens app / copies result) |
| Close | Esc |

## Notes

- Translation uses Google Translate's free endpoint with a 250 ms debounce
  and an in-memory cache. Expect ~200–400 ms network latency.
- Signing with a stable identity matters: ad-hoc signed rebuilds lose
  their Accessibility permission every time. If you have an Apple
  Development certificate, the installer uses it automatically.
- Starts at login via a Login Item added by the installer.

## License

MIT
