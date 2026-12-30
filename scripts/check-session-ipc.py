"""One-shot, read-only test of the macOS desktop IPC owner/follower protocol.

No independent app-server, HTTP client or credentials. Only report whether the
selected conversation yielded text, never the payload, account or thread IDs.
"""

import argparse
import ctypes
import json
import os
from pathlib import Path
import socket
import sqlite3
import stat
import struct
import sys
import time
import uuid
from contextlib import closing

HOME = Path.home() / ".codex"
SOCKET = HOME / "ipc/ipc.sock"


def catalog_entry(title):
    uri = (HOME / "sqlite/codex.db").as_uri() + "?mode=ro"
    with closing(sqlite3.connect(uri, uri=True)) as db:
        matches = db.execute("""
            SELECT host_id, thread_id FROM local_thread_catalog
            WHERE source_kind='chatgpt' AND missing_candidate=0 AND display_title=?
            AND host_id=(SELECT min(host_id) FROM local_thread_catalog_hosts
                         WHERE host_kind='chatgpt' HAVING count(*)=1)
        """, (title,)).fetchmany(2)
    if len(matches) != 1:
        sys.exit("Expected one ChatGPT account and one matching conversation in the local catalog.")
    host, thread = matches[0]
    return host, str(uuid.UUID(thread))


def verify_peer(conn):
    # macOS SOL_LOCAL / LOCAL_PEERPID. Do not give a chat ID to an unknown listener.
    pid = conn.getsockopt(0, 2)
    path = ctypes.create_string_buffer(4096)
    lib = ctypes.CDLL("/usr/lib/libproc.dylib")
    if lib.proc_pidpath(pid, path, len(path)) <= 0:
        sys.exit("IPC connected, but macOS could not identify the peer. No request sent.")
    binary = Path(os.fsdecode(path.value)).resolve()
    roots = (Path("/Applications"), Path.home() / "Applications")
    if not any(root / app / "Contents" in binary.parents
               for root in roots for app in ("ChatGPT.app", "Codex.app")):
        sys.exit("IPC listener is not the installed ChatGPT/Codex desktop app. No request sent.")


def text_count(value):
    if isinstance(value, list):
        return sum(text_count(item) for item in value)
    if not isinstance(value, dict):
        return 0
    role = value.get("role")
    if not role and isinstance(value.get("author"), dict):
        role = value["author"].get("role")
    if role in ("assistant", "user") or value.get("type") in ("agentMessage", "userMessage", "AgentMessage", "UserMessage"):
        content = value.get("content")
        if isinstance(content, dict):
            content = content.get("parts")
        if isinstance(content, str):
            content = [content]
        if value.get("text") or any((isinstance(p, str) and p.strip()) or
                                    (isinstance(p, dict) and p.get("text")) for p in content or []):
            return 1
    return sum(text_count(child) for child in value.values() if isinstance(child, (list, dict)))


def send(conn, packet):
    data = json.dumps(packet).encode()
    conn.sendall(struct.pack("<I", len(data)) + data)


def read_exact(conn, count, deadline):
    buf = bytearray()
    while len(buf) < count:
        wait = deadline - time.monotonic()
        if wait <= 0:
            raise socket.timeout()
        conn.settimeout(wait)
        chunk = conn.recv(min(65536, count - len(buf)))
        if not chunk:
            sys.exit("IPC peer closed the connection.")
        buf.extend(chunk)
    return buf


def request(conn, source, method, params, target=None):
    req_id = str(uuid.uuid4())
    timeout = 12 if target else 6
    packet = dict(type="request", requestId=req_id, sourceClientId=source, method=method,
                  params=params, version=0 if method == "initialize" else 1, timeoutMs=timeout * 1000)
    if target:
        packet["targetClientId"] = target
    print(method, flush=True)
    send(conn, packet)
    deadline = time.monotonic() + timeout + 0.5
    while True:
        size, = struct.unpack("<I", read_exact(conn, 4, deadline))
        if not 0 < size <= 32 * 1024 * 1024:
            sys.exit("Unexpected IPC frame size. Stopping.")
        msg = json.loads(read_exact(conn, size, deadline))
        kind = msg.get("type")
        if kind == "client-discovery-request":
            send(conn, dict(type="client-discovery-response", requestId=msg.get("requestId"),
                            response={"canHandle": False}))
        elif kind == "request":
            send(conn, dict(type="response", requestId=msg.get("requestId"), resultType="error",
                            error="no-handler-for-request"))
        elif kind == "response" and msg.get("requestId") == req_id:
            if msg.get("resultType") != "success":
                reason = str(msg.get("error", "")).split(":")[0].strip()
                known = {"no-client-found", "request-version-mismatch", "no-handler-for-request",
                         "client-disconnected", "request-timeout", "invalid-request"}
                sys.exit(reason if reason in known else "IPC request declined or unsupported.")
            return msg
        elif kind == "broadcast" and target and msg.get("sourceClientId") == target:
            payload = msg.get("params") or {}
            if payload.get("conversationId") == params["conversationId"] and text_count(payload):
                return {"result": payload}


def probe(conn, host, thread):
    hello = request(conn, "initializing-client", "initialize", {"clientType": "spark"})
    client = (hello.get("result") or {}).get("clientId")
    if not client:
        sys.exit("No IPC client ID received.")
    found = request(conn, client, "thread-owner-discovery", {"hostId": host, "conversationId": thread})
    owner = found.get("handledByClientId")
    if not owner:
        sys.exit("No desktop owner for this conversation.")
    n = text_count(found.get("result"))
    if not n:
        result = request(conn, client, "thread-follower-load-complete-history",
                         {"conversationId": thread}, owner)
        n = text_count(result.get("result"))
    print(f"Text message entries received: {n}" if n else "Owner replied, but no recognizable message text was returned.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("title", help="Exact ChatGPT conversation title")
    args = parser.parse_args()
    for path in (SOCKET.parent, SOCKET):
        info = path.lstat()
        if info.st_uid != os.getuid() or info.st_mode & 0o022 or stat.S_ISLNK(info.st_mode):
            sys.exit("Unexpected ownership or permissions. No request sent.")
    if not SOCKET.is_socket():
        sys.exit("Missing IPC socket.")
    host, thread = catalog_entry(args.title)
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as conn:
        conn.settimeout(2)
        conn.connect(str(SOCKET))
        verify_peer(conn)
        print("Connected to desktop IPC.")
        probe(conn, host, thread)


if __name__ == "__main__":
    try:
        main()
    except ConnectionRefusedError:
        sys.exit("Connection refused. No listener on the local IPC socket.")
    except PermissionError:
        sys.exit("Permission denied by the local environment.")
    except socket.timeout:
        sys.exit("IPC timed out.")
    except FileNotFoundError:
        sys.exit("Local IPC socket not found.")
    except (OSError, ValueError, sqlite3.Error, RecursionError, AttributeError, TypeError) as exc:
        sys.exit(f"IPC check incomplete ({type(exc).__name__}).")
