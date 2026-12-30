#!/usr/bin/env python3
"""Start a local Spark SS handoff once and verify it through the installed provider."""
import json
from pathlib import Path
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parent.parent
PLUGIN = Path.home() / "Library/Application Support/Launcher/Plugins/Codex.launcherplugin/run"
ACK = "SS 本地消息已收到"
MESSAGE = """Spark SS 对话同步排查（本地接续）
当前项目是 launcher。目标是让 SS 在用户或 AI 的新消息写入时刷新，不靠截屏，不单独登录云端。
已完成本地消息监听和运行中的兜底检查。当前 ChatGPT 对话在本机目录里有标题和更新时间，但 Codex 历史接口读不到正文，桌面 IPC 测试也没有监听方。
这条消息只验证本地对话能否在 SS 里回读。请只回复「SS 本地消息已收到」，不要使用工具、修改文件或开始其他工作。"""


def invoke(operation, **data):
    raw = subprocess.run([str(PLUGIN), operation], cwd=PLUGIN.parent,
                         input=json.dumps(data).encode(), stdout=subprocess.PIPE,
                         stderr=subprocess.DEVNULL, timeout=15, check=True)
    return json.loads(raw.stdout)


def start():
    rows = invoke("list")
    projects = [r for r in rows if r.get("projectPath") == str(ROOT) and r.get("id")]
    if not projects:
        sys.exit("SS 当前账号中找不到此项目，未发送消息。")
    local = [r for r in projects if r.get("url", "").startswith("codex://threads/")]
    source = (local or projects)[0]
    # The provider resolves this source again, creates a new thread and queues once.
    # Do not retry a create request, even if the queue result is ambiguous.
    try:
        result = invoke("create", ids=[source["id"]], projectPath=str(ROOT),
                        projectId=source.get("projectId"), message=MESSAGE)
        thread = result[0]["id"]
        if len(result) != 1 or not thread or any(r.get("id") == thread for r in rows):
            raise ValueError()
    except (OSError, subprocess.SubprocessError, ValueError, KeyError, IndexError, TypeError):
        sys.exit("新建结果未确认，请在 SS 搜索「Spark SS 对话同步排查」，不要重复运行。")
    print("本地对话已创建，摘要已排队。正在通过 SS 验证…", flush=True)
    deadline = time.monotonic() + 60
    while time.monotonic() < deadline:
        time.sleep(2)
        try:
            history = invoke("history", ids=[thread])
            messages = next((r.get("messages", []) for r in history if r.get("id") == thread), [])
            sent = any(m.get("role") == "user" and MESSAGE.splitlines()[0] in m.get("text", "") for m in messages)
            received = any(m.get("role") == "assistant" and ACK in m.get("text", "") for m in messages)
            if sent and received and any(r.get("id") == thread for r in invoke("list")):
                print("验证通过，SS 列表中已有这条本地对话，已读到摘要和回复。")
                return
        except (OSError, subprocess.SubprocessError, ValueError):
            continue
    sys.exit("消息已排队，尚未确认 SS 回读。请搜索「Spark SS 对话同步排查」，不要重复运行。")


if __name__ == "__main__":
    try:
        start()
    except (OSError, subprocess.SubprocessError, ValueError):
        sys.exit("无法读取 SS 的 Codex 插件列表，未发送消息。")
