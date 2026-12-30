# Codex sessions for Spark

Requires a Spark build with Plugins support and the Codex desktop app. Sign in to Codex first.

1. Unzip Codex.launcherplugin.zip.
2. Open Spark, enter `cfg`, and select **Plugins → Install…**. Choose the extracted **Codex.launcherplugin** folder.
3. Enable **Codex**. Enter `ss` to list recent chats, or `ss project keyword` to filter by title and project. Use the arrow keys and Return to open a thread.

Use `ss cdx` to filter by provider. Press Option+1–4 to pin a conversation or Tab to reply. Open the board with `ss pre` and Return. Replies use the desktop client's `codex queue` command, which takes the message as a command-line argument. Queued means the client accepted the message. Check the original conversation if delivery is uncertain.

Version 1.5.2 follows user and assistant messages during active turns. Spark watches the selected local transcript independently of list refreshes and checks again after 1.5 seconds of inactivity on running threads. It can only show text already exposed by the desktop history or local log. To upgrade an existing Codex plugin and Spark from this checkout, run `scripts/UpdateSparkSessions.command` from the repository root.

On a board with one project, press I on an empty pinned card to start a local Codex chat in that project.

Use `ss alias` to assign optional project shortcuts. Command+N opens a first-message field for the selected chat’s project. Return checks that the source chat still belongs to the active account and uses its current directory and project ID to create an independent thread. Its title uses the first 80 characters of the message. Spark queues the message once and asks the desktop client to start the thread. Command+Return opens the original conversation if the queue remains pending.

The normal list queries up to 100 unarchived local threads for the current account. It checks recent turn events and falls back to the app server's paginated history. The session list refreshes about every five seconds. Visible cards react to local file changes and use a timer as a fallback. The plugin can show new messages as Codex records them. Individual tokens may be unavailable. Command+Y loads text from up to eight recent turns for one chat on demand. Scroll up to pause automatic following, then press Shift+G to follow the latest message again. Disable the checkbox or choose **Uninstall** in Plugins to move the installed copy to Trash.

Codex plugin 1.6 lists only local Codex threads in Spark. ChatGPT conversations are excluded from search, project aliases, previews and the pinned board. Older ChatGPT pins leave empty slots, preserving the positions and numbers of local threads. Opening a Codex thread still uses the installed desktop app.

Use `ss pp Mycel` for the most recently updated chats in a single project. Version 1.3 provides a paginated project index so projects beyond the first 100 threads can appear. It keeps up to four entries per project. Version 1.4 uses the desktop recency timestamp and checks up to 64 KiB at the end of a local log for later replies. When recency is unavailable, it uses the thread update time.

The plugin reads the desktop's projectless thread IDs from the local settings database in read-only mode. Explicitly removing a chat from its project excludes it from project searches even if its working directory is unchanged. The chat remains available in global search. If the desktop settings are unavailable, the plugin falls back to project ID or directory.

Version 1.3.1 checks the archive status of missing pins and open menu entries. The `archivedIDs` operation returns only matching IDs for the current account and skips message history. For missing pins, `hiddenIDs` also checks whether a supplied ID belongs to a legacy ChatGPT pin without reading titles or messages. Hidden chats keep their assigned numbers.

Use `ss wait` for explicit input and approval flags or unanswered structured prompts in the current turn. Asynchronous prompts are matched to replies by call ID and question index. Some desktop flags and older events are unavailable, so the list can miss a pending request. Open the original thread with Return to answer a structured prompt or approve an action. A queued message does not submit a form.

Use `ss ?` to see completed replies whose last non-whitespace character is `?` or `？`. This punctuation check runs locally and does not change the reported status. Use `ss run` for running threads and `ss unread` for new completed replies tracked by Spark independently of desktop read receipts.

Highlighting a chat in Spark can request the same eight recent turns shown by Command+Y. The left preview follows the selection without opening the original chat.

For each preview the plugin scans the local log backwards in 64 KiB blocks. It stops when it has enough information or has scanned 4 MiB. Older blocks are released as it goes. The original conversation stays intact.

To build from source with Xcode Command Line Tools, run `bash build.sh /tmp/launcher-plugins` in this directory. Set `SIGN_IDENTITY` to use a signing identity from Keychain.
