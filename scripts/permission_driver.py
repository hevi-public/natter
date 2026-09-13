#!/usr/bin/env python3
"""Drives `natter chat` through one approval round trip.

Fixed sleeps race the prompt (the ask can take 20s to arrive, or 3s), so this
watches stdout instead: send the message, wait for the `[approval]` line,
answer, wait for the reply to settle, quit. Used by verify-permission.sh.
"""
import os
import subprocess
import sys
import threading
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def env(key, default):
    """`NATTER_<key>`, falling back to the pre-8.2 `SPEECHCHAT_<key>` spelling.

    The shell twin of `NatterSupport.ProcessEnvironment.renamed(_:in:)`, with the
    same rule and for the same reason: PR 8.2 renamed every variable this project
    owns, and the old spelling keeps working for one release (ADR 0004) so a
    hand-typed `SPEECHCHAT_HOLD=30 scripts/verify-permission.sh y` does not
    silently do nothing. Presence, not non-emptiness, so `NATTER_X=` can switch
    off a stale `SPEECHCHAT_X`.
    """
    value = os.environ.get("NATTER_" + key)
    if value is None:
        value = os.environ.get("SPEECHCHAT_" + key)
    return default if value is None else value


MESSAGE = env("PROBE_MSG", "")
ANSWER = env("PROBE_ANSWER", "y")
ASK_TIMEOUT = float(env("ASK_TIMEOUT", "60"))
SETTLE = float(env("SETTLE", "25"))
# "0" = this run must NOT be prompted (the second half of the always-allow
# check): send the message, let it settle, quit.
EXPECT_ASK = env("EXPECT_ASK", "1") != "0"
# "voice" answers by SPEAKING through the speakers instead of typing, so the
# whole mic -> STT -> approval path is exercised. Needs --aec off: with voice
# processing on, the engine's own AEC cancels the `say` output and the mic
# hears nothing at all (verified).
ANSWER_MODE = env("ANSWER_MODE", "typed")
# Seconds to sit on the prompt before answering. The point of a hold is the
# "waiting for your approval" cue, which only exists once the ask has been
# parked a while — an instant answer never sees it.
HOLD = float(env("HOLD", "0"))
VOICE_WORD = {"y": "yes", "a": "always allow", "n": "no"}

# --mic toggle starts with the mic gated shut, so room audio cannot barge in
# and deny the pending ask mid-probe. Voice mode passes its own --mic open.
args = [os.path.join(ROOT, ".build/debug/natter"), "chat"]
if "--mic" not in sys.argv[1:]:
    args += ["--mic", "toggle"]
args += sys.argv[1:]
proc = subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                        stderr=subprocess.STDOUT, text=True, bufsize=1, cwd=ROOT)

saw_prompt = threading.Event()
start = time.time()


def pump():
    for line in proc.stdout:
        sys.stdout.write(line)
        sys.stdout.flush()
        if line.startswith("[approval] ") and "(y)es" in line:
            saw_prompt.set()


threading.Thread(target=pump, daemon=True).start()


def send(text):
    try:
        proc.stdin.write(text + "\n")
        proc.stdin.flush()
    except (BrokenPipeError, ValueError):
        pass                       # the chat already exited; nothing to say


time.sleep(4)                      # let the pipeline finish coming up
send(MESSAGE)
if not EXPECT_ASK:
    time.sleep(SETTLE)
    if saw_prompt.is_set():
        print("[driver] UNEXPECTED approval prompt", flush=True)
    send("")
    try:
        proc.wait(timeout=25)
    except subprocess.TimeoutExpired:
        proc.kill()
    sys.exit(1 if saw_prompt.is_set() else 0)
if not saw_prompt.wait(ASK_TIMEOUT):
    print(f"[driver] no approval prompt within {ASK_TIMEOUT:.0f}s", flush=True)
    send("")                       # quit
    proc.wait(timeout=20)
    sys.exit(1)
print(f"[driver] prompt seen at t+{time.time() - start:.1f}s, answering '{ANSWER}'"
      f" ({ANSWER_MODE}) after {HOLD:.0f}s hold", flush=True)
if HOLD:
    time.sleep(HOLD)
if ANSWER_MODE == "voice":
    # Wait out the spoken announcement (and, with --aec off, the 2s echo
    # cooldown that follows it) before talking over it.
    time.sleep(float(env("VOICE_DELAY", "9")))
    subprocess.run(["/usr/bin/say", "-r", "165", VOICE_WORD.get(ANSWER, "yes")])
else:
    send(ANSWER)
time.sleep(SETTLE)
send("")                           # blank line = quit
try:
    proc.wait(timeout=25)
except subprocess.TimeoutExpired:
    proc.kill()
