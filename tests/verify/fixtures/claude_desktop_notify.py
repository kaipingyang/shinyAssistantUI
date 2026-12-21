#!/usr/bin/env python3
"""Local-only peer for the desktop-notification gate (Plan 214).

Derived from claude_keep_runs.py. It never executes tools or contacts a
provider. Prompts:
  QUICK_REPLY    answers at once with a two-line reply.
  FAIL_REPLY     ends the turn with an error result.
  SLOW_STREAM    streams text for ~AUI_KEEP_SECONDS seconds, then finishes
                 (waits while ROOT/hold_stream exists, at most 60 s).
  SLOW_APPROVAL  asks for one tool approval; after the decision, finishes.
  LATE_APPROVAL  the same, 3 s later (so the gate can hide the page first).
"""

import datetime
import json
import os
from pathlib import Path
import re
import sys
import threading
import time
import uuid

ROOT = Path(os.environ["AUI_KEEP_ROOT"]).resolve()
CONFIG = Path(os.environ["CLAUDE_CONFIG_DIR"]).resolve()
SECONDS = float(os.environ.get("AUI_KEEP_SECONDS", "20"))
if ROOT != Path(os.environ["HOME"]).resolve() or CONFIG.parent != ROOT:
    raise ValueError("The desktop-notify peer requires an isolated fixture HOME")
if not 1 <= SECONDS <= 120:
    raise ValueError("Invalid bounded workload")

SESSION = None
for i, arg in enumerate(sys.argv):
    if arg == "--resume" and i + 1 < len(sys.argv):
        SESSION = sys.argv[i + 1]
    elif arg.startswith("--resume="):
        SESSION = arg.split("=", 1)[1]
SESSION = str(uuid.UUID(SESSION)) if SESSION else str(uuid.uuid4())
TRANSCRIPT = CONFIG / "projects" / re.sub(r"[^a-zA-Z0-9]", "-", str(ROOT))
TRANSCRIPT.mkdir(parents=True, exist_ok=True)
TRANSCRIPT = TRANSCRIPT / f"{SESSION}.jsonl"
LOCK = threading.RLock()
STOP = threading.Event()
PENDING = None
PARENT = None
if TRANSCRIPT.exists():
    for line in TRANSCRIPT.read_text(encoding="utf-8").splitlines():
        PARENT = json.loads(line)["uuid"]


def emit(value):
    with LOCK:
        sys.stdout.write(json.dumps(value, separators=(",", ":")) + "\n")
        sys.stdout.flush()


def observe(kind, **values):
    value = dict(kind=kind, session=SESSION, at=time.time(), **values)
    with LOCK, (ROOT / "peer-events.jsonl").open("a", encoding="utf-8") as output:
        output.write(json.dumps(value, separators=(",", ":")) + "\n")


def persist(role, content):
    global PARENT
    with LOCK:
        record = {
            "type": role, "uuid": str(uuid.uuid4()), "parentUuid": PARENT,
            "sessionId": SESSION, "cwd": str(ROOT),
            "timestamp": datetime.datetime.now(datetime.timezone.utc).isoformat(),
            "message": {"role": role, "content": content},
        }
        PARENT = record["uuid"]
        with TRANSCRIPT.open("a", encoding="utf-8") as output:
            output.write(json.dumps(record, separators=(",", ":")) + "\n")
        return record


def delta(text):
    emit({"type": "stream_event", "session_id": SESSION, "uuid": str(uuid.uuid4()),
          "parent_tool_use_id": None,
          "event": {"type": "content_block_delta", "index": 0,
                    "delta": {"type": "text_delta", "text": text}}})


def assistant_text(text):
    content = [{"type": "text", "text": text}]
    record = persist("assistant", content)
    emit({"type": "assistant", "session_id": SESSION, "uuid": record["uuid"],
          "parent_tool_use_id": None,
          "message": {"role": "assistant", "model": "local-notify-peer", "content": content}})


def result(value="", error=False):
    emit({"type": "result", "subtype": "error_during_execution" if error else "success",
          "session_id": SESSION, "is_error": error, "num_turns": 1, "duration_ms": 1,
          "duration_api_ms": 1, "total_cost_usd": 0,
          "usage": {"input_tokens": 1, "output_tokens": 1}, "stop_reason": "end_turn",
          "result": value, "errors": ["Synthetic failure"] if error else []})


def slow_stream():
    observe("stream_started")
    parts = []
    steps = max(4, int(SECONDS * 2))
    for index in range(steps):
        if STOP.wait(0.5):
            observe("stream_interrupted", step=index)
            result("Interrupted", error=True)
            return
        text = f"PART_{index:02d} "
        parts.append(text)
        delta(text)
    # The gate holds the end of the reply with ROOT/hold_stream until it has hidden
    # the page (deterministic "the reply ends while hidden"); bounded to 60 s.
    hold = ROOT / "hold_stream"
    deadline = time.monotonic() + 60
    while hold.exists() and time.monotonic() < deadline:
        if STOP.wait(0.1):
            observe("stream_interrupted", step=len(parts))
            result("Interrupted", error=True)
            return
    assistant_text("".join(parts) + "SLOW_STREAM_DONE")
    result("SLOW_STREAM_DONE")
    observe("stream_completed")


def ask_approval():
    global PENDING
    tool_id = f"{SESSION}-keep-approval-tool"
    block = {"type": "tool_use", "id": tool_id, "name": "Bash",
             "input": {"command": "echo synthetic"}}
    record = persist("assistant", [block])
    emit({"type": "assistant", "session_id": SESSION, "uuid": record["uuid"],
          "parent_tool_use_id": None,
          "message": {"role": "assistant", "model": "local-notify-peer", "content": [block]}})
    PENDING = {"request_id": f"permission-{uuid.uuid4()}", "tool_id": tool_id}
    emit({"type": "control_request", "request_id": PENDING["request_id"],
          "request": {"subtype": "can_use_tool", "tool_name": "Bash", "tool_use_id": tool_id,
                      "input": {"command": "echo synthetic"},
                      "title": "Kept approval", "description": "Synthetic; nothing runs."}})
    observe("permission_opened")


def decision(request):
    global PENDING
    response = request["response"]
    if PENDING is None or response["request_id"] != PENDING["request_id"]:
        raise ValueError("Unexpected approval response")
    pending, PENDING = PENDING, None
    allowed = response["response"]["behavior"] == "allow"
    observe("permission_decided", allowed=allowed)
    content = [{"type": "tool_result", "tool_use_id": pending["tool_id"],
                "content": "APPROVED_RESULT" if allowed else "Denied", "is_error": not allowed}]
    record = persist("user", content)
    emit({"type": "user", "session_id": SESSION, "uuid": record["uuid"],
          "message": {"role": "user", "content": content}})
    if allowed:
        assistant_text("KEPT_APPROVAL_DONE")
    result("KEPT_APPROVAL_DONE" if allowed else "Denied", error=not allowed)


def user(request):
    content = request["message"]["content"]
    if isinstance(content, list):
        content = "".join(part.get("text", "") for part in content)
    if content not in ("QUICK_REPLY", "FAIL_REPLY", "SLOW_STREAM", "SLOW_APPROVAL", "LATE_APPROVAL"):
        raise ValueError("Unexpected synthetic prompt")
    persist("user", content)
    observe("user", command=content)
    if content == "QUICK_REPLY":
        delta("QUICK_DONE first line")
        assistant_text("QUICK_DONE first line\nsecond line")
        result("QUICK_DONE")
    elif content == "FAIL_REPLY":
        # A short delay so the gate can hide the page first.
        threading.Timer(3.0, lambda: result("Synthetic failure", error=True)).start()
    elif content == "LATE_APPROVAL":
        threading.Timer(3.0, ask_approval).start()
    elif content == "SLOW_STREAM":
        threading.Thread(target=slow_stream, daemon=True).start()
    else:
        ask_approval()


def control(request):
    subtype = request["request"]["subtype"]
    response = {}
    if subtype == "initialize":
        response = {"commands": [], "models": [], "output_styles": []}
    elif subtype == "get_context_usage":
        response = {"totalTokens": 1, "rawMaxTokens": 200000}
    elif subtype == "interrupt":
        observe("interrupt")
        STOP.set()
    else:
        # Other controls (model, permission mode, MCP status, ...) are answered
        # with an empty success, like a CLI with nothing to report.
        observe("control", subtype=subtype)
    emit({"type": "control_response", "response": {
        "subtype": "success", "request_id": request["request_id"], "response": response}})


def main():
    if "--version" in sys.argv:
        print("2.1.0 (local desktop-notify fixture)")
        return
    observe("connected", pid=os.getpid())
    for line in sys.stdin:
        request = json.loads(line)
        if request["type"] == "control_request":
            control(request)
        elif request["type"] == "control_response":
            decision(request)
        elif request["type"] == "user":
            user(request)
        else:
            raise ValueError("Unexpected frame")


if __name__ == "__main__":
    try:
        main()
    finally:
        STOP.set()
        # Plan 204: the idle-reclaim gate checks that a closed CLI really ends.
        if "--version" not in sys.argv:
            observe("exited")
