#!/usr/bin/env python3
"""Local-only peer for the CLI-initiated-turn gate (verify_cli_initiated_turns.R).

It never executes tools or contacts a provider. Prompt:
  START_MONITOR  starts a (synthetic) Monitor, ends the turn, then after
                 AUI_CLI_DELAY seconds starts a NEW turn by itself, as the real
                 CLI does on a <task-notification>: a Bash tool call that runs
                 for AUI_CLI_HOLD seconds, then a closing text and a Result.
  START_QUESTION starts a (synthetic) background sub-agent, ends the turn, then
                 after AUI_CLI_DELAY seconds the sub-agent's completion
                 notification starts a NEW turn that asks an AskUserQuestion
                 and waits (at most AUI_CLI_HOLD seconds) for the answer.
  QUEUED_MSG     a plain text turn (QUEUED_REPLY); the gate sends it while the
                 CLI-initiated turn runs, so it must arrive after that turn.
An interrupt during the CLI-initiated turn ends it with an error Result, as the
real CLI does.
Message shapes mirror the real CLI transcript (types only): the notification
is a user row in the transcript, the turn streams events, assistant rows and a
Result, and no user send precedes it.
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

ROOT = Path(os.environ["AUI_CLI_ROOT"]).resolve()
CONFIG = Path(os.environ["CLAUDE_CONFIG_DIR"]).resolve()
DELAY = float(os.environ.get("AUI_CLI_DELAY", "2"))
HOLD = float(os.environ.get("AUI_CLI_HOLD", "12"))
if ROOT != Path(os.environ["HOME"]).resolve() or CONFIG.parent != ROOT:
    raise ValueError("The CLI-initiated peer requires an isolated fixture HOME")
if not (0 <= DELAY <= 30 and 1 <= HOLD <= 120):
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
INTERRUPTED = threading.Event()
PARENT = None
QUESTION = None
ANSWERED = threading.Event()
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


def persist(role, content, **extra):
    global PARENT
    with LOCK:
        record = {
            "type": role, "uuid": str(uuid.uuid4()), "parentUuid": PARENT,
            "sessionId": SESSION, "cwd": str(ROOT),
            "timestamp": datetime.datetime.now(datetime.timezone.utc).isoformat(),
            "message": {"role": role, "content": content},
        }
        record.update(extra)
        PARENT = record["uuid"]
        with TRANSCRIPT.open("a", encoding="utf-8") as output:
            output.write(json.dumps(record, separators=(",", ":")) + "\n")
        return record


def stream(event):
    emit({"type": "stream_event", "session_id": SESSION, "uuid": str(uuid.uuid4()),
          "parent_tool_use_id": None, "event": event})


def assistant(content):
    record = persist("assistant", content)
    emit({"type": "assistant", "session_id": SESSION, "uuid": record["uuid"],
          "parent_tool_use_id": None,
          "message": {"role": "assistant", "model": "local-cli-peer", "content": content}})


def tool_result(tool_id, text):
    content = [{"type": "tool_result", "tool_use_id": tool_id, "content": text,
                "is_error": False}]
    record = persist("user", content)
    emit({"type": "user", "session_id": SESSION, "uuid": record["uuid"],
          "parent_tool_use_id": None, "message": {"role": "user", "content": content}})


def result(value):
    emit({"type": "result", "subtype": "success", "session_id": SESSION, "is_error": False,
          "num_turns": 1, "duration_ms": 1, "duration_api_ms": 1, "total_cost_usd": 0,
          "usage": {"input_tokens": 1, "output_tokens": 1}, "stop_reason": "end_turn",
          "result": value, "errors": []})


def text_turn(text):
    stream({"type": "message_start", "message": {"role": "assistant", "content": []}})
    stream({"type": "content_block_delta", "index": 0,
            "delta": {"type": "text_delta", "text": text}})
    assistant([{"type": "text", "text": text}])


def cli_initiated_turn():
    if STOP.wait(DELAY):
        return
    # The Monitor event reaches the CLI as a task notification; it starts a
    # turn by itself. The notification row is in the transcript only.
    persist("user", "<task-notification>\n<task-id>monitor-1</task-id>\n"
            "<status>event</status>\n</task-notification>",
            origin={"kind": "task-notification", "producer": "session-task"})
    observe("cli_turn_started")
    tool_id = f"toolu_{uuid.uuid4().hex[:20]}"
    stream({"type": "message_start", "message": {"role": "assistant", "content": []}})
    assistant([{"type": "tool_use", "id": tool_id, "name": "Bash",
                "input": {"command": "echo CLI_TURN_TOOL", "description": "CLI_TURN_TOOL"}}])
    if STOP.wait(HOLD):
        observe("cli_turn_interrupted")
        if INTERRUPTED.is_set():
            emit({"type": "result", "subtype": "error_during_execution", "session_id": SESSION,
                  "is_error": True, "num_turns": 1, "duration_ms": 1, "duration_api_ms": 1,
                  "total_cost_usd": 0, "usage": {"input_tokens": 1, "output_tokens": 1},
                  "stop_reason": None, "result": "", "errors": []})
        return
    tool_result(tool_id, "CLI_TURN_TOOL_OUTPUT")
    text_turn("CLI_TURN_DONE")
    result("CLI_TURN_DONE")
    observe("cli_turn_completed")


def start_monitor():
    tool_id = f"toolu_{uuid.uuid4().hex[:20]}"
    stream({"type": "message_start", "message": {"role": "assistant", "content": []}})
    assistant([{"type": "tool_use", "id": tool_id, "name": "Monitor",
                "input": {"command": "tail -f synthetic.log", "description": "synthetic"}}])
    tool_result(tool_id, "Monitor started (task monitor-1).")
    text_turn("MONITOR_STARTED")
    result("MONITOR_STARTED")
    observe("monitor_started")
    threading.Thread(target=cli_initiated_turn, daemon=True).start()


def question_turn():
    global QUESTION
    if STOP.wait(DELAY):
        return
    persist("user", "<task-notification>\n<task-id>agent-1</task-id>\n"
            "<status>completed</status>\n<summary>Agent \"Helper\" finished</summary>\n"
            "<result>RAW_NOTICE_RESULT</result>\n</task-notification>",
            origin={"kind": "task-notification", "producer": "session-task"})
    observe("question_turn_started")
    tool_id = f"toolu_{uuid.uuid4().hex[:20]}"
    question = {"questions": [{"question": "PICK_ONE?", "header": "Pick", "multiSelect": False,
                               "options": [{"label": "OptA", "description": "first"},
                                           {"label": "OptB", "description": "second"}]}]}
    stream({"type": "message_start", "message": {"role": "assistant", "content": []}})
    assistant([{"type": "text", "text": "QUESTION_INTRO"},
               {"type": "tool_use", "id": tool_id, "name": "AskUserQuestion", "input": question}])
    QUESTION = {"request_id": f"permission-{uuid.uuid4()}", "tool_id": tool_id}
    emit({"type": "control_request", "request_id": QUESTION["request_id"],
          "request": {"subtype": "can_use_tool", "tool_name": "AskUserQuestion",
                      "tool_use_id": tool_id, "input": question}})
    observe("question_asked")
    if not ANSWERED.wait(HOLD):
        observe("question_unanswered")
    tool_result(tool_id, "User answered." if QUESTION.get("allowed") else "No answer.")
    text_turn("QUESTION_TURN_DONE")
    result("QUESTION_TURN_DONE")
    observe("question_turn_completed")


def start_subagent():
    tool_id = f"toolu_{uuid.uuid4().hex[:20]}"
    stream({"type": "message_start", "message": {"role": "assistant", "content": []}})
    assistant([{"type": "tool_use", "id": tool_id, "name": "Agent",
                "input": {"description": "synthetic", "prompt": "synthetic",
                          "run_in_background": True}}])
    tool_result(tool_id, "Async agent launched (agent-1).")
    text_turn("SUBAGENT_STARTED")
    result("SUBAGENT_STARTED")
    observe("subagent_started")
    threading.Thread(target=question_turn, daemon=True).start()


def decision(request):
    response = request["response"]
    if QUESTION is None or response.get("request_id") != QUESTION["request_id"]:
        return
    allowed = (response.get("response") or {}).get("behavior") == "allow"
    QUESTION["allowed"] = allowed
    observe("question_decided", allowed=allowed)
    ANSWERED.set()


def user(request):
    content = request["message"]["content"]
    if isinstance(content, list):
        content = "".join(part.get("text", "") for part in content)
    if content not in ("START_MONITOR", "START_QUESTION", "QUEUED_MSG"):
        raise ValueError("Unexpected synthetic prompt")
    persist("user", content)
    observe("user", command=content)
    if content == "QUEUED_MSG":
        text_turn("QUEUED_REPLY")
        result("QUEUED_REPLY")
        return
    target = start_monitor if content == "START_MONITOR" else start_subagent
    threading.Thread(target=target, daemon=True).start()


def control(request):
    subtype = request["request"]["subtype"]
    response = {}
    if subtype == "initialize":
        response = {"commands": [], "models": [], "output_styles": []}
    elif subtype == "get_context_usage":
        response = {"totalTokens": 1, "rawMaxTokens": 200000}
    elif subtype == "interrupt":
        observe("interrupt")
        INTERRUPTED.set()
        STOP.set()
    else:
        # Other controls are answered with an empty success (an unknown control
        # left unanswered makes the SDK end the process).
        observe("control", subtype=subtype)
    emit({"type": "control_response", "response": {
        "subtype": "success", "request_id": request["request_id"], "response": response}})


def main():
    if "--version" in sys.argv:
        print("2.1.0 (local CLI-initiated fixture)")
        return
    observe("connected", pid=os.getpid())
    for line in sys.stdin:
        request = json.loads(line)
        if request["type"] == "control_request":
            control(request)
        elif request["type"] == "user":
            user(request)
        elif request["type"] == "control_response":
            decision(request)
        else:
            raise ValueError("Unexpected frame")


if __name__ == "__main__":
    try:
        main()
    finally:
        STOP.set()
        ANSWERED.set()
        if "--version" not in sys.argv:
            observe("exited")
