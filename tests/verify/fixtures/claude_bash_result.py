#!/usr/bin/env python3
"""Local-only peer for the Bash result gate (0.5.8.9034).

It never executes tools and never contacts a provider. The prompt BASH_TURN
replays tool calls with the result shapes of CLI 2.1.346: the ToolResultBlock
content plus the top-level `tool_use_result` (live) / `toolUseResult`
(transcript):

* BASH_SPLIT: stdout and stderr (structured result also carries bashEditDiff);
* BASH_EMPTY: no output;
* BASH_FAIL: is_error, "Exit code 2" content, structured result is a string;
* BASH_BLOCKS: content is a text-block array, no structured result;
* a Read and a Grep whose structured results are objects.
  claude_bash_result.py --seed-history SESSION_ID  writes the same turn as a
  finished transcript (for the history check) and exits.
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
PROJECT = Path(os.environ["AUI_BR_PROJECT"]).resolve()
if CONFIG.parent != ROOT or ROOT not in PROJECT.parents:
    raise ValueError("The Bash result peer requires an isolated fixture HOME")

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


def persist(role, content, structured=None):
    global PARENT
    with LOCK:
        record = {
            "type": role, "uuid": str(uuid.uuid4()), "parentUuid": PARENT,
            "sessionId": SESSION, "cwd": str(PROJECT),
            "timestamp": datetime.datetime.now(datetime.timezone.utc).isoformat(),
            "message": {"role": role, "content": content},
        }
        if structured is not None:
            record["toolUseResult"] = structured
        PARENT = record["uuid"]
        with TRANSCRIPT.open("a", encoding="utf-8") as output:
            output.write(json.dumps(record, separators=(",", ":")) + "\n")
        return record


def assistant(content, live):
    record = persist("assistant", content)
    emit({"type": "assistant", "session_id": SESSION, "uuid": record["uuid"],
          "parent_tool_use_id": None,
          "message": {"role": "assistant", "model": "local-bash-result-peer", "content": content}}, live)


def tool(name, args, content, structured, live, is_error=False):
    tool_id = f"toolu_{uuid.uuid4().hex[:20]}"
    for value in ({"type": "content_block_start", "index": 0,
                   "content_block": {"type": "tool_use", "id": tool_id, "name": name, "input": {}}},
                  {"type": "content_block_delta", "index": 0,
                   "delta": {"type": "input_json_delta", "partial_json": json.dumps(args)}},
                  {"type": "content_block_stop", "index": 0}):
        emit({"type": "stream_event", "session_id": SESSION, "uuid": str(uuid.uuid4()),
              "parent_tool_use_id": None, "event": value}, live)
    assistant([{"type": "tool_use", "id": tool_id, "name": name, "input": args}], live)
    if live:
        time.sleep(0.2)
    blocks = [{"type": "tool_result", "tool_use_id": tool_id, "content": content, "is_error": is_error}]
    record = persist("user", blocks, structured)
    frame = {"type": "user", "session_id": SESSION, "uuid": record["uuid"],
             "parent_tool_use_id": None, "message": {"role": "user", "content": blocks}}
    if structured is not None:
        frame["tool_use_result"] = structured
    emit(frame, live)
    # Text between the calls keeps every Bash card in its own run.
    text(f"after {args.get('description') or name}", live)


def text(value, live):
    emit({"type": "stream_event", "session_id": SESSION, "uuid": str(uuid.uuid4()), "parent_tool_use_id": None,
          "event": {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": value}}}, live)
    assistant([{"type": "text", "text": value}], live)


def bash_result(stdout, stderr="", **extra):
    value = {"stdout": stdout, "stderr": stderr, "interrupted": False, "isImage": False,
             "noOutputExpected": False}
    value.update(extra)
    return value


def bash_turn(live):
    app = PROJECT / "R" / "app.R"
    tool("Bash", {"command": "Rscript check.R # BASH_SPLIT", "description": "split"},
         "check line 1\ncheck line 2\nWarning: STDERR_MARK",
         bash_result("check line 1\ncheck line 2", "Warning: STDERR_MARK",
                     bashEditDiff={"filePath": str(app), "structuredPatch": []}), live)
    tool("Bash", {"command": "true # BASH_EMPTY", "description": "empty"},
         "(Bash completed with no output)", bash_result("", noOutputExpected=True), live)
    tool("Bash", {"command": "ls nope # BASH_FAIL", "description": "fail"},
         "Exit code 2\nls: cannot access 'nope': No such file or directory",
         "Error: Exit code 2\nls: cannot access 'nope': No such file or directory", live, is_error=True)
    tool("Bash", {"command": "echo blocks # BASH_BLOCKS", "description": "blocks"},
         [{"type": "text", "text": "BLOCK_OUTPUT"}], None, live)
    numbered = "     1\tlibrary(shiny)\n     2\tthreshold <- 0.5"
    tool("Read", {"file_path": str(app)}, numbered,
         {"type": "text", "file": {"filePath": str(app), "content": "library(shiny)\nthreshold <- 0.5",
                                   "numLines": 2, "startLine": 1, "totalLines": 2}}, live)
    tool("Grep", {"pattern": "threshold", "path": str(PROJECT)}, "Found 1 file\nR/app.R",
         {"mode": "files_with_matches", "filenames": ["R/app.R"], "numFiles": 1}, live)
    final = "Ran the commands. BASH_TURN_DONE"
    text(final, live)
    emit({"type": "result", "subtype": "success", "session_id": SESSION, "is_error": False,
          "num_turns": 1, "duration_ms": 1, "duration_api_ms": 1, "total_cost_usd": 0,
          "usage": {"input_tokens": 1, "output_tokens": 1}, "stop_reason": "end_turn",
          "result": "BASH_TURN_DONE", "errors": []}, live)


def user(request):
    content = request["message"]["content"]
    if isinstance(content, list):
        content = "".join(part.get("text", "") for part in content)
    if not content.strip().startswith("BASH_TURN"):
        raise ValueError(f"Unexpected synthetic prompt: {content[:80]!r}")
    persist("user", content)

    def run():
        try:
            bash_turn(True)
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
        print("2.1.346 (local Bash result fixture)")
        return
    if "--seed-history" in sys.argv:
        open_session(sys.argv[sys.argv.index("--seed-history") + 1])
        persist("user", "BASH_TURN")
        bash_turn(False)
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
