#!/usr/bin/env python3
"""Local-only peer for the background task logs gate (LOCAL-018).

Replays the frame order a real Claude Code CLI (2.1.346, bypassPermissions +
--permission-prompt-tool stdio) sends when one turn starts a background Bash
and a background Agent:

* Bash: task_started (local_bash) -> tool result whose tool_use_result names
  backgroundTaskId / backgroundOutputPath (<tmp>/.../tasks/<id>.output). The
  CLI appends the command output to that file; at the end task_updated,
  task_notification (output_file) and background_tasks_changed.
* Agent: task_started (local_agent) -> async_launched result (outputFile is a
  symlink to the sub-agent transcript). The sub-agent's tool calls and results
  arrive with parent_tool_use_id = the Agent call and agent_id = the task id,
  with task_progress after each call; then its text, task_updated,
  task_notification and a follow-up main turn.

It never runs a tool and never contacts a provider. The shell output is
written by this peer itself, under $HOME.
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
if CONFIG.parent != ROOT:
    raise ValueError("The task logs peer requires an isolated fixture HOME")

LOCK = threading.RLock()
SHELL_DONE = threading.Event()
# LOCAL-019: long enough to need two lines in a ~430 px popover.
AGENT_TITLE = "tiny probe: tool card views, long bubble folding, bubble font size and message spacing checks"
SESSION = str(uuid.uuid4())
STEP = float(os.environ.get("AUI_TL_STEP", "1"))
TASKS = ROOT / "tmp" / "claude-1" / "-projects-demo" / SESSION / "tasks"
TRANSCRIPTS = CONFIG / "projects" / "-projects-demo" / SESSION / "subagents"


def emit(value):
    with LOCK:
        sys.stdout.write(json.dumps(value, separators=(",", ":")) + "\n")
        sys.stdout.flush()


def stream(event, parent=None):
    emit({"type": "stream_event", "session_id": SESSION, "uuid": str(uuid.uuid4()),
          "parent_tool_use_id": parent, "event": event})


def assistant(content, parent=None, agent=None):
    value = {"type": "assistant", "session_id": SESSION, "uuid": str(uuid.uuid4()),
             "parent_tool_use_id": parent,
             "message": {"role": "assistant", "model": "local-task-logs-peer", "content": content}}
    if agent:
        value["agent_id"] = agent
    emit(value)


def text(value, parent=None, agent=None):
    if parent is None:
        stream({"type": "content_block_start", "index": 0, "content_block": {"type": "text", "text": ""}})
        stream({"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": value}})
        stream({"type": "content_block_stop", "index": 0})
    assistant([{"type": "text", "text": value}], parent, agent)


def tool_use(tool_id, name, args, parent=None, agent=None):
    if parent is None:
        stream({"type": "content_block_start", "index": 0,
                "content_block": {"type": "tool_use", "id": tool_id, "name": name, "input": {}}})
        stream({"type": "content_block_delta", "index": 0,
                "delta": {"type": "input_json_delta", "partial_json": json.dumps(args)}})
        stream({"type": "content_block_stop", "index": 0})
    assistant([{"type": "tool_use", "id": tool_id, "name": name, "input": args}], parent, agent)


def tool_result(tool_id, value, parent=None, agent=None, error=False, structured=None):
    frame = {"type": "user", "session_id": SESSION, "uuid": str(uuid.uuid4()),
             "parent_tool_use_id": parent,
             "message": {"role": "user", "content": [
                 {"type": "tool_result", "tool_use_id": tool_id, "content": value, "is_error": error}]}}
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
    system("init", cwd=str(ROOT), tools=["Agent", "Bash"], model="local-task-logs-peer",
           permissionMode="bypassPermissions")


SHELL_ID = "bsvjfvwcn"
AGENT_ID = "a576ed8760ccfbe22"
SHELL_CALL = f"toolu_{uuid.uuid4().hex[:20]}"
AGENT_CALL = f"toolu_{uuid.uuid4().hex[:20]}"
SHELL_TASK = {"task_id": SHELL_ID, "run_id": "r1", "task_type": "local_bash",
              "description": "Print numbered lines", "start_time": 1}
AGENT_TASK = {"task_id": AGENT_ID, "run_id": "r2", "task_type": "local_agent",
              "subagent_type": "general-purpose", "description": AGENT_TITLE, "start_time": 2}


# 0.5.8.9017: shells the sub-agent starts, described by their whole command (as
# the CLI does when the Bash call has no description): a multi-line heredoc and
# long one-liners. Five of them, so the popover lists 3 and "+2 more".
HEREDOC = "python3 - <<'EOF'\nimport json, time\nfor i in range(3):\n    print(json.dumps({'step': i}))\n    time.sleep(1)\nEOF"
CHILD_COMMANDS = [
    HEREDOC,
    "timeout 3500 bash -c 'until [ -f /home/probe/pwb_runs/activity-compact/done.flag ]; do sleep 20; done; cat /home/probe/pwb_runs/activity-compact/summary.txt'",
    "cd /tmp && for f in a b c d e f g; do echo checking $f; sleep 2; done && echo all checks finished for the compact popover",
    "Rscript -e 'devtools::test(filter = \"task-output\")' 2>&1 | tail -40",
    "npx vitest run srcjs/components/assistant-ui srcjs/task-log-view.test.tsx --reporter=dot",
]
CHILD_IDS = [f"bchild{i}" for i in range(1, len(CHILD_COMMANDS) + 1)]


def start_children():
    for task_id, command in zip(CHILD_IDS, CHILD_COMMANDS):
        system("task_started", task_id=task_id, run_id=f"rc-{task_id}", tool_use_id=f"toolu_{task_id}",
               description=command, is_backgrounded=True, task_type="local_bash",
               parent_task_id=AGENT_ID, owned_by_subagent=True)


def end_children():
    # Newest last: the heredoc shell ends last, so it is among the 5 kept.
    for task_id in reversed(CHILD_IDS):
        system("task_notification", task_id=task_id, run_id=f"rc-{task_id}", tool_use_id=f"toolu_{task_id}",
               status="completed", summary=f"Background command {task_id} completed (exit code 0)")
        time.sleep(0.05)


def shell_writer(path):
    lines = int(os.environ.get("AUI_TL_LINES", "12"))
    with path.open("a", encoding="utf-8") as out:
        for i in range(1, lines + 1):
            if i == 1:
                out.write("\x1b[32mshell-line-1\x1b[0m\n")
            else:
                out.write(f"shell-line-{i}\n")
            out.flush()
            time.sleep(STEP)
        out.write("\n[exited with code 0]\n")
    # The sub-agent's shells end once the main shell is done (7 finished tasks).
    end_children()
    SHELL_DONE.set()
    system("task_updated", task_id=SHELL_ID, run_id="r1", patch={"status": "completed", "end_time": 3})
    system("task_notification", task_id=SHELL_ID, run_id="r1", tool_use_id=SHELL_CALL, status="completed",
           output_file=str(path), summary='Background command "Print numbered lines" completed (exit code 0)',
           duration_ms=12026)
    system("background_tasks_changed", tasks=[])


LONG_COMMANDS = [
    "git fetch origin dev && git log --oneline -20 origin/dev -- srcjs/components/assistant-ui/background-activity.tsx",
    "cat srcjs/components/assistant-ui/background-activity.tsx srcjs/task-monitor.ts srcjs/task-output.ts | wc -l",
    "grep -rn 'aui_task_log_entry' srcjs tests/verify --include=*.tsx --include=*.ts --include=*.R | head -40 && echo LONG_PROBE_END",
    "Rscript -e 'testthat::test_file(\"tests/testthat/test-task-output.R\")' 2>&1 | tail -20; echo done with the long probe command",
]


def agent_run(output_link):
    parent, agent = AGENT_CALL, AGENT_ID
    first = f"toolu_{uuid.uuid4().hex[:20]}"
    second = f"toolu_{uuid.uuid4().hex[:20]}"
    time.sleep(STEP)
    start_children()
    tool_use(first, "Bash", {"command": "echo agent-probe", "description": "Print probe text"}, parent, agent)
    system("task_progress", task_id=agent, run_id="r2", tool_use_id=parent, description="Running Print probe text",
           subagent_type="general-purpose", usage={"total_tokens": 1, "tool_uses": 1, "duration_ms": 1},
           last_tool_name="Bash")
    time.sleep(STEP * 2)
    tool_result(first, "agent-probe", parent, agent)
    time.sleep(STEP)
    tool_use(second, "Bash", {"command": "ls /nonexistent_dir_x", "description": "List a nonexistent directory"},
             parent, agent)
    system("task_progress", task_id=agent, run_id="r2", tool_use_id=parent,
           description="Running List a nonexistent directory", subagent_type="general-purpose",
           usage={"total_tokens": 2, "tool_uses": 2, "duration_ms": 2}, last_tool_name="Bash")
    time.sleep(STEP)
    tool_result(second, "Exit code 2\n/usr/bin/ls: cannot access '/nonexistent_dir_x': No such file or directory",
                parent, agent, error=True,
                structured="Error: Exit code 2\n/usr/bin/ls: cannot access '/nonexistent_dir_x': No such file or directory")
    # LOCAL-019: more calls with long commands, so the popover cuts the log to the
    # newest entries and the long lines have to wrap (and clamp) instead of truncating.
    time.sleep(STEP * 5)
    for command in LONG_COMMANDS:
        call = f"toolu_{uuid.uuid4().hex[:20]}"
        tool_use(call, "Bash", {"command": command, "description": "Long probe"}, parent, agent)
        time.sleep(STEP / 2)
        tool_result(call, "ok", parent, agent)
        time.sleep(STEP / 2)
    # 0.5.8.9017: the latest step quotes a whole multi-line command.
    system("task_progress", task_id=agent, run_id="r2", tool_use_id=parent, description=f"Running {HEREDOC}",
           subagent_type="general-purpose", usage={"total_tokens": 3, "tool_uses": 7, "duration_ms": 3},
           last_tool_name="Bash")
    assistant([], parent, agent)
    text("SUBAGENT_DONE probe **finished**", parent, agent)
    system("task_updated", task_id=agent, run_id="r2", patch={"status": "completed", "end_time": 4})
    system("task_notification", task_id=agent, run_id="r2", tool_use_id=parent, status="completed",
           output_file=str(output_link), summary="SUBAGENT_DONE probe finished")
    # The snapshot lists what still runs; the shell may have finished first.
    system("background_tasks_changed", tasks=[] if SHELL_DONE.is_set() else [SHELL_TASK])
    init()
    text("AGENT_REPORTED")
    result("AGENT_REPORTED")


def background_turn():
    TASKS.mkdir(parents=True, exist_ok=True)
    TRANSCRIPTS.mkdir(parents=True, exist_ok=True)
    shell_path = TASKS / f"{SHELL_ID}.output"
    transcript = TRANSCRIPTS / f"agent-{AGENT_ID}.jsonl"
    transcript.write_text(json.dumps({"type": "user", "message": "TRANSCRIPT_SECRET_MARKER"}) + "\n")
    agent_link = TASKS / f"{AGENT_ID}.output"
    if not agent_link.exists():
        agent_link.symlink_to(transcript)
    init()
    tool_use(SHELL_CALL, "Bash", {"command": "for i in 1 2 3 4 5 6 7 8; do echo shell-line-$i; sleep 1; done",
                                   "description": "Print numbered lines", "run_in_background": True})
    system("background_tasks_changed", tasks=[SHELL_TASK])
    system("task_started", task_id=SHELL_ID, run_id="r1", tool_use_id=SHELL_CALL,
           description="Print numbered lines", is_backgrounded=True, task_type="local_bash")
    shell_path.touch()
    tool_result(SHELL_CALL,
                f"Command running in background with ID: {SHELL_ID}. Output is being written to: {shell_path}",
                structured={"stdout": "", "stderr": "", "interrupted": False, "isImage": False,
                            "noOutputExpected": False, "backgroundTaskId": SHELL_ID,
                            "backgroundOutputPath": str(shell_path)})
    threading.Thread(target=shell_writer, args=(shell_path,), daemon=True).start()
    tool_use(AGENT_CALL, "Agent", {"description": AGENT_TITLE, "subagent_type": "general-purpose",
                                   "prompt": "Run the two probe commands.",
                                   "run_in_background": True})
    system("background_tasks_changed", tasks=[SHELL_TASK, AGENT_TASK])
    system("task_started", task_id=AGENT_ID, run_id="r2", tool_use_id=AGENT_CALL, description=AGENT_TITLE,
           subagent_type="general-purpose", is_backgrounded=True, spawn_depth=1, task_type="local_agent",
           prompt="Run the two probe commands.")
    tool_result(AGENT_CALL, [{"type": "text", "text": "Async agent launched successfully."}],
                structured={"isAsync": True, "status": "async_launched", "agentId": AGENT_ID,
                            "description": AGENT_TITLE, "outputFile": str(agent_link),
                            "canReadOutputFile": True})
    text("LAUNCHED")
    result("LAUNCHED")
    agent_run(agent_link)


def user(request):
    content = request["message"]["content"]
    if isinstance(content, list):
        content = "".join(part.get("text", "") for part in content)
    if not content.strip().startswith("TASK_LOGS"):
        raise ValueError(f"Unexpected synthetic prompt: {content[:80]!r}")
    threading.Thread(target=background_turn, daemon=True).start()


def control(request):
    subtype = request["request"]["subtype"]
    response = {}
    if subtype == "initialize":
        response = {"commands": [], "models": [], "output_styles": []}
    elif subtype == "get_context_usage":
        response = {"totalTokens": 1, "rawMaxTokens": 200000}
    emit({"type": "control_response", "response": {
        "subtype": "success", "request_id": request["request_id"], "response": response}})


def main():
    if "--version" in sys.argv:
        print("2.1.346 (local background task logs fixture)")
        return
    for line in sys.stdin:
        frame = json.loads(line)
        if frame["type"] == "control_request":
            control(frame)
        elif frame["type"] == "user":
            user(frame)
        elif frame["type"] == "control_response":
            pass
        else:
            raise ValueError("Unexpected frame")


if __name__ == "__main__":
    try:
        main()
    except Exception:
        import traceback
        with (ROOT / "peer-error.log").open("a", encoding="utf-8") as output:
            output.write(traceback.format_exc())
        raise
