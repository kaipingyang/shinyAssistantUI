#!/usr/bin/env python3
"""Local-only peer for the background sub-agent approval gate.

Replays the frame order a real Claude Code CLI (2.1.346, bypassPermissions +
--permission-prompt-tool stdio) sends when a background sub-agent hits a tool
that still needs a person: the main turn launches an Agent with
run_in_background, ends with its result, and only then the sub-agent's
can_use_tool control request arrives (agent_id = the task id). It never runs a
tool and never contacts a provider. The decision the page sends back is written
to $HOME/decisions.jsonl.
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
    raise ValueError("The approval peer requires an isolated fixture HOME")

LOCK = threading.RLock()
SESSION = str(uuid.uuid4())
WAITING = {}


def emit(value):
    with LOCK:
        sys.stdout.write(json.dumps(value, separators=(",", ":")) + "\n")
        sys.stdout.flush()


def note(kind, **data):
    with LOCK, (ROOT / "decisions.jsonl").open("a", encoding="utf-8") as out:
        out.write(json.dumps(dict(kind=kind, t=time.time(), **data)) + "\n")


def stream(event, parent=None):
    emit({"type": "stream_event", "session_id": SESSION, "uuid": str(uuid.uuid4()),
          "parent_tool_use_id": parent, "event": event})


def assistant(content, parent=None, agent=None):
    value = {"type": "assistant", "session_id": SESSION, "uuid": str(uuid.uuid4()),
             "parent_tool_use_id": parent,
             "message": {"role": "assistant", "model": "local-approval-peer", "content": content}}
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


def tool_result(tool_id, value, parent=None, error=False):
    emit({"type": "user", "session_id": SESSION, "uuid": str(uuid.uuid4()),
          "parent_tool_use_id": parent,
          "message": {"role": "user", "content": [
              {"type": "tool_result", "tool_use_id": tool_id, "content": value, "is_error": error}]}})


def system(subtype, **fields):
    emit(dict(type="system", subtype=subtype, session_id=SESSION, uuid=str(uuid.uuid4()), **fields))


def result(value):
    emit({"type": "result", "subtype": "success", "session_id": SESSION, "is_error": False,
          "num_turns": 1, "duration_ms": 1, "duration_api_ms": 1, "total_cost_usd": 0,
          "usage": {"input_tokens": 1, "output_tokens": 1}, "stop_reason": "end_turn",
          "result": value, "errors": []})


def background_turn():
    agent_call = f"toolu_{uuid.uuid4().hex[:20]}"
    task_id = "a" + uuid.uuid4().hex[:16]
    child_call = f"toolu_{uuid.uuid4().hex[:20]}"
    target = str(ROOT / "projects" / "demo" / ".claude" / "probe.md")
    system("init", cwd=str(ROOT), tools=["Agent", "Write"], model="local-approval-peer",
           permissionMode="bypassPermissions")
    tool_use(agent_call, "Agent", {"description": "Write probe file", "subagent_type": "general-purpose",
                                   "run_in_background": True, "prompt": "Write probe.md"})
    system("background_tasks_changed", tasks=[{"task_id": task_id, "status": "running"}])
    system("task_started", task_id=task_id, tool_use_id=agent_call, description="Write probe file",
           subagent_type="general-purpose", is_backgrounded=True, spawn_depth=1, task_type="local_agent")
    tool_result(agent_call, "Async agent launched successfully.\nagentId: " + task_id)
    text("LAUNCHED")
    result("LAUNCHED")
    time.sleep(float(os.environ.get("AUI_BGA_DELAY", "2")))
    tool_use(child_call, "Write", {"file_path": target, "content": "hi"}, parent=agent_call, agent=task_id)
    system("task_progress", task_id=task_id, tool_use_id=agent_call, description="Write probe file")
    request_id = str(uuid.uuid4())
    done = threading.Event()
    WAITING[request_id] = done
    emit({"type": "control_request", "request_id": request_id, "request": {
        "subtype": "can_use_tool", "tool_name": "Write", "display_name": "Write",
        "input": {"file_path": target, "content": "hi"}, "description": ".claude/probe.md",
        "decision_reason": f"Claude requested permissions to edit {target} which is a sensitive file.",
        "decision_reason_type": "safetyCheck", "classifier_approvable": True,
        "tool_use_id": child_call, "agent_id": task_id}})
    note("request_sent", request_id=request_id, task_id=task_id)
    done.wait(float(os.environ.get("AUI_BGA_WAIT", "120")))
    decision = WAITING.pop(request_id + ":decision", None)
    allowed = isinstance(decision, dict) and decision.get("behavior") == "allow"
    tool_result(child_call, "File created successfully" if allowed else "Permission denied",
                parent=agent_call, error=not allowed)
    text("DONE" if allowed else "DENIED", parent=agent_call, agent=task_id)
    system("task_updated", task_id=task_id, patch={"status": "completed"})
    system("task_notification", task_id=task_id, tool_use_id=agent_call, status="completed",
           summary="Write probe file", output_file="")
    system("background_tasks_changed", tasks=[])
    system("init", cwd=str(ROOT), tools=["Agent", "Write"], model="local-approval-peer",
           permissionMode="bypassPermissions")
    text("SUBAGENT_FINISHED_" + ("ALLOWED" if allowed else "DENIED"))
    result("SUBAGENT_FINISHED")


def user(request):
    content = request["message"]["content"]
    if isinstance(content, list):
        content = "".join(part.get("text", "") for part in content)
    if not content.strip().startswith("BG_APPROVAL"):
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


def control_response(frame):
    body = frame.get("response") or {}
    request_id = body.get("request_id")
    if request_id in WAITING:
        decision = body.get("response") or {}
        note("decision", request_id=request_id, behavior=decision.get("behavior"))
        WAITING[request_id + ":decision"] = decision
        WAITING.pop(request_id).set()


def main():
    if "--version" in sys.argv:
        print("2.1.346 (local background approval fixture)")
        return
    for line in sys.stdin:
        frame = json.loads(line)
        if frame["type"] == "control_request":
            control(frame)
        elif frame["type"] == "user":
            user(frame)
        elif frame["type"] == "control_response":
            control_response(frame)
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
