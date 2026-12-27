# Codex sessions for Launcher

Requires a Launcher build with Plugins support and the Codex desktop app. Sign in to Codex first.

1. Unzip Codex.launcherplugin.zip.
2. Open Launcher, enter `cfg`, and select **Plugins → Install…**. Choose the extracted **Codex.launcherplugin** folder.
3. Enable **Codex**. Enter `ss` to list recent local threads, or `ss project keyword` to filter by title and project. Use the arrow keys and Return to open a thread.

The plugin queries up to 100 unarchived threads for the signed-in account on demand. It uses the local Codex app server and opens links via the desktop app. It stores no conversation index. Disable the checkbox or choose **Uninstall** in Plugins to move the installed copy to Trash.

To build from source with Xcode Command Line Tools, run `bash build.sh /tmp/launcher-plugins` in this directory. Set `SIGN_IDENTITY` to use a signing identity from Keychain.
