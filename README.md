# Launcher

A keyboard-first launcher for macOS written in Swift.
No dependencies, no Powerpack. Gruvbox theme, keyboard-first.

## Install

1. Clone this repo anywhere
2. Run `./install.command` (kills the running copy, compiles, signs,
   installs to `~/Applications/Launcher.app`, relaunches)
3. Enable **Launcher** in System Settings → Privacy & Security →
   Accessibility (double-tap Command, window tiling) and Automation →
   Google Chrome (for `bt` tab search)

Requires Xcode Command Line Tools (`swiftc`): `xcode-select --install`.
Signing with a stable Apple Development identity matters: ad-hoc rebuilds
lose Accessibility permission every time.

## Usage

Show / hide: double-tap **⌘ Command** (any key in between cancels), or
**⌃⌥L**. Esc always closes. On open, recent/frequent apps come first.

| Command | What it does |
|---|---|
| type a name | Fuzzy app search, Enter launches |
| `123*456` | Calculator, Enter copies result |
| `tr <text>` | Chinese ⇄ English translation, Enter copies |
| paste a URL | Query params expand; Enter a row to edit that value |
| `bm <kw>` / `bt <kw>` | Chrome bookmarks / tabs, Enter opens/jumps |
| `wi <kw>` | Switch to a window by title |
| `vc <kw>` | VS Code projects |
| `rf <kw>` | Recent files |
| `cb` or ↑ at top | Clipboard history (50, memory only) |
| `pq [n]` | Paste queue: paste last n clipboard items in order with ⌘V |
| `;` / `;;` | Snippets search / new snippet. ⌘N new, ⌘E edit, ⌘⇧⌫ delete (30-day `recovery` inside `;`) |
| ⌃Y / ⌃⇧Y | Snippet panel / capture selection as snippet |
| `j <note>` / `todo <note>` | Quick notes, `j` alone lists, `j clear`, `j trash` |
| `ai <prompt>` | Single-shot AI generation (Gemini), Enter copies |
| `ai` | AI history (last 100), right-side preview, Tab to scroll it, ⌘⇧⌫ delete one, `ai --clear` clears all |
| ⌃⇧E | Explain selected text with AI |
| `cfg` | Settings: API key, model, system prompt (auto-saves) |
| `lo <name>` | Window layout from `layouts.json` (fuzzy app match) |
| `/m h/l/k/j…` | Vim-style window tiling |
| `/h` / `/l` / `/f` | Aliases for `/m h` (left half), `/m l` (right half) and `/m f` (fill available screen) |
| `/h3` / `/c3` / `/l3` | Aliases for `/m h3` (left third), `/m c3` (middle third) and `/m l3` (right third) |
| `po` | Portal window |
| `port <n>` / `port <n> kill` | Show process on a port / kill it (typed `kill` required) |
| `coffee [min\|off]` | Keep awake via `caffeinate`, command shown |
| `quit [app]` | Quit a running app |
| `ss [keyword]` | Open recent sessions from enabled plugins by title or project. Bare `ss` also shows Claude Code status. |
| `ss pre` / `ss p` | Open up to four pinned conversations. Requires a session plugin with preview support. |
| `/help [kw]` | List all commands |

**Slash shortcuts.** Use `/` plus a letter and retain numeric suffixes such as the `3` in `/h3`. Match the entire input so longer commands like `/help` still work. Add the mapping to `commandShortcuts` in `Launcher.swift` so routing and `/help` share the same definition.

**Temporary window aliases.** Keep `/h`, `/l`, `/f`, `/h3`, `/c3` and `/l3` for now. If a future command needs one of these names, remind the user that the alias can be removed or reassigned before changing it. Keep the original `/m` commands available.

Most two-letter commands also work with a slash prefix (`/c`, `/b`, …).

## Session shortcuts

Select a session with the arrow keys. Return opens it, Tab starts a reply in a free slot, and Option+1–4 pins it to a specific slot. Command+P opens the board. In the board, press 1–4 to reply or fill an empty slot. P replaces the selected slot, Delete unpins it, and Esc closes the board.

While replying, Option+1–4 switches conversations, Return submits the draft, Command+Return opens the original chat, and Esc returns to the board. Drafts live in memory. Pins and last-viewed reply revisions are local. Unread reflects new replies observed by Launcher.

To remap session actions, edit `~/Library/Application Support/Launcher/SessionKeys.json` and reopen Launcher’s panel. For example, `{"reply":"ctrl+r","preview":"cmd+p"}` overrides two actions. See `Sessions/SessionCommands.swift` for defaults. Use modifiers in cmd, ctrl, opt, shift order. Duplicate bindings in one context revert to defaults.

## Notes

- Only the highlighted row shows its instruction subtitle; descriptive
  subtitles (paths, URLs) always show.
- After an action, focus returns to the previous app unless a new app
  was opened.
- Local data (`config.json` with API key, `snippets.json`, `notes.json`,
  `ai-history.json`, `layouts.json`) lives in
  `~/Library/Application Support/Launcher`. Older installs with data in
  the repo folder are migrated automatically (copied, never moved).
- Translation uses Google Translate's free endpoint, 250 ms debounce.

## License

MIT
