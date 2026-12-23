#!/usr/bin/env python3
"""Local-only peer for the approval dock gate (0.5.9.9008).

The main turn launches three background agents (Agent, run_in_background) and
ends. Then all three sub-agents ask for permission at once (can_use_tool with
agent_id = task id), and between the requests the main conversation writes a
line to its transcript (a top-level assistant message), so the page receives a
history snapshot after every answer. It never runs a tool and never contacts a
provider. Decisions are written to $HOME/decisions.jsonl.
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
if CONFIG.parent != ROOT:
    raise ValueError("The approval dock peer requires an isolated fixture HOME")
DELAY = float(os.environ.get("AUI_DOCK_DELAY", "2"))
HOLD = float(os.environ.get("AUI_DOCK_HOLD", "20"))
if not (0 <= DELAY <= 30 and 0 <= HOLD <= 120):
    raise ValueError("Invalid bounded workload")

LOCK = threading.RLock()
SESSION = str(uuid.uuid4())
CWD = os.getcwd()
TRANSCRIPT = CONFIG / "projects" / re.sub(r"[^a-zA-Z0-9]", "-", CWD)
TRANSCRIPT.mkdir(parents=True, exist_ok=True)
TRANSCRIPT = TRANSCRIPT / f"{SESSION}.jsonl"
PARENT = None
WAITING = {}
AGENTS = [
    ("Review the tests", "Bash", {"command": "echo DOCK_A", "description": "DOCK_A"}),
    ("Update the docs", "Write", {"file_path": "DOCK_B.md", "content": "b"}),
    ("Search the code", "Glob", {"pattern": "DOCK_C*"}),
]


def emit(value):
    with LOCK:
        sys.stdout.write(json.dumps(value, separators=(",", ":")) + "\n")
        sys.stdout.flush()


def note(kind, **data):
    with LOCK, (ROOT / "decisions.jsonl").open("a", encoding="utf-8") as out:
        out.write(json.dumps(dict(kind=kind, t=time.time(), **data)) + "\n")


def persist(role, content):
    global PARENT
    with LOCK:
        record = {
            "type": role, "uuid": str(uuid.uuid4()), "parentUuid": PARENT,
            "sessionId": SESSION, "cwd": CWD,
            "timestamp": datetime.datetime.now(datetime.timezone.utc).isoformat(),
            "message": {"role": role, "content": content},
        }
        PARENT = record["uuid"]
        with TRANSCRIPT.open("a", encoding="utf-8") as output:
            output.write(json.dumps(record, separators=(",", ":")) + "\n")
        return record["uuid"]


def assistant(content, parent=None, agent=None, keep=True):
    message_id = persist("assistant", content) if keep and parent is None else str(uuid.uuid4())
    value = {"type": "assistant", "session_id": SESSION, "uuid": message_id,
             "parent_tool_use_id": parent,
             "message": {"role": "assistant", "model": "local-dock-peer", "content": content}}
    if agent:
        value["agent_id"] = agent
    emit(value)


def tool_result(tool_id, text, parent=None, error=False):
    content = [{"type": "tool_result", "tool_use_id": tool_id, "content": text, "is_error": error}]
    if parent is None:
        persist("user", content)
    emit({"type": "user", "session_id": SESSION, "uuid": str(uuid.uuid4()),
          "parent_tool_use_id": parent, "message": {"role": "user", "content": content}})


def system(subtype, **fields):
    emit(dict(type="system", subtype=subtype, session_id=SESSION, uuid=str(uuid.uuid4()), **fields))


def result(value):
    emit({"type": "result", "subtype": "success", "session_id": SESSION, "is_error": False,
          "num_turns": 1, "duration_ms": 1, "duration_api_ms": 1, "total_cost_usd": 0,
          "usage": {"input_tokens": 1, "output_tokens": 1}, "stop_reason": "end_turn",
          "result": value, "errors": []})


def wait_decision(done, request_id, task_id, child_call, agent_call, name):
    done.wait(120)
    decision = WAITING.pop(request_id + ":decision", None)
    allowed = isinstance(decision, dict) and decision.get("behavior") == "allow"
    tool_result(child_call, f"{name} done" if allowed else "Permission denied",
                parent=agent_call, error=not allowed)


def background_turn(prompt):
    persist("user", prompt)
    system("init", cwd=CWD, tools=["Agent", "Bash", "Write", "Glob"], model="local-dock-peer",
           permissionMode="bypassPermissions")
    launched = []
    for description, name, args in AGENTS:
        agent_call = f"toolu_{uuid.uuid4().hex[:20]}"
        task_id = "a" + uuid.uuid4().hex[:16]
        assistant([{"type": "tool_use", "id": agent_call, "name": "Agent", "input": {
            "description": description, "subagent_type": "general-purpose",
            "run_in_background": True, "prompt": description}}])
        system("task_started", task_id=task_id, tool_use_id=agent_call, description=description,
               subagent_type="general-purpose", is_backgrounded=True, spawn_depth=1,
               task_type="local_agent")
        tool_result(agent_call, "Async agent launched successfully.\nagentId: " + task_id)
        launched.append((agent_call, task_id, name, args))
    system("background_tasks_changed", tasks=[{"task_id": t, "status": "running"} for _, t, _, _ in launched])
    assistant([{"type": "text", "text": "LAUNCHED"}])
    result("LAUNCHED")
    time.sleep(DELAY)
    waits = []
    for index, (agent_call, task_id, name, args) in enumerate(launched, start=1):
        child_call = f"toolu_{uuid.uuid4().hex[:20]}"
        assistant([{"type": "tool_use", "id": child_call, "name": name, "input": args}],
                  parent=agent_call, agent=task_id)
        request_id = str(uuid.uuid4())
        done = WAITING[request_id] = threading.Event()
        emit({"type": "control_request", "request_id": request_id, "request": {
            "subtype": "can_use_tool", "tool_name": name, "display_name": name, "input": args,
            "description": f"DOCK request {index}", "tool_use_id": child_call, "agent_id": task_id}})
        note("request_sent", request_id=request_id, index=index)
        # The main conversation moves on meanwhile: a snapshot follows each answer.
        assistant([{"type": "text", "text": f"TICK{index}"}])
        waits.append(threading.Thread(target=wait_decision, daemon=True,
                                      args=(done, request_id, task_id, child_call, agent_call, name)))
    for thread in waits:
        thread.start()
    for thread in waits:
        thread.join(130)
    note("all_decided")
    time.sleep(HOLD)
    for agent_call, task_id, _, _ in launched:
        system("task_notification", task_id=task_id, tool_use_id=agent_call, status="completed",
               summary="done", output_file="")
    system("background_tasks_changed", tasks=[])
    assistant([{"type": "text", "text": "AGENTS_FINISHED"}])
    result("AGENTS_FINISHED")


def user(request):
    content = request["message"]["content"]
    if isinstance(content, list):
        content = "".join(part.get("text", "") for part in content)
    if not content.strip().startswith("DOCK_APPROVAL"):
        raise ValueError(f"Unexpected synthetic prompt: {content[:80]!r}")
    threading.Thread(target=background_turn, args=(content,), daemon=True).start()


def control(request):
    subtype = request["request"]["subtype"]
    response = {}
    if subtype == "initialize":
        response = {"commands": [], "models": [], "output_styles": []}
    elif subtype == "get_context_usage":
        response = {"totalTokens": 1, "rawMaxTokens": 200000}
    # Unknown controls (MCP status, ...) succeed, or the SDK would close.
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
        print("2.1.346 (local approval dock fixture)")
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
