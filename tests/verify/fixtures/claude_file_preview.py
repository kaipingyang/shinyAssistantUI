#!/usr/bin/env python3
"""Local-only peer for the file-preview gate (0.5.8.9003, LOCAL-016).

It never executes tools, never writes project files and never contacts a
provider. The prompt FILE_TURN replays Read / Edit / Write tool calls against
the synthetic project in AUI_FP_PROJECT (the gate creates the files in their
after-edit state), pauses before the final text so the gate can check the
end-of-turn card is hidden while the reply runs, then finishes.
  claude_file_preview.py --seed-history SESSION_ID  writes the same turn as a
  finished transcript (for the history-reopen check) and exits.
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
PROJECT = Path(os.environ["AUI_FP_PROJECT"]).resolve()
OUTSIDE = Path(os.environ["AUI_FP_OUTSIDE"]).resolve()
PAUSE = float(os.environ.get("AUI_FP_PAUSE", "3"))
if CONFIG.parent != ROOT or ROOT not in PROJECT.parents or not 0 <= PAUSE <= 30:
    raise ValueError("The file-preview peer requires an isolated fixture HOME")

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


def emit(value, live):
    if not live:
        return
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


def assistant(content, live):
    record = persist("assistant", content)
    emit({"type": "assistant", "session_id": SESSION, "uuid": record["uuid"],
          "parent_tool_use_id": None,
          "message": {"role": "assistant", "model": "local-file-preview-peer", "content": content}}, live)


def tool(name, args, result_text, live):
    tool_id = f"toolu_{uuid.uuid4().hex[:20]}"
    # Like the real CLI with partial messages: stream the tool block, then the full message.
    for value in ({"type": "content_block_start", "index": 0,
                   "content_block": {"type": "tool_use", "id": tool_id, "name": name, "input": {}}},
                  {"type": "content_block_delta", "index": 0,
                   "delta": {"type": "input_json_delta", "partial_json": json.dumps(args)}},
                  {"type": "content_block_stop", "index": 0}):
        emit({"type": "stream_event", "session_id": SESSION, "uuid": str(uuid.uuid4()),
              "parent_tool_use_id": None, "event": value}, live)
    assistant([{"type": "tool_use", "id": tool_id, "name": name, "input": args}], live)
    if live:
        time.sleep(0.3)
    content = [{"type": "tool_result", "tool_use_id": tool_id, "content": result_text, "is_error": False}]
    record = persist("user", content)
    emit({"type": "user", "session_id": SESSION, "uuid": record["uuid"],
          "message": {"role": "user", "content": content}}, live)


def numbered(path):
    lines = path.read_text(encoding="utf-8").splitlines()
    return "\n".join(f"{i + 1:6d}\t{line}" for i, line in enumerate(lines))


def file_turn(live):
    app = PROJECT / "R" / "app.R"
    tool("Read", {"file_path": str(app)}, numbered(app), live)
    tool("Edit", {"file_path": str(app), "old_string": "threshold <- 0.5",
                  "new_string": "threshold <- 0.7\nmin_n <- 30"},
         f"The file {app} has been updated.", live)
    for relative in ["R/helpers.R", "www/index.html", "R/mod_a.R", "R/mod_b.R", "R/mod_c.R"]:
        target = PROJECT / relative
        tool("Write", {"file_path": str(target), "content": target.read_text(encoding="utf-8")},
             f"File created successfully at: {target}", live)
    tool("Read", {"file_path": str(OUTSIDE)}, numbered(OUTSIDE), live)
    readme = PROJECT / "README.md"
    tool("Read", {"file_path": str(readme)}, numbered(readme), live)
    if live:
        time.sleep(PAUSE)
    final = "Changed six files. FILE_TURN_DONE"
    emit({"type": "stream_event", "session_id": SESSION, "uuid": str(uuid.uuid4()), "parent_tool_use_id": None,
          "event": {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": final}}}, live)
    assistant([{"type": "text", "text": final}], live)
    emit({"type": "result", "subtype": "success", "session_id": SESSION, "is_error": False,
          "num_turns": 1, "duration_ms": 1, "duration_api_ms": 1, "total_cost_usd": 0,
          "usage": {"input_tokens": 1, "output_tokens": 1}, "stop_reason": "end_turn",
          "result": "FILE_TURN_DONE", "errors": []}, live)


def user(request):
    content = request["message"]["content"]
    if isinstance(content, list):
        content = "".join(part.get("text", "") for part in content)
    if not content.strip().startswith("FILE_TURN"):
        raise ValueError(f"Unexpected synthetic prompt: {content[:80]!r}")
    persist("user", content)
    def run():
        try:
            file_turn(True)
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
        "subtype": "success", "request_id": request["request_id"], "response": response}}, True)


def main():
    if "--version" in sys.argv:
        print("2.1.0 (local file-preview fixture)")
        return
    if "--seed-history" in sys.argv:
        open_session(sys.argv[sys.argv.index("--seed-history") + 1])
        persist("user", "FILE_TURN")
        file_turn(False)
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
