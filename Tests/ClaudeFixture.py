#!/usr/bin/python3
import sys, json, pathlib, os, time, uuid
root = pathlib.Path(os.environ["CLAUDE_CONFIG_DIR"])
sid = "11111111-2222-3333-4444-555555555555"
mode = (root/"mode").read_text().strip() if (root/"mode").exists() else ""
if sys.argv[1:] == ["auth","status","--json"]:
    print(json.dumps(dict(loggedIn=mode!="logout")))
elif sys.argv[1:] == ["agents","--json"]:
    print(json.dumps([dict(sessionId=sid,status="busy")] if mode=="active" else []))
else:
    assert sys.argv[1:] == ["-p","--resume",sid,"--safe-mode","--permission-mode","dontAsk"]
    assert pathlib.Path.cwd().resolve()==root.resolve()
    text=sys.stdin.read()
    with (root/"sent").open("a") as file:
        file.write(json.dumps([sid,text])+"\n")
    time.sleep(0.6)
    if mode == "fail": sys.exit(1)
    path=root/"projects"/"-tmp-test"/(sid+".jsonl")
    with path.open("a") as file:
        for role,content in [("user",text), ("assistant","答复 "+text)]:
            file.write("\n"+json.dumps(dict(type=role,sessionId=sid,cwd=str(root),uuid=str(uuid.uuid4()),
                message=dict(role=role,content=content,stop_reason="end_turn")))+"\n")
