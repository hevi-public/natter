#!/usr/bin/env python3
"""Drives NatterHost through its host protocol (ADR 0015). Used by verify-host.sh.

    host_driver.py reply <NatterHost> [host args...]
        hello -> start -> listening -> one typed message -> a completed
        assistant row -> shutdown -> `exited(shutdown)` -> exit 0.

    host_driver.py eof <NatterHost> [host args...]
        hello -> start -> listening -> a message that needs a tool approval
        -> the card appears -> close the command pipe WITHOUT answering ->
        `exited(inputClosed)` -> exit 0. The trace is what shows the ask was
        refused (verify-host.sh reads it); this only drives.

Anonymous pipes only (subprocess), never a FIFO: the same rule a frontend
follows, since any process of this user could write to a named one. Every
line the host writes is appended to $HOST_FRAMES. The transcript is mirrored
by applying each frame's patch exactly as a frontend must, so "a completed
assistant row" is judged on the same state a frontend would draw.
"""
import json
import os
import queue
import subprocess
import sys
import threading
import time

SCENARIO = sys.argv[1]
HOST_ARGS = sys.argv[2:]
FRAMES = os.environ.get("HOST_FRAMES", os.devnull)
START_TIMEOUT = float(os.environ.get("NATTER_START_TIMEOUT", "60"))
REPLY_TIMEOUT = float(os.environ.get("NATTER_REPLY_TIMEOUT", "90"))
EXIT_TIMEOUT = 5.0
MESSAGES = {
    "reply": "What is the capital of France? Answer in one short sentence.",
    # A WRITE: read-only commands are auto-approved by the CLI's own
    # classifier and never reach the approval flow (verify-permission.sh).
    "eof": "Use the Bash tool to run exactly: touch permission-probe.tmp",
}

started = time.time()
proc = subprocess.Popen(HOST_ARGS, stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0)
lines: "queue.Queue[dict | None]" = queue.Queue()


def say(text):
    print(f"[driver] t+{time.time() - started:5.1f}s {text}", flush=True)


def pump():
    with open(FRAMES, "a", encoding="utf-8") as log:
        for raw in proc.stdout:
            log.write(raw.decode("utf-8", "replace"))
            log.flush()
            try:
                lines.put(json.loads(raw))
            except json.JSONDecodeError:
                say(f"not JSON, skipped: {raw[:120]!r}")
    lines.put(None)


threading.Thread(target=pump, daemon=True).start()
transcript: list = []
last_view: dict = {}


def send(command):
    proc.stdin.write((json.dumps(command) + "\n").encode())
    proc.stdin.flush()


def fail(text):
    say(f"FAIL: {text}")
    proc.kill()
    sys.exit(1)


def await_message(predicate, timeout, what):
    """Consume host messages until `predicate(message)` holds."""
    global transcript, last_view
    deadline = time.time() + timeout
    while True:
        remaining = deadline - time.time()
        if remaining <= 0:
            fail(f"no {what} within {timeout:.0f}s")
        try:
            message = lines.get(timeout=remaining)
        except queue.Empty:
            continue
        if message is None:
            fail(f"host closed its output before {what}")
        if "view" in message:
            frame = message["view"]["_0"]
            patch = frame.get("transcript")
            if patch is not None:
                if patch["from"] > len(transcript):
                    fail(f"patch from {patch['from']} has no base ({len(transcript)} rows)")
                transcript = transcript[: patch["from"]] + patch["rows"]
            last_view = frame
        if predicate(message):
            return message


def status_is(message, name):
    return "view" in message and name in message["view"]["_0"]["status"]


def failed(message):
    return status_is(message, "failed")


hello = await_message(lambda m: "hello" in m, 10, "hello")
if hello["hello"]["_0"]["protocolVersion"] != 1:
    fail(f"unexpected protocol version {hello}")
say(f"hello from pid {hello['hello']['_0']['hostPID']}")
await_message(lambda m: "view" in m, 5, "seed view")
say("seed view received")

send({"start": {}})
started_view = await_message(lambda m: status_is(m, "listening") or failed(m), START_TIMEOUT, "listening")
if failed(started_view):
    fail(f"engine failed to start: {started_view['view']['_0']['status']}")
say("listening")

send({"sendText": {"text": MESSAGES[SCENARIO]}})

if SCENARIO == "reply":
    # A sealed row is not a finished turn: the harness's `result` (turnDone)
    # comes after the last block closes. Back at `listening` is the turn done.
    def reply_complete(message):
        return status_is(message, "listening") and any(
            r["role"] == "assistant" and r["isComplete"] and r["text"].strip() for r in transcript)
    await_message(lambda m: failed(m) or reply_complete(m), REPLY_TIMEOUT, "completed reply")
    if "failed" in last_view.get("status", {}):
        fail(f"engine failed: {last_view['status']}")
    reply = [r["text"] for r in transcript if r["role"] == "assistant"][-1]
    say(f"reply: {reply!r}")
    send({"shutdown": {}})
    expected_reason = "shutdown"
elif SCENARIO == "eof":
    card_view = await_message(lambda m: failed(m) or ("view" in m and m["view"]["_0"]["approvals"]),
                              REPLY_TIMEOUT, "approval card")
    if failed(card_view):
        fail(f"engine failed: {card_view['view']['_0']['status']}")
    card = card_view["view"]["_0"]["approvals"][0]
    say(f"card: {card['title']} — {card['summary']} [{card['requestID'][:8]}]; closing stdin unanswered")
    proc.stdin.close()
    expected_reason = "inputClosed"
else:
    fail(f"unknown scenario {SCENARIO}")

exited = await_message(lambda m: "exited" in m, EXIT_TIMEOUT, "exited")
reason = exited["exited"]["_0"]["reason"]
if reason != expected_reason:
    fail(f"exited with reason {reason}, wanted {expected_reason}")
try:
    code = proc.wait(timeout=EXIT_TIMEOUT)
except subprocess.TimeoutExpired:
    fail("host still running after exited")
say(f"exited({reason}), process status {code}")
sys.exit(0 if code == 0 else 1)
