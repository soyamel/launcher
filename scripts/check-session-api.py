"""Compare read-only app-server history responses for two Spark catalog entries."""

import argparse
import json
import os
from pathlib import Path
import select
import shutil
import subprocess
import sys
import time


PLUGIN = Path.home() / "Library/Application Support/Launcher/Plugins/Codex.launcherplugin/run"
BUNDLED_CLI = Path("/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex")


def targets(title):
    # Use the installed provider's account filtering. Never print the catalog.
    result = subprocess.run([PLUGIN, "list"], cwd=PLUGIN.parent, stdin=subprocess.DEVNULL,
                            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=15)
    if result.returncode:
        raise RuntimeError(f"Spark catalog unavailable (plugin exit {result.returncode}).")
    rows = json.loads(result.stdout)
    local = next((r for r in rows if r["url"].startswith("codex://threads/")), None)
    cloud = [r for r in rows if r.get("state") == "ChatGPT" and r["title"] == title]
    if not local or len(cloud) != 1:
        raise RuntimeError("Need a local thread and exactly one matching ChatGPT title in Spark.")
    return [("Codex", local["id"]), ("ChatGPT", cloud[0]["id"])]


def check(cli, entries):
    process = subprocess.Popen([cli, "app-server", "--listen", "stdio://"], cwd=Path.home(),
                               stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    buf = bytearray()

    def call(number, method, params):
        request = {"method": method, "params": params}
        if number is not None:
            request["id"] = number
        process.stdin.write(json.dumps(request).encode() + b"\n")
        process.stdin.flush()
        if number is None:
            return
        deadline = time.monotonic() + 12
        while time.monotonic() < deadline:
            end = buf.find(b"\n")
            if end < 0:
                if not select.select([process.stdout], [], [], max(0, deadline - time.monotonic()))[0]:
                    break
                chunk = os.read(process.stdout.fileno(), 65536)
                if not chunk:
                    raise RuntimeError("Codex app-server closed the connection.")
                buf.extend(chunk)
                continue
            reply = json.loads(buf[:end])
            del buf[:end + 1]
            if reply.get("id") != number:
                continue
            if "error" in reply:
                error = reply["error"]
                message = str(error.get("message", "")).lower()
                reason = next((s for s in ("not found", "not loaded", "unauthorized", "forbidden",
                                           "invalid thread", "unsupported") if s in message), "RPC error")
                print(f"  {method} — {reason} ({error.get('code')})")
                return None
            return reply.get("result")
        raise RuntimeError(f"Timed out waiting for {method}.")

    try:
        if call(1, "initialize", {"clientInfo": {"name": "launcher", "version": "1.5.2"},
                                  "capabilities": {"experimentalApi": True}}) is None:
            raise RuntimeError("Could not initialize Codex app-server.")
        call(None, "initialized", {})
        auth = call(2, "account/read", {"refreshToken": False})
        if not (auth or {}).get("account"):
            raise RuntimeError("No signed-in Codex account.")
        for index, (label, thread) in enumerate(entries):
            print(label)
            info = call(3 + 2 * index, "thread/read", {"threadId": thread, "includeTurns": False})
            if info is not None:
                print("  metadata found" if info.get("thread") else "  metadata missing")
            turns = call(4 + 2 * index, "thread/turns/list",
                         {"threadId": thread, "itemsView": "full", "limit": 2, "sortDirection": "desc",
                          "deferImages": True})
            if turns is not None:
                rows = turns.get("data", [])
                items = [item for row in rows for item in row.get("items", [])]
                count = sum(1 for item in items if
                            (item.get("type") == "agentMessage" and item.get("text")) or
                            (item.get("type") == "userMessage" and
                             any(part.get("text") for part in item.get("content", []) if part.get("type") == "text")))
                print(f"  recent turns {len(rows)}, text messages {count}")
    finally:
        if process.poll() is None:
            process.terminate()
            try:
                process.wait(timeout=3)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("title", help="Exact title of one ChatGPT conversation in ss")
    args = parser.parse_args()
    cli = BUNDLED_CLI if BUNDLED_CLI.is_file() else shutil.which("codex")
    if not cli:
        sys.exit("Could not locate Codex CLI.")
    try:
        check(cli, targets(args.title))
    except (RuntimeError, OSError, subprocess.TimeoutExpired, ValueError, KeyError) as exc:
        sys.exit(str(exc))
