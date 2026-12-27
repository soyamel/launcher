# Codex sessions for Launcher

Requires a Launcher build with Plugins support and the Codex desktop app. Sign in to Codex first.

1. Unzip Codex.launcherplugin.zip.
2. Open Launcher, enter `cfg`, and select **Plugins → Install…**. Choose the extracted **Codex.launcherplugin** folder.
3. Enable **Codex**. Enter `ss` to list recent local threads, or `ss project keyword` to filter by title and project. Use the arrow keys and Return to open a thread.

Use `ss cdx` to filter by provider. Press Option+1–4 to pin a conversation or Tab to reply. Open the board with `ss pre` and Return. Replies use the desktop client's `codex queue` command, which takes the message as a command-line argument. Queued means the client accepted the message. Check the original conversation if delivery is uncertain.

The plugin queries up to 100 unarchived threads for the current account. It checks local turn events and falls back to the app server's paginated history. Pinned conversations refresh every five seconds while the board is open. Live flags may be unavailable for conversations owned by another process. Disable the checkbox or choose **Uninstall** in Plugins to move the installed copy to Trash.

To build from source with Xcode Command Line Tools, run `bash build.sh /tmp/launcher-plugins` in this directory. Set `SIGN_IDENTITY` to use a signing identity from Keychain.
