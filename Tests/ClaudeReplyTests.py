import os, subprocess, json, pathlib, time, sys
root=pathlib.Path(os.environ["CLAUDE_CONFIG_DIR"])
sid="11111111-2222-3333-4444-555555555555"
def invoke(op="send", text="测试", target=sid):
    return subprocess.run([sys.argv[1],op],input=json.dumps(dict(ids=[target],message=text)).encode(),capture_output=True, timeout=10)
def snapshot():
    return json.loads(invoke("history").stdout)[0]
def complete():
    for _ in range(80):
        if snapshot()["state"]!="Running": return snapshot()
        time.sleep(.05)
    raise AssertionError("worker timed out")
def mode(value):
    (root/"mode").write_text(value)
for rejected in ["active","logout"]:
    mode(rejected)
    assert invoke().returncode!=0
assert not (root/"sent").exists()
mode("")
assert invoke(target="../test").returncode!=0 and invoke(text=" ").returncode!=0
message="你好\n--help $(touch SHOULD_NOT_RUN) 🐰"
assert invoke(text=message).returncode==0
assert snapshot()["state"]=="Running"
assert invoke(text="不要重复").returncode!=0
assert complete()["reply"]=="答复 "+message
assert not (root/"SHOULD_NOT_RUN").exists()
mode("fail")
assert invoke(text="failure").returncode==0
assert complete()["state"]=="Failed"
mode("")
assert invoke(text="再试一次").returncode==0
assert complete()["state"]=="Done"
assert [json.loads(line) for line in (root/"sent").read_text().splitlines()]==[[sid,m] for m in [message,"failure","再试一次"]]
print("PASS: login, active CLI, invalid target, multiline, stdin, lock, async completion, failure, retry")
