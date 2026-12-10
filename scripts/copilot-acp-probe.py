#!/usr/bin/env python3
"""Drive `copilot --acp` with scripted JSON-RPC and log every line both ways.
usage: acp_probe.py <out.jsonl> <cwd> [--prompt TEXT] [--permission allow|deny|hold:N] [--cancel-after S] [extra copilot args...]"""
import json, subprocess, sys, threading, time, argparse, os
ap = argparse.ArgumentParser()
ap.add_argument("out"); ap.add_argument("cwd")
ap.add_argument("--prompt", action="append", default=[])
ap.add_argument("--permission", default="deny")
ap.add_argument("--cancel-after", type=float)
ap.add_argument("--load")
ap.add_argument("--mcp")
ap.add_argument("--timeout", type=float, default=120)
args, extra = ap.parse_known_args()
p = subprocess.Popen(["copilot", "--acp", *extra], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                     stderr=open(args.out + ".stderr", "w"), cwd=args.cwd, text=True, bufsize=1)
log = open(args.out, "w"); lock = threading.Lock(); t0 = time.time()
responses = {}; cond = threading.Condition()
def rec(direction, obj):
    with lock:
        log.write(json.dumps({"t": round(time.time() - t0, 3), "dir": direction, "msg": obj}) + "\n"); log.flush()
def send(obj):
    rec("out", obj); p.stdin.write(json.dumps(obj) + "\n"); p.stdin.flush()
def reader():
    for line in p.stdout:
        line = line.strip()
        if not line: continue
        try: m = json.loads(line)
        except Exception: rec("in-raw", line); continue
        rec("in", m)
        if "method" in m and "id" in m:
            if m["method"] == "session/request_permission":
                opts = m["params"]["options"]
                mode = args.permission
                if mode.startswith("hold:"):
                    time.sleep(float(mode.split(":")[1])); mode = "allow"
                want = "allow_once" if mode == "allow" else "reject_once"
                pick = next((o for o in opts if o.get("kind") == want), opts[0])
                send({"jsonrpc": "2.0", "id": m["id"], "result": {"outcome": {"outcome": "selected", "optionId": pick["optionId"]}}})
            else:
                send({"jsonrpc": "2.0", "id": m["id"], "error": {"code": -32601, "message": "not supported by probe"}})
        elif "id" in m:
            with cond: responses[m["id"]] = m; cond.notify_all()
threading.Thread(target=reader, daemon=True).start()
def call(i, method, params, wait=args.timeout):
    send({"jsonrpc": "2.0", "id": i, "method": method, "params": params})
    with cond:
        cond.wait_for(lambda: i in responses, timeout=wait)
        return responses.get(i)
r = call(1, "initialize", {"protocolVersion": 1, "clientInfo": {"name": "acp-probe", "version": "0"},
    "clientCapabilities": {"fs": {"readTextFile": False, "writeTextFile": False}, "terminal": False,
      "_meta": {"github.com/copilot": {"interactive": True, "events": ["assistant.turn_start", "assistant.idle", "session.idle"]}}}})
mcp = json.load(open(args.mcp)) if args.mcp else []
if args.load:
    r = call(2, "session/load", {"sessionId": args.load, "cwd": os.path.abspath(args.cwd), "mcpServers": mcp}); sid = args.load
else:
    r = call(2, "session/new", {"cwd": os.path.abspath(args.cwd), "mcpServers": mcp})
    sid = (r or {}).get("result", {}).get("sessionId")
i = 10
for text in args.prompt:
    if not sid: break
    if args.cancel_after:
        threading.Timer(args.cancel_after, lambda: send({"jsonrpc": "2.0", "method": "session/cancel", "params": {"sessionId": sid}})).start()
    call(i, "session/prompt", {"sessionId": sid, "prompt": [{"type": "text", "text": text}]}); i += 1
time.sleep(1); p.stdin.close()
try: p.wait(10)
except Exception: p.kill()
rec("exit", p.returncode)
