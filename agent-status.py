#!/usr/bin/env python3
"""Write Claude Code / Codex status for Launcher `ss`. Best-effort, never fails."""
import json, os, sys, time

STATUS = os.path.expanduser("~/Desktop/repo/launcher/agent-status.json")

def main():
    source = sys.argv[1] if len(sys.argv) > 1 else "agent"
    state = sys.argv[2] if len(sys.argv) > 2 else "done"
    cwd = os.getcwd()
    # Claude Code hook passes JSON on stdin; Codex notify passes JSON as argv.
    payload = {}
    try:
        if not sys.stdin.isatty():
            payload = json.load(sys.stdin)
    except Exception:
        pass
    if len(sys.argv) > 3:
        try:
            payload = json.loads(sys.argv[3])
        except Exception:
            pass
    cwd = payload.get("cwd") or cwd
    entries = []
    try:
        with open(STATUS) as f:
            entries = json.load(f)
    except Exception:
        entries = []
    entries = [e for e in entries if not (e.get("source") == source and e.get("cwd") == cwd)]
    link = payload.get("thread-id") or payload.get("thread_id") or ""
    if link and source == "codex":
        link = "https://chatgpt.com/s/cx_" + link.replace("-", "")
    entries.insert(0, {"source": source, "state": state, "cwd": cwd, "at": time.time(), "link": link})
    try:
        with open(STATUS, "w") as f:
            json.dump(entries[:50], f)
    except Exception:
        pass

if __name__ == "__main__":
    main()
