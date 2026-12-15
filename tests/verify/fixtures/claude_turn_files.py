#!/usr/bin/env python3
"""Local-only peer for the turn files gate (0.5.8.9020).

Replays one turn against the synthetic git project in AUI_TF_PROJECT and makes
the file changes itself (it never runs a real tool and never contacts a
provider):

* TURN_FILES: Edit R/app.R and Write R/new.R (the peer applies both), a Bash
  call during which the peer rewrites the tracked R/utils.R (a "command"
  change), a background Agent (subagent_type test-writer) launched, then the
  reply text with inline references and the Result. After the Result the agent's
  parented Write of tests/test-new.R arrives (task log path), its task
  notification, and a follow-up text + Result, in the frame order of CLI 2.1.346.
* TURN_SLOW: Edit R/app.R and a Bash call that rewrites R/utils.R again (the
  gate makes git slow for this one).
* TURN_LONG (0.5.8.9033): Edit one file outside the project with a long absolute
  path under the fixture HOME (AUI_TF_LONG_FILE, created by the gate); no Bash.
* TURN_PNG (0.5.8.9041): a Bash call during which the peer writes docs/x.png
  (binary, in the folder the project's .gitignore ignores) and newdir/report.csv
  (a new untracked folder), then a reply naming both and R/old.R.
"""

import json
import os
from pathlib import Path
import sys
import threading
import time
import uuid

ROOT = Path(os.environ["HOME"]).resolve()
CONFIG = Path(os.environ["CLAUDE_CONFIG_DIR"]).resolve()
PROJECT = Path(os.environ["AUI_TF_PROJECT"]).resolve()
STEP = float(os.environ.get("AUI_TF_STEP", "0.4"))
if CONFIG.parent != ROOT or ROOT not in PROJECT.parents:
    raise ValueError("The turn files peer requires an isolated fixture HOME")

LOCK = threading.RLock()
SESSION = str(uuid.uuid4())
AGENT_ID = "a7f1e2d3c4b5a6978"


def emit(value):
    with LOCK:
        sys.stdout.write(json.dumps(value, separators=(",", ":")) + "\n")
        sys.stdout.flush()


def stream(event):
    emit({"type": "stream_event", "session_id": SESSION, "uuid": str(uuid.uuid4()),
          "parent_tool_use_id": None, "event": event})


def assistant(content, parent=None, agent=None):
    value = {"type": "assistant", "session_id": SESSION, "uuid": str(uuid.uuid4()),
             "parent_tool_use_id": parent,
             "message": {"role": "assistant", "model": "local-turn-files-peer", "content": content}}
    if agent:
        value["agent_id"] = agent
    emit(value)


def text(value):
    stream({"type": "content_block_start", "index": 0, "content_block": {"type": "text", "text": ""}})
    stream({"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": value}})
    stream({"type": "content_block_stop", "index": 0})
    assistant([{"type": "text", "text": value}])


def tool_use(tool_id, name, args, parent=None, agent=None):
    if parent is None:
        stream({"type": "content_block_start", "index": 0,
                "content_block": {"type": "tool_use", "id": tool_id, "name": name, "input": {}}})
        stream({"type": "content_block_delta", "index": 0,
                "delta": {"type": "input_json_delta", "partial_json": json.dumps(args)}})
        stream({"type": "content_block_stop", "index": 0})
    assistant([{"type": "tool_use", "id": tool_id, "name": name, "input": args}], parent, agent)


def tool_result(tool_id, value, parent=None, agent=None, structured=None):
    frame = {"type": "user", "session_id": SESSION, "uuid": str(uuid.uuid4()),
             "parent_tool_use_id": parent,
             "message": {"role": "user", "content": [
                 {"type": "tool_result", "tool_use_id": tool_id, "content": value, "is_error": False}]}}
    if agent:
        frame["agent_id"] = agent
    if structured is not None:
        frame["tool_use_result"] = structured
    emit(frame)


def system(subtype, **fields):
    emit(dict(type="system", subtype=subtype, session_id=SESSION, uuid=str(uuid.uuid4()), **fields))


def result(value):
    emit({"type": "result", "subtype": "success", "session_id": SESSION, "is_error": False,
          "num_turns": 1, "duration_ms": 1, "duration_api_ms": 1, "total_cost_usd": 0,
          "usage": {"input_tokens": 1, "output_tokens": 1}, "stop_reason": "end_turn",
          "result": value, "errors": []})


def init():
    system("init", cwd=str(PROJECT), tools=["Agent", "Bash", "Edit", "Write"], model="local-turn-files-peer",
           permissionMode="bypassPermissions")


def call_id():
    return f"toolu_{uuid.uuid4().hex[:20]}"


def edit(path, old, new):
    target = PROJECT / path
    content = target.read_text(encoding="utf-8")
    if old not in content:
        raise ValueError(f"{old!r} not in {path}")
    target.write_text(content.replace(old, new, 1), encoding="utf-8")
    tid = call_id()
    tool_use(tid, "Edit", {"file_path": str(target), "old_string": old, "new_string": new})
    time.sleep(STEP)
    tool_result(tid, f"The file {target} has been updated successfully.")


def write(path, content, parent=None, agent=None):
    target = PROJECT / path
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(content, encoding="utf-8")
    tid = call_id()
    tool_use(tid, "Write", {"file_path": str(target), "content": content}, parent, agent)
    time.sleep(STEP)
    tool_result(tid, f"File created successfully at: {target}", parent, agent)


def bash(command, change):
    tid = call_id()
    tool_use(tid, "Bash", {"command": command, "description": "Restyle the helpers"})
    time.sleep(STEP)
    change()
    time.sleep(STEP)
    tool_result(tid, "done", structured={"stdout": "done", "stderr": "", "interrupted": False,
                                         "isImage": False, "noOutputExpected": False})


def restyle(lines):
    def change():
        (PROJECT / "R" / "utils.R").write_text("\n".join(lines) + "\n", encoding="utf-8")
    return change


AGENT_CALL = call_id()
AGENT_TASK = {"task_id": AGENT_ID, "run_id": "r2", "task_type": "local_agent",
              "subagent_type": "test-writer", "description": "Write the tests", "start_time": 2}


def agent_run():
    time.sleep(STEP * 3)
    write("tests/test-new.R", "test_that(\"new\", {\n  expect_true(TRUE)\n})\n", AGENT_CALL, AGENT_ID)
    system("task_progress", task_id=AGENT_ID, run_id="r2", tool_use_id=AGENT_CALL,
           description="Writing tests", subagent_type="test-writer",
           usage={"total_tokens": 1, "tool_uses": 1, "duration_ms": 1}, last_tool_name="Write")
    time.sleep(STEP)
    assistant([{"type": "text", "text": "AGENT_TESTS_WRITTEN"}], AGENT_CALL, AGENT_ID)
    system("task_updated", task_id=AGENT_ID, run_id="r2", patch={"status": "completed", "end_time": 4})
    system("task_notification", task_id=AGENT_ID, run_id="r2", tool_use_id=AGENT_CALL, status="completed",
           output_file=str(ROOT / "agent-output.jsonl"), summary="AGENT_TESTS_WRITTEN")
    system("background_tasks_changed", tasks=[])
    init()
    text("AGENT_REPORTED")
    result("AGENT_REPORTED")


def turn_files():
    init()
    edit("R/app.R", "threshold <- 0.5", "threshold <- 0.7\nmin_n <- 30")
    write("R/new.R", "new_helper <- function() {\n  TRUE\n}\n")
    bash("Rscript -e 'styler::style_file(\"R/utils.R\")'", restyle(["a <- 10", "c <- 3"]))
    tool_use(AGENT_CALL, "Agent", {"description": "Write the tests", "subagent_type": "test-writer",
                                   "prompt": "Write tests for new.R.", "run_in_background": True})
    system("background_tasks_changed", tasks=[AGENT_TASK])
    system("task_started", task_id=AGENT_ID, run_id="r2", tool_use_id=AGENT_CALL, description="Write the tests",
           subagent_type="test-writer", is_backgrounded=True, spawn_depth=1, task_type="local_agent",
           prompt="Write tests for new.R.")
    tool_result(AGENT_CALL, [{"type": "text", "text": "Async agent launched successfully."}],
                structured={"isAsync": True, "status": "async_launched", "agentId": AGENT_ID,
                            "description": "Write the tests"})
    text("Changed `R/app.R` and added `R/new.R`. The settings come from `R/old.R`; "
         "`nope/missing.R` does not exist. TURN_FILES_DONE")
    result("TURN_FILES_DONE")
    agent_run()


def turn_long():
    target = Path(os.environ["AUI_TF_LONG_FILE"]).resolve()
    if ROOT not in target.parents or PROJECT in target.parents:
        raise ValueError("The long-path file must be under the fixture HOME, outside the project")
    content = target.read_text(encoding="utf-8")
    target.write_text(content.replace("old line", "new line", 1), encoding="utf-8")
    init()
    tid = call_id()
    tool_use(tid, "Edit", {"file_path": str(target), "old_string": "old line", "new_string": "new line"})
    time.sleep(STEP)
    tool_result(tid, f"The file {target} has been updated successfully.")
    text("Updated the memory note. TURN_LONG_DONE")
    result("TURN_LONG_DONE")


def turn_slow():
    init()
    edit("R/app.R", "min_n <- 30", "min_n <- 40")
    bash("make style", restyle(["a <- 11", "c <- 3", "d <- 4"]))
    text("Restyled again. TURN_SLOW_DONE")
    result("TURN_SLOW_DONE")


PNG = bytes([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0x0D]) + b"IHDR" + bytes(64)


def write_outputs():
    (PROJECT / "docs").mkdir(exist_ok=True)
    (PROJECT / "docs" / "x.png").write_bytes(PNG)
    (PROJECT / "newdir").mkdir(exist_ok=True)
    (PROJECT / "newdir" / "report.csv").write_text("a,b\n1,2\n", encoding="utf-8")


def turn_png():
    init()
    bash("Rscript -e 'png(\"docs/x.png\"); plot(1); dev.off()' && mkdir -p newdir && "
         "printf 'a,b\\n1,2\\n' > newdir/report.csv", write_outputs)
    text("Saved the plot to `docs/x.png` and the table to `newdir/report.csv`; "
         "the settings stay in `R/old.R`. TURN_PNG_DONE")
    result("TURN_PNG_DONE")


def user(request):
    content = request["message"]["content"]
    if isinstance(content, list):
        content = "".join(part.get("text", "") for part in content)
    content = content.strip()
    if content.startswith("TURN_FILES"):
        target = turn_files
    elif content.startswith("TURN_SLOW"):
        target = turn_slow
    elif content.startswith("TURN_LONG"):
        target = turn_long
    elif content.startswith("TURN_PNG"):
        target = turn_png
    else:
        raise ValueError(f"Unexpected synthetic prompt: {content[:80]!r}")

    def run():
        try:
            target()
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
        print("2.1.346 (local turn files fixture)")
        return
    for line in sys.stdin:
        frame = json.loads(line)
        if frame["type"] == "control_request":
            control(frame)
        elif frame["type"] == "user":
            user(frame)
        elif frame["type"] != "control_response":
            raise ValueError("Unexpected frame")


if __name__ == "__main__":
    try:
        main()
    except Exception:
        import traceback
        with (ROOT / "peer-error.log").open("a", encoding="utf-8") as output:
            output.write(traceback.format_exc())
        raise
