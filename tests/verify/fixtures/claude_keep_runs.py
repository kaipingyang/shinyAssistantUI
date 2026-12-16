#!/usr/bin/env python3
"""Local-only peer for the keep-runs-on-disconnect gate (Plan 203).

It never executes tools or contacts a provider. Prompts:
  SLOW_STREAM    streams text for ~AUI_KEEP_SECONDS seconds, then finishes.
  SLOW_APPROVAL  asks for one tool approval; after the decision, finishes.
  BG_SHELL       0.5.8.9056: starts a background shell (a real `sleep` child
                 for AUI_BG_SECONDS) and reports it like the CLI: task_started
                 and a background_tasks_changed snapshot; when it ends, a
                 task_notification and an empty snapshot. Its pid is recorded.
  CRON_CREATE    a CronCreate call and its result (job id cronjob1).
  CRON_DELETE    a CronDelete call for cronjob1 and its result.
  EXIT_AFTER     replies, then the process ends by itself with exit code 3.
Every interrupt is recorded in peer-events.jsonl (the gate expects none for
kept replies and one for Stop).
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
BG_SECONDS = float(os.environ.get("AUI_BG_SECONDS", "15"))
if ROOT != Path(os.environ["HOME"]).resolve() or CONFIG.parent != ROOT:
    raise ValueError("The keep-runs peer requires an isolated fixture HOME")
if not 1 <= SECONDS <= 120 or not 1 <= BG_SECONDS <= 120:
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
          "message": {"role": "assistant", "model": "local-keep-peer", "content": content}})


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
    assistant_text("".join(parts) + "SLOW_STREAM_DONE")
    result("SLOW_STREAM_DONE")
    observe("stream_completed")


def tool_call(name, tool_input, output):
    tool_id = f"{SESSION}-{name}-{uuid.uuid4().hex[:8]}"
    block = {"type": "tool_use", "id": tool_id, "name": name, "input": tool_input}
    record = persist("assistant", [block])
    emit({"type": "assistant", "session_id": SESSION, "uuid": record["uuid"],
          "parent_tool_use_id": None,
          "message": {"role": "assistant", "model": "local-keep-peer", "content": [block]}})
    content = [{"type": "tool_result", "tool_use_id": tool_id, "content": output, "is_error": False}]
    record = persist("user", content)
    emit({"type": "user", "session_id": SESSION, "uuid": record["uuid"],
          "message": {"role": "user", "content": content}})
    return tool_id


def snapshot(tasks):
    emit({"type": "system", "subtype": "background_tasks_changed", "session_id": SESSION,
          "uuid": str(uuid.uuid4()), "tasks": tasks})


def background_shell():
    import subprocess
    tool_id = tool_call("Bash", {"command": "sleep", "run_in_background": True},
                        "Command running in background with ID: bgshell1")
    child = subprocess.Popen(["sleep", str(BG_SECONDS)])
    observe("bg_shell_started", pid=child.pid)
    task = {"task_id": "bgshell1", "task_type": "local_bash", "description": "sleep"}
    emit({"type": "system", "subtype": "task_started", "session_id": SESSION,
          "uuid": str(uuid.uuid4()), "task_id": "bgshell1", "tool_use_id": tool_id,
          "description": "sleep", "task_type": "local_bash"})
    snapshot([task])
    assistant_text("BG_SHELL_STARTED")
    result("BG_SHELL_STARTED")

    def finish():
        child.wait()
        emit({"type": "system", "subtype": "task_notification", "session_id": SESSION,
              "uuid": str(uuid.uuid4()), "task_id": "bgshell1", "tool_use_id": tool_id,
              "status": "completed", "summary": "sleep finished", "output_file": ""})
        snapshot([])
        observe("bg_shell_finished", pid=child.pid)

    threading.Thread(target=finish, daemon=True).start()


def exit_after():
    assistant_text("EXIT_AFTER_DONE")
    result("EXIT_AFTER_DONE")

    def leave():
        time.sleep(1)
        observe("exited", code=3)
        os._exit(3)

    threading.Thread(target=leave, daemon=True).start()


def ask_approval():
    global PENDING
    tool_id = f"{SESSION}-keep-approval-tool"
    block = {"type": "tool_use", "id": tool_id, "name": "Bash",
             "input": {"command": "echo synthetic"}}
    record = persist("assistant", [block])
    emit({"type": "assistant", "session_id": SESSION, "uuid": record["uuid"],
          "parent_tool_use_id": None,
          "message": {"role": "assistant", "model": "local-keep-peer", "content": [block]}})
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
    if content not in ("SLOW_STREAM", "SLOW_APPROVAL", "BG_SHELL", "CRON_CREATE",
                       "CRON_DELETE", "EXIT_AFTER"):
        raise ValueError("Unexpected synthetic prompt")
    persist("user", content)
    observe("user", command=content)
    if content == "BG_SHELL":
        background_shell()
    elif content == "CRON_CREATE":
        tool_call("CronCreate", {"cron": "*/5 * * * *", "prompt": "check", "recurring": True},
                  "Scheduled recurring job cronjob1 (every 5 minutes). Session-only.")
        assistant_text("CRON_CREATE_DONE")
        result("CRON_CREATE_DONE")
    elif content == "CRON_DELETE":
        tool_call("CronDelete", {"id": "cronjob1"}, "Cancelled job cronjob1.")
        assistant_text("CRON_DELETE_DONE")
        result("CRON_DELETE_DONE")
    elif content == "EXIT_AFTER":
        exit_after()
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
        print("2.1.0 (local keep-runs fixture)")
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
