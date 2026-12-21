#!/usr/bin/env python3
"""Local-only peer for the tool run collapse gate (0.5.8.9052).

It never executes tools and never contacts a provider. Two prompts:

* RUN_PAIR: two failed Bash calls (one "Bash x2 . 2 failed" run), a line of
  text, then a third Bash that keeps running for AUI_TRC_HOLD seconds (20).
* RUN_TRIPLE: two finished Bash calls and a third one, all in one run, the
  third running for AUI_TRC_HOLD seconds.

Every call is written to the transcript, so the turn's final history sync
replaces the live messages like in the addin.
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

ROOT = Path(os.environ["HOME"]).resolve()
CONFIG = Path(os.environ["CLAUDE_CONFIG_DIR"]).resolve()
PROJECT = Path(os.environ["AUI_TRC_PROJECT"]).resolve()
HOLD = float(os.environ.get("AUI_TRC_HOLD", "20"))
if CONFIG.parent != ROOT or ROOT not in PROJECT.parents:
    raise ValueError("The tool run collapse peer requires an isolated fixture HOME")

LOCK = threading.RLock()
SESSION = None
PARENT = None
TRANSCRIPT = None


def open_session(session):
    global SESSION, PARENT, TRANSCRIPT
    SESSION = str(uuid.UUID(session)) if session else str(uuid.uuid4())
    folder = CONFIG / "projects" / re.sub(r"[^a-zA-Z0-9]", "-", str(PROJECT))
    folder.mkdir(parents=True, exist_ok=True)
    TRANSCRIPT = folder / f"{SESSION}.jsonl"
    PARENT = None
    if TRANSCRIPT.exists():
        for line in TRANSCRIPT.read_text(encoding="utf-8").splitlines():
            PARENT = json.loads(line)["uuid"]


def emit(value):
    with LOCK:
        sys.stdout.write(json.dumps(value, separators=(",", ":")) + "\n")
        sys.stdout.flush()


def persist(role, content):
    global PARENT
    with LOCK:
        record = {
            "type": role, "uuid": str(uuid.uuid4()), "parentUuid": PARENT,
            "sessionId": SESSION, "cwd": str(PROJECT),
            "timestamp": datetime.datetime.now(datetime.timezone.utc).isoformat(),
            "message": {"role": role, "content": content},
        }
        PARENT = record["uuid"]
        with TRANSCRIPT.open("a", encoding="utf-8") as output:
            output.write(json.dumps(record, separators=(",", ":")) + "\n")
        return record


def assistant(content):
    record = persist("assistant", content)
    emit({"type": "assistant", "session_id": SESSION, "uuid": record["uuid"],
          "parent_tool_use_id": None,
          "message": {"role": "assistant", "model": "local-tool-run-peer", "content": content}})


def text(value):
    emit({"type": "stream_event", "session_id": SESSION, "uuid": str(uuid.uuid4()), "parent_tool_use_id": None,
          "event": {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": value}}})
    assistant([{"type": "text", "text": value}])


def start_bash(command):
    tool_id = f"toolu_{uuid.uuid4().hex[:20]}"
    args = {"command": command}
    for value in ({"type": "content_block_start", "index": 0,
                   "content_block": {"type": "tool_use", "id": tool_id, "name": "Bash", "input": {}}},
                  {"type": "content_block_delta", "index": 0,
                   "delta": {"type": "input_json_delta", "partial_json": json.dumps(args)}},
                  {"type": "content_block_stop", "index": 0}):
        emit({"type": "stream_event", "session_id": SESSION, "uuid": str(uuid.uuid4()),
              "parent_tool_use_id": None, "event": value})
    assistant([{"type": "tool_use", "id": tool_id, "name": "Bash", "input": args}])
    return tool_id


def end_bash(tool_id, content, is_error):
    blocks = [{"type": "tool_result", "tool_use_id": tool_id, "content": content, "is_error": is_error}]
    record = persist("user", blocks)
    emit({"type": "user", "session_id": SESSION, "uuid": record["uuid"], "parent_tool_use_id": None,
          "message": {"role": "user", "content": blocks}, "tool_use_result": content})


def bash(command, content, is_error=False):
    tool_id = start_bash(command)
    time.sleep(0.2)
    end_bash(tool_id, content, is_error)


def turn(kind):
    if kind == "RUN_PAIR":
        bash("make one # PAIR_ONE", "Exit code 1\nmake: *** [one] Error 1", True)
        bash("make two # PAIR_TWO", "Exit code 1\nmake: *** [two] Error 1", True)
        text("Both builds failed; waiting on the slow check.")
        tail = "sleep 20 # PAIR_SLOW"
    else:
        bash("echo one # TRIPLE_ONE", "one")
        bash("echo two # TRIPLE_TWO", "two")
        tail = "sleep 20 # TRIPLE_SLOW"
    slow = start_bash(tail)
    time.sleep(HOLD)
    end_bash(slow, "slept", False)
    text(f"{kind}_DONE")
    emit({"type": "result", "subtype": "success", "session_id": SESSION, "is_error": False,
          "num_turns": 1, "duration_ms": 1, "duration_api_ms": 1, "total_cost_usd": 0,
          "usage": {"input_tokens": 1, "output_tokens": 1}, "stop_reason": "end_turn",
          "result": f"{kind}_DONE", "errors": []})


def user(request):
    content = request["message"]["content"]
    if isinstance(content, list):
        content = "".join(part.get("text", "") for part in content)
    kind = content.strip()
    if kind not in ("RUN_PAIR", "RUN_TRIPLE"):
        raise ValueError(f"Unexpected synthetic prompt: {content[:80]!r}")
    persist("user", content)

    def run():
        try:
            turn(kind)
        except Exception:
            import traceback
            with (ROOT / "peer-error.log").open("a", encoding="utf-8") as output:
                output.write(traceback.format_exc())
    threading.Thread(target=run, daemon=True).start()


def control(request):
    subtype = request["request"]["subtype"]
    response = {}
    if subtype == "initialize":
        response = {"commands": [], "models": [], "output_styles": []}
    elif subtype == "get_context_usage":
        response = {"totalTokens": 1, "rawMaxTokens": 200000}
    # Other controls (model, permission mode, MCP status, ...) get an empty success.
    emit({"type": "control_response", "response": {
        "subtype": "success", "request_id": request["request_id"], "response": response}})


def main():
    if "--version" in sys.argv:
        print("2.1.346 (local tool run collapse fixture)")
        return
    session = None
    for i, arg in enumerate(sys.argv):
        if arg == "--resume" and i + 1 < len(sys.argv):
            session = sys.argv[i + 1]
        elif arg.startswith("--resume="):
            session = arg.split("=", 1)[1]
    open_session(session)
    for line in sys.stdin:
        request = json.loads(line)
        if request["type"] == "control_request":
            control(request)
        elif request["type"] == "user":
            user(request)
        elif request["type"] != "control_response":
            raise ValueError("Unexpected frame")


if __name__ == "__main__":
    try:
        main()
    except Exception:
        import traceback
        with (ROOT / "peer-error.log").open("a", encoding="utf-8") as output:
            output.write(traceback.format_exc())
        raise
