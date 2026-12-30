# Claude Code for Spark

Run `bash plugins/claude/build.sh /absolute/output/path` from the repository root. Install the extracted `Claude.launcherplugin` directory in Spark → Plugins and enable it. The same panel disables or removes the plugin independently of Codex.

* Type `sa` then Space to list recent Claude Code conversations. Add title words to filter. Return opens Spark’s reader. Tab starts a reply. Send with Return and insert a newline with Shift+Return. Use `sa pp` for four recent conversations.
* `ss` combines enabled session providers. `sc` shows only Codex. Numbers are shared, so a layout like `ss p 12 35` can mix conversations.
* The plugin reads local JSONL files under `~/.claude/projects` or the CLAUDE_CONFIG_DIR inherited by Spark. Listing and previewing stay local. Only a submitted reply invokes Claude Code. The plugin resumes the selected session ID in its recorded working directory without adding a Spark project.
* The list shows up to 100 sessions from the 150 most recently modified interactive logs. Large files use a bounded tail for previews and recent history. Only visible user/assistant text is extracted. The status stays unknown when the log lacks a completion or failure marker. No saved transcript means no entry.

Run `bash Tests/session-scopes.sh` in a Mac desktop session to exercise the plugin and Spark panel using fixtures.

## Replies

Sign in with the Claude Code CLI and create a saved session first. Close that session in the terminal before replying through Spark. A reply goes to the local CLI via stdin. The plugin checks login and active sessions, takes an exclusive per-session lock, then acknowledges the request after starting the CLI and writing the message. It does not retry automatically. Queued means the local process received the message. Completion comes from the transcript. Status files contain no message text.

The CLI runs in safe mode with permission mode `dontAsk`. Actions requiring interactive approval are declined. Use the terminal for those actions. The plugin supports standard Homebrew locations and ~/.local/bin. Work stops after 15 minutes. Tests compile a separate fixture build against a simulated CLI.
