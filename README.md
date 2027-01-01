# Spark

A keyboard-first launcher for macOS written in Swift.
No dependencies, no Powerpack. Twelve built-in color themes.

## Install

1. Clone this repo anywhere
2. Run `./install.command` to build, sign and verify Spark. The installer
   replaces the previous Launcher build with `~/Applications/Spark.app`
   and opens it. Existing settings and plugins stay in
   `~/Library/Application Support/Launcher`.
3. Enable **Spark** in System Settings → Privacy & Security →
   Accessibility (double-tap Command, window tiling) and Automation →
   Google Chrome (for `bt` tab search)

Requires Xcode Command Line Tools (`swiftc`): `xcode-select --install`.
Upgrading a developer-signed copy requires the same signing team.
Ad-hoc builds may require granting Accessibility permission again.

### Compact app icon

The installer copies [AppIcon.icns](AppIcon.icns) directly into Spark. It contains a single 128 × 128 image, so very large previews may look softer. The original PNG stays outside the app.

To update the artwork, edit [icon.svg](icon.svg) and run `swift scripts/PackIcon.swift icon.svg AppIcon.icns`. Keep three flat fills in drawing order (background, lower feather, upper feather). The packer checks the 1 KiB budget before replacing the icon.

## Usage

Double-tap **⌘ Command** to open Spark. While reading an AI answer or
the sidebar in `ss` or `ss p`, double-tap to focus the existing command
bar without changing the query. Double-tap again with the command bar
focused to hide Spark. Other keys between taps cancel the gesture.

Spark switches to an available English keyboard layout for search. When you
close the panel, it restores the original input source if the layout Spark
selected is still active. Both changes use macOS input source IDs directly,
so Control-Space stays available to other apps.

The pinned board, expanded reader, reply editors, project forms and terminal
output ignore double Command. It never starts a reply or changes the layout.
Use **⌃⌥L** to toggle the panel from any mode. In an AI answer, Tab switches
between the answer and the command bar, and Esc closes the panel.

Type a word to search apps. Press **Space** after a command name to enter
that command, even when it takes no arguments. For example, `bt` searches
apps, `bt` + Space lists Chrome tabs, and `bt github` filters those tabs.
Delete the separating space to return to app search. The same rule applies
to system commands and chat plugin aliases. Explicit prefixes such as
`/h`, `/help`, `;` and `t:` work immediately.

| Command | What it does |
|---|---|
| type a name | Fuzzy app search, Enter launches |
| `123*456` | Calculator, Enter copies result |
| `t: <command>` | Run one non-interactive zsh command from your home folder. Esc stops a running command or closes its output. |
| `tr <text>` | Translate text with the configured provider. Return copies the result. |
| `cfg tr` | Choose the translation service, target language and AI translation preferences |
| `gg <keywords>` | Google search in the default browser |
| `ggi <keywords>` or `/ggi <keywords>` | Search Google in a new Chrome Incognito window. Requires Automation access to Chrome. If Incognito is unavailable, Spark cancels the search. |
| paste a URL | Query params expand; Enter a row to edit that value |
| `bm <kw>` / `bt <kw>` | Chrome bookmarks / tabs, Enter opens/jumps |
| `wi <kw>` | Switch to a window by title |
| `vc <kw>` | VS Code projects |
| `rf <kw>` | Recent files |
| `cb` + Space or ↑ at top | Clipboard history (50, memory only) |
| `pq [n]` | Paste queue: paste last n clipboard items in order with ⌘V |
| `;` / `;;` | Snippets search / new snippet. ⌘N new, ⌘E edit, ⌘⇧⌫ delete (30-day `recovery` inside `;`) |
| ⌃Y / ⌃⇧Y | Snippet panel / capture selection as snippet |
| `j <note>` / `todo <note>` | Quick notes, `j` + Space lists, `j clear`, `j trash` |
| `ai <prompt>` | Generate with Gemini API (default), Codex CLI or Claude Code CLI. Return copies the answer |
| `ai` + Space | AI history (last 100), right-side preview, Tab to scroll it, ⌘⇧⌫ delete one, `ai --clear` clears all |
| ⌃⇧E | Explain selected text with AI |
| `cfg` + Space | Press Return to open settings for AI, translation, apps, layouts, plugins, and themes. |
| `cfg theme` | Press Return to open the Theme tab directly. Choose a theme from the dropdown or use ↑ and ↓. Changes apply immediately and save automatically. |
| `lo <name>` | Window layout from `layouts.json` (fuzzy app match) |
| `cfg lo` | Create, preview and edit window layouts in Settings → Layouts |
| `/m h/l/k/j…` | Vim-style window tiling |
| `chr /l` or `chr /m l` | Tile Google Chrome on the right half of the current desktop. Other app searches also accept the tiling shortcuts below. |
| `/h` / `/l` / `/f` | Aliases for `/m h` (left half), `/m l` (right half) and `/m f` (fill available screen) |
| `/h3` / `/c3` / `/l3` | Aliases for `/m h3` (left third), `/m c3` (middle third) and `/m l3` (right third) |
| `po` + Space | Portal window |
| `port <n>` / `port <n> kill` | Show process on a port / kill it (typed `kill` required) |
| `coffee [min\|off]` | Keep awake via `caffeinate`, command shown |
| `hide [app]` | Hide an app’s windows (⌘H) and keep it running. Select the app in normal search to show it again. |
| `quit [app]` | Quit a running app |
| `restart [app]` | Quit and reopen a running app. Type `restart` + Space for the list, or filter by name with `restart Safari`. |
| `reboot` + Space | Restart the Mac through Finder. This replaces the previous system-wide `restart` command. |
| `ss [keyword]` | Open recent sessions from enabled plugins by title or project. `ss` + Space also shows Claude Code status. |
| `sc [keyword]` | Only Codex conversations, with existing Codex shortcuts. |
| `sa [keyword]` | Only local Claude Code sessions. Return opens the conversation in Spark. Tab replies using the same controls as Codex. |
| `ss alias [project]` | Find a recent project. Tab edits its optional alias, Return saves, and saving an empty alias clears it. |
| `ss l` / `ss l2` | With the alias `l`, show that project or select its second most recent chat. |
| `ss p l1 r2` | Preview chats by project and recency. You can mix these shortcuts with stable conversation numbers. |
| `ss wait` / `ss run` | Show sessions waiting for input or approval, or sessions currently running. |
| `ss unread` / `ss done` / `ss ?` | Filter completed sessions by unread replies, all completions, or replies ending in a question mark. |
| `ss pre` / `ss p` | Preview the first four conversations in list order until you save a layout. Later visits restore your pinned conversations and empty slots. Requires a session plugin with preview support. |
| `ss pp` | Preview up to four chats by most recent update. Esc restores the previous layout. Return saves the preview. |
| `ss pp Mycel` | Show the four latest chats in Mycel. Use a project name, unique fragment, path or saved alias. |
| `ss p 8 2 11 5` | Replace the board with one to four conversation numbers from the list, in reading order. |
| `/help [kw]` | List all commands |

**Choosing a running app.** `restart`, `quit` and `hide` each remember your selections locally, separately from app launches. Press Space after the command to see your most frequent choices first. For `restart`, the previously active app wins ties. Type part of a name or initials to use the same fuzzy ranking as app search. Spark remembers which app you picked for that query.

**Restarting an app.** Return asks the selected app to quit and lets it handle unsaved work. Apps that autosave may skip the prompt. Cancelling quit stops the restart. Spark waits for the original process to exit before reopening the same app bundle.

With Accessibility access, Spark checks for repeated failures to respond during quit. If the app appears stuck, Spark asks before forcing it to quit and checks again before acting. Force Quit can discard unsaved changes.

**Slash shortcuts.** Use `/` plus a letter and retain numeric suffixes such as the `3` in `/h3`. Match the entire input so longer commands like `/help` still work. Add the mapping to `commandShortcuts` in `Launcher.swift` so routing and `/help` share the same definition.

**App window tiling.** Spark uses the frontmost standard window on the current desktop, skipping minimized and full-screen windows. It launches the app if needed. If there is no suitable window, Spark tries the app’s New Window menu item once. Apps without a recognized New Window action may require you to open a window manually. Allow Spark in Accessibility for window control.

Window commands wait for position and size changes to settle and verify the resulting frame. Spark retries missed adjustments once. Reopening Spark or switching Spaces cancels pending moves. Apps with a minimum window size may not fit small tiles. `/f` fills the available desktop and leaves the menu bar and Dock accessible.

**Temporary window aliases.** Keep `/h`, `/l`, `/f`, `/h3`, `/c3` and `/l3` for now. If a future command needs one of these names, remind the user that the alias can be removed or reassigned before changing it. Keep the original `/m` commands available.

Most two-letter commands also work with a slash prefix (`/c`, `/b`, …).

## AI services

Open `cfg` → **AI** → **AI 服务**. The default is **Gemini API**. Changes save automatically and affect only `ai`, selected-text explanations and layout generation. Choose a separate service for `tr` in **翻译**. Each tab remembers its own model IDs, CLI paths and API keys.

- **Gemini API** uses the configured key and model for `ai`, selected-text explanations and layout generation. Translation uses its own service below.
- **Codex CLI** and **Claude Code CLI** run `codex exec` or `claude -p` for all three AI features. Sign in with the approved CLI first. Leave the model blank to use its default. Spark remembers a separate model and executable path for each CLI. The path field shows the detected executable when empty. To pin a particular install, enter its absolute path without shell arguments.

If the CLI asks you to sign in, press Return on the login prompt in `ai` or `tr` to open Terminal. Run `codex login` or `claude auth login` there, complete the provider's verification and retry in Spark. Spark uses the CLI's existing login. Keep passwords and verification codes out of Spark.

In CLI mode, Spark sends the instructions and input to the selected program through standard input in a fresh temporary directory. Spark makes no direct HTTP request for a feature configured to use a CLI. To use only CLIs for AI and translation, select one in **both** tabs. Google translation sends text automatically even when the AI tab uses a CLI. It reports an error if the CLI fails or takes longer than two minutes. It never retries with a different service. The CLI can still use a remote model and its own credentials. Check the selected executable, account and company policy before submitting work data. Spark still saves successful `ai` prompts and answers in local history. Session plugins have separate settings.

## Translation

Changing the AI service leaves translation unchanged. When upgrading from the previous shared CLI setting, Spark keeps the CLI that was actually handling translations and copies its model and path to the translation settings. Existing Gemini translations retain a separate copy of their previous key and model.

Type `cfg tr` to open **翻译**, then click **保存设置** to apply your choices. **中英互译** translates text containing Chinese characters into English and other text into Simplified Chinese. Choose a fixed language to always translate into it. For another language, select **其他语言…** and enter a code supported by the service, such as `th` for Thai.

- **Google 翻译** is the default. Spark sends the text after a 250 ms pause. No API key is needed.
- **Gemini** uses the key and model in the translation tab. Press Return to send the text and Return again to copy the result.
- **Codex CLI** and **Claude Code CLI** translate on Return through the selected command. Leave the path blank for automatic detection and the model blank for the CLI default. Both use your existing Terminal login.
- **自定义接口** uses an OpenAI-compatible Chat Completions service. Enter its full HTTPS endpoint, model ID and separate API key. Localhost also accepts HTTP. Leave the key blank for a service without authentication. Changing the address clears the key field. Press Return to translate.

All services except Google use **翻译偏好** for tone, terminology and formatting. This field only affects `tr`. Translation results stay out of AI history. API keys are saved in the local `config.json` file.

## Window layouts

Open `cfg lo` and choose a saved layout or start a new one. Type a description such as “Call it dev. Put VS Code on the left 60%, Chrome at top right and Terminal at bottom right.” Press Return to generate a preview. Follow up with “Make the left side 70%” to refine the draft. You can also load the example without an API key.

**试用** moves windows immediately without saving or automatically restoring their positions. Open the apps first and allow Spark in Accessibility. Each app gets one window. Save the draft, then run `lo dev` to reuse it locally. **全部 JSON** opens the full file including the draft. Manual edits take effect only when you save them.

The service selected in the AI tab receives the layout instructions, an example, the display count, your description, the name field and the current draft if present. Each layout request also includes two lists of names, one for currently running desktop apps and one for the remaining apps in Spark’s index. Spark keeps paths, bundle IDs and window titles out of these lists. Generated layouts do not enter AI history. Running a saved layout with `lo` stays local.

## Themes

Type `cfg theme` and press Return, or open **Theme** in settings. Highlight an item in the dropdown to preview it below with sample data. Cancel the menu to keep the current theme.

- **Classic** includes Gruvbox (default), Nord, Dracula, and Paper (light).
- **Terminal** includes Matrix (green phosphor) and Amber (warm monochrome).
- **Multicolor** includes Cyberpunk, Synthwave, Arcade, Inferno, Aurora, and Pop (light). These add a gradient under the search field, a tinted selection, and a different heading color for each of the four session slots.

## Session shortcuts

Move through the `ss` list, the card picker or the board to see the highlighted chat’s recent messages on the left. You can also hover over a row or card. Scroll over the preview or use Page Up and Page Down without leaving the search field. Previewing alone leaves unread status and pins unchanged. Command+Y opens the larger reader.

Use the arrow keys to move between cards. With the candidate menu open, Up and Down select candidates. Command+D collapses the menu. When navigating the grid, press **g** then **d** within 0.7 seconds to focus the highlighted card’s preview from either column. The same navigation rules as H/J/K/L apply. Use Left from the session list or a left-column card. An amber outline shows keyboard focus. J and K scroll down and up, H moves up a page, and L returns to your previous selection. The arrow keys work too. Type gg to jump to the start of the loaded preview or Shift+G to jump to the bottom. Control+D and Control+U scroll half a page. Return or Command+Y expands the focused preview.

Tab opens a reply box below the long preview. The cards and search stay in place. Return sends, Shift+Return adds a line, and Esc folds the box and keeps your draft for that chat. While typing, H, J, K and L enter text.

The preview waits briefly for selection to settle before asking the plugin for history. Spark keeps up to eight recent previews in memory while the panel is open, with up to 16,000 characters per preview.

Select a Codex chat and press Command+N to start another chat in the same project. This also works in the four previews and the expanded view. Type the first message and press Return to create and queue it. Esc cancels before submission. Creating from the list leaves pins alone. On a pinned board with a single project, highlight an empty card and press I to start a chat in that exact slot. Command+N also prefers the selected empty card, then the first available card in reading order. If all four are occupied, the editor identifies the selected card it will replace after the queue accepts the message. The previous conversation stays in the project. Creating in a temporary preview keeps your saved layout intact. Press Return on the cards to save the new layout.

Project names have consistent colors across the list, cards, preview and menus. Spark remembers the colors locally across restarts and alias changes. Project aliases are optional. With the Codex 1.2 plugin, `ss alias` lists projects from recent chats. Use 1–12 English letters. Spark stores aliases locally by plugin and project ID, falling back to the full working directory. A project shortcut such as `l2` keeps its target while the panel stays open. Reopening the panel recomputes the order by recency.

The `#` numbers in the list identify conversations and stay the same across sorting, filtering and relaunches on this Mac. Enter `ss p` or press Command+P on the board to open the conversation menu below the input. The panel extends downward so the grid and input stay in place. Scroll to see more choices on smaller screens. Command+D or the chevron hides and shows the dropdown. Press P on the board to start at the highlighted slot. Use Up and Down to preview a conversation and Return to accept it and advance to the next slot. Repeat for as many slots as needed. Command+Return saves all accepted choices together. Esc discards the layout edits. Selecting a chat already on the board swaps the two positions.

When the filter is empty, H/J/K/L choose the target slot. Type a title or project to filter the list. Prefix the filter with `/` if it begins with a navigation key. After each pick the filter clears. Creating a new chat still sends its first message immediately, even if you later cancel the layout edits.

With Codex 1.3.1, archived conversations disappear from the list and previews. Remaining pins keep their positions. If every pin is archived, `ss p` previews up to four active conversations from the list. The saved layout stays intact until you confirm a replacement. Unarchiving can restore a hidden pin when you reopen Spark.

The optional [Claude Code plugin](plugins/claude/README.md) adds local conversations to `ss`. Press Space after `ss`, `sc` or `sa` to enter command mode. Stable numbers are shared across the three views. Use `ss p` to pin a mix of providers. The existing `ss pp` view, project picker, aliases and new-project-chat actions stay with project providers. Use `sa pp` for the four most recent Claude Code sessions.

Codex plugin 1.6 lists only local Codex threads in Spark. ChatGPT conversations are excluded from search, project aliases, previews and the pinned board. Older ChatGPT pins leave empty slots, preserving the positions and numbers of local threads. Opening a Codex thread still uses the installed desktop app.

Press R on the board or enter `ss pp` to check the most recently updated chats. Codex 1.4 ranks by conversation activity, including recent replies, so settings changes alone do not promote older chats. Waiting chats get no special priority here. The four most recent chats qualify for the preview. Those already in your saved layout keep their positions. Newcomers fill the free slots in reading order. The highlight starts on the newest chat, which can be in any slot. Project previews use the same rule. Tab lets you reply without changing your pins. Back in the preview, press Esc to return to your layout or Return to replace it.

Press S on the pinned board or directly after `ss p` or `ss pp` to switch projects. The menu starts on the highlighted card's project when available. Press S again for the next project, or use J/K or Down/Up. Each selection previews that project's four most recently updated chats. Return pins the visible group. Esc restores the saved layout. Command+D folds the project menu so J/K can move between cards again.

Add a project name after `ss pp` to limit the four cards to one project. For example, `ss pp Crazy Rabbit` accepts spaces. If several projects match, enter more of the name or a full directory path. Projects with fewer than four chats leave the extra positions empty.

With `ss p`, type numbers separated by spaces to preview replies. Use Up and Down or click a row to try a candidate in an empty slot or, when full, in the highlighted position. In group preview, press Up past the first candidate to restore the typed selection. Tab replies below the preview without changing pins. Return on a candidate starts the same multi-slot editing flow as P. Return on the group heading pins the typed layout. Fewer than four numbers leave the remaining slots empty. Invalid or repeated numbers keep the previous group.

Select a session with the arrow keys. Return opens it, Tab starts a reply in a free slot, and Option+1–4 pins it to a specific slot. Command+P opens the board. On the board, Tab replies to the highlighted conversation. Press 1–4 to reply or fill an empty slot. P starts editing at the selected slot, Delete unpins it, and Esc closes the board.

On the board or directly after typing `ss p` or `ss pp`, press H, J, K or L to move left, down, up or right. You can start navigating while the cards load. Spark applies the moves in order. Press H from a left-column card to read the long preview.

In `ss p`, a space lets you start a number or a configured alias. For example, with the alias `l`, pressing L immediately after `ss p` moves right, while typing `ss p l2` selects that project's second chat. Navigation resumes after the number. In `ss pp`, a space starts project search.

While writing a quick reply on the board, Option+1–4 switches conversations, Return submits the draft, Command+Return opens the original chat, and Esc returns to the board. Drafts live in memory. Pins and last-viewed reply revisions are local. Unread reflects new completed replies observed since Spark first listed the conversation.

To remap session actions, edit `~/Library/Application Support/Launcher/SessionKeys.json` and reopen Spark’s panel. For example, `{"reply":"ctrl+r","preview":"cmd+p"}` overrides two actions. See `Sessions/SessionCommands.swift` for defaults. Use modifiers in cmd, ctrl, opt, shift order. Duplicate bindings in one context revert to defaults.

Press Command+Y to expand the selected chat from the list, preview, board or quick reply field. With multiple chats, the conversation and its multiline reply box appear on the left and the cards stay visible on the right. J/K, arrow keys and the trackpad scroll the conversation. While reading, H moves up a page and L returns to the prior view. Control+D/U moves half a page, gg goes to the beginning and Shift+G goes to the latest message.

In the expanded view, Shift+Command+J moves to the next chat in the sidebar and Shift+Command+K moves to the previous one. Both skip empty slots and work while writing. Each chat keeps its own draft. While reading, press 1–4 to jump directly to a slot. While writing, digits enter text.

Tab focuses the expanded reply box. Shift+Return adds a line. Return sends to the displayed chat and keeps the box open, even for an unpinned preview. Esc leaves the reply box, then Esc again returns to the previous view. Command+Y returns directly. Quick replies and expanded replies share the same draft.

## Notes

- Only the highlighted row shows its instruction subtitle; descriptive
  subtitles (paths, URLs) always show.
- App search also includes running desktop apps outside the configured
  folders. After you select a local build in Spark, it stays searchable
  at that path when closed, as long as its executable still exists.
- After an action, focus returns to the previous app unless a new app
  was opened.
- Local data (`config.json` with API key, `snippets.json`, `notes.json`,
  `ai-history.json`, `layouts.json`) lives in
  `~/Library/Application Support/Launcher`. Older installs with data in
  the repo folder are migrated automatically (copied, never moved).

## License

MIT


## Quick terminal

Type `t: pwd` or `t: cd ~/Desktop && ls` and press Return. Each submission starts a fresh login zsh with standard input closed. Pipes and redirects work. Interactive programs and password prompts need a regular terminal. Commands run with your account permissions and can change files.

The shell exits when the command finishes. Spark keeps the last 96 KiB of combined output and the exit status in memory until Esc. Select text and use Command+C to copy it. While a command runs, Esc requests termination. Press Esc again if a running command needs to be forced to stop. Hiding Spark preserves the result for the next open.

## Regression tests

Run `Tests/regression.sh` on an unlocked Mac with the Xcode Command Line Tools, Python 3 and the macOS SDK installed. The runner prints each suite's result and duration, continues after failures, then exits with a nonzero status if any suite failed. AppKit tests can briefly take focus. Use `--skip-focus` to omit the panel recovery check.

| Suite | Checks |
|---|---|
| `commands` | Search and aliases, calculator, help, URL and bookmark handling, browser tabs, files, VS Code, app management, 14 system actions, tiling, screens, ports, timers, clipboard, snippets, notes, messages, AI history, six settings tabs, themes and local zsh output |
| `incognito`, `incognito-asan` | Search encoding, mode check before navigation, repeated Return, cleared private queries, stale rows and focus restoration. The second build uses release optimization and Address Sanitizer. |
| `translations`, `layouts` | All AI and translation provider pairs, CLI isolation, selected-text explanations, timeouts, errors, layout generation, geometry, edits and save conflicts |
| `window-tiling` | Delayed AppKit window moves, half and third tiles, verified retries, cancellation, split grids and simulated displays |
| `restart` | Duplicate requests, normal and slow exits, cancelled saves, permission errors, unresponsive apps, force-quit confirmation and recovery |
| `session-updates`, `session-scopes`, `teams` | Session filters, shortcuts, preview cards, editor replies, retry, update delivery and offline plugin behavior |
| `package-*` | Build, unpack and verify the manifest, executable and ad hoc signature of each of the four plugins |
| `panel-recovery` | Recover an offscreen panel, keep the input and selection, handle the double Command gesture and stay closed after dismissal |
| `stress` | 10,000 local command updates, 625 watcher cycles, dispatch latency, CPU, memory and file descriptors |

The suite uses local fixtures for service requests, CLI programs and messaging. Destructive system actions are intercepted. Some OS integrations such as window lookup and recent files are tested at the command or preview level. Run `Tests/stress.sh --leaks` separately for the macOS allocation report.

### Live Chrome check

Run `osascript Tests/IncognitoLive.applescript` separately with Chrome and the installed Spark running, an empty closed search panel, and another app in front. This sends the literal query `test` to Google in a new Chrome Incognito window. It needs Accessibility and Automation permissions. Leave the keyboard and mouse idle during the ten-second observation. The check verifies the new window, URL, page title, Spark process and foreground app. It closes the matching test window on success and leaves it open if desktop input interrupts the test.
