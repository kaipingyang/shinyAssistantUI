#!/usr/bin/env python3
"""Local-only peer for the Edit line-number gate (0.5.8.9059).

It never executes tools and never contacts a provider. One prompt, EDITPATCH:
an Edit call whose tool_use_result has `originalFile: null` and a
`structuredPatch` hunk (shape as Claude Code sends it; synthetic content),
then text. The result record keeps `toolUseResult` in the transcript like the
real CLI, so history can rebuild the hunk.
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
PROJECT = Path(os.environ["AUI_EP_PROJECT"]).resolve()
if CONFIG.parent != ROOT or ROOT not in PROJECT.parents:
    raise ValueError("The Edit patch peer requires an isolated fixture HOME")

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


def persist(role, content, tool_use_result=None):
    global PARENT
    with LOCK:
        record = {
            "type": role, "uuid": str(uuid.uuid4()), "parentUuid": PARENT,
            "sessionId": SESSION, "cwd": str(PROJECT),
            "timestamp": datetime.datetime.now(datetime.timezone.utc).isoformat(),
            "message": {"role": role, "content": content},
        }
        if tool_use_result is not None:
            record["toolUseResult"] = tool_use_result
        PARENT = record["uuid"]
        with TRANSCRIPT.open("a", encoding="utf-8") as output:
            output.write(json.dumps(record, separators=(",", ":")) + "\n")
        return record


def assistant(content):
    record = persist("assistant", content)
    emit({"type": "assistant", "session_id": SESSION, "uuid": record["uuid"],
          "parent_tool_use_id": None,
          "message": {"role": "assistant", "model": "local-edit-patch-peer", "content": content}})


def text(value):
    emit({"type": "stream_event", "session_id": SESSION, "uuid": str(uuid.uuid4()), "parent_tool_use_id": None,
          "event": {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": value}}})
    assistant([{"type": "text", "text": value}])


def start_tool(name, args):
    tool_id = f"toolu_{uuid.uuid4().hex[:20]}"
    for value in ({"type": "content_block_start", "index": 0,
                   "content_block": {"type": "tool_use", "id": tool_id, "name": name, "input": {}}},
                  {"type": "content_block_delta", "index": 0,
                   "delta": {"type": "input_json_delta", "partial_json": json.dumps(args)}},
                  {"type": "content_block_stop", "index": 0}):
        emit({"type": "stream_event", "session_id": SESSION, "uuid": str(uuid.uuid4()),
              "parent_tool_use_id": None, "event": value})
    assistant([{"type": "tool_use", "id": tool_id, "name": name, "input": args}])
    return tool_id


def end_tool(tool_id, content, structured):
    blocks = [{"type": "tool_result", "tool_use_id": tool_id, "content": content}]
    record = persist("user", blocks, structured)
    emit({"type": "user", "session_id": SESSION, "uuid": record["uuid"], "parent_tool_use_id": None,
          "message": {"role": "user", "content": blocks}, "tool_use_result": structured})


OLD = "  y <- 2\n  z <- 3"
NEW = "  y <- 2\n  z <- 3\n  w <- 4\n  v <- 5"


def turn():
    path = str(PROJECT / "demo.R")
    args = {"file_path": path, "old_string": OLD, "new_string": NEW, "replace_all": False}
    edit = start_tool("Edit", args)
    time.sleep(0.3)
    patch = [{"oldStart": 40, "oldLines": 6, "newStart": 40, "newLines": 8,
              "lines": ["  x <- 1", "   y <- 2", "   z <- 3", "+  w <- 4", "+  v <- 5",
                        "  u <- 6", "  t <- 7", "  s <- 8"]}]
    end_tool(edit, f"The file {path} has been updated successfully.",
             {"filePath": path, "oldString": OLD, "newString": NEW, "originalFile": None,
              "structuredPatch": patch, "userModified": False, "replaceAll": False})
    time.sleep(4)  # the gate checks the live card before the turn ends
    text("EDITPATCH_DONE")
    emit({"type": "result", "subtype": "success", "session_id": SESSION, "is_error": False,
          "num_turns": 1, "duration_ms": 1, "duration_api_ms": 1, "total_cost_usd": 0,
          "usage": {"input_tokens": 1, "output_tokens": 1}, "stop_reason": "end_turn",
          "result": "EDITPATCH_DONE", "errors": []})


def user(request):
    content = request["message"]["content"]
    if isinstance(content, list):
        content = "".join(part.get("text", "") for part in content)
    if content.strip() != "EDITPATCH":
        raise ValueError(f"Unexpected synthetic prompt: {content[:80]!r}")
    persist("user", content)

    def run():
        try:
            turn()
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
        print("2.1.346 (local Edit patch fixture)")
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
