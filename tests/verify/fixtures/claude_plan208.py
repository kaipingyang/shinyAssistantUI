#!/usr/bin/env python3
"""Local-only peer for the duplicate-thread gate (Plan 208).

Never executes tools or contacts a provider. Every prompt is answered with
REPLY_<n>; after the first reply the transcript gets an AI title, like the CLI
does, so the catalog lists the conversation under a different name than the
start of the first message. Events go to peer-events.jsonl under AUI_P208_ROOT.
"""

import datetime
import json
import os
from pathlib import Path
import re
import sys
import uuid

ROOT = Path(os.environ["AUI_P208_ROOT"]).resolve()
CONFIG = Path(os.environ["CLAUDE_CONFIG_DIR"]).resolve()
if ROOT != Path(os.environ["HOME"]).resolve() or CONFIG.parent != ROOT:
    raise ValueError("The Plan 208 peer requires an isolated fixture HOME")

CWD = Path(os.getcwd()).resolve()
SESSION = None
for i, arg in enumerate(sys.argv):
    if arg == "--resume" and i + 1 < len(sys.argv):
        SESSION = sys.argv[i + 1]
    elif arg.startswith("--resume="):
        SESSION = arg.split("=", 1)[1]
SESSION = str(uuid.UUID(SESSION)) if SESSION else str(uuid.uuid4())
TRANSCRIPT = CONFIG / "projects" / re.sub(r"[^a-zA-Z0-9]", "-", str(CWD))
TRANSCRIPT.mkdir(parents=True, exist_ok=True)
TRANSCRIPT = TRANSCRIPT / f"{SESSION}.jsonl"
PARENT = None
COUNT = 0
if TRANSCRIPT.exists():
    for line in TRANSCRIPT.read_text(encoding="utf-8").splitlines():
        record = json.loads(line)
        if record.get("uuid"):
            PARENT = record["uuid"]
        if record.get("type") == "assistant":
            COUNT += 1


def emit(value):
    sys.stdout.write(json.dumps(value, separators=(",", ":")) + "\n")
    sys.stdout.flush()


def observe(kind, **values):
    value = dict(kind=kind, session=SESSION, at=datetime.datetime.now().isoformat(), **values)
    with (ROOT / "peer-events.jsonl").open("a", encoding="utf-8") as output:
        output.write(json.dumps(value, separators=(",", ":")) + "\n")


def append(record):
    with TRANSCRIPT.open("a", encoding="utf-8") as output:
        output.write(json.dumps(record, separators=(",", ":")) + "\n")


def persist(role, content):
    global PARENT
    record = {
        "type": role, "uuid": str(uuid.uuid4()), "parentUuid": PARENT,
        "sessionId": SESSION, "cwd": str(CWD),
        "timestamp": datetime.datetime.now(datetime.timezone.utc).isoformat(),
        "message": {"role": role, "content": content},
    }
    PARENT = record["uuid"]
    append(record)
    return record


def user(request):
    global COUNT
    content = request["message"]["content"]
    if isinstance(content, list):
        content = "".join(part.get("text", "") for part in content)
    persist("user", content)
    COUNT += 1
    observe("user", first=content.split("\n", 1)[0][:60])
    text = f"REPLY_{COUNT}"
    blocks = [{"type": "text", "text": text}]
    record = persist("assistant", blocks)
    if COUNT == 1:
        title = "AI Title Delete" if "delete me" in content else "AI Summary Title"
        append({"type": "ai-title", "aiTitle": title, "sessionId": SESSION})
    emit({"type": "assistant", "session_id": SESSION, "uuid": record["uuid"],
          "parent_tool_use_id": None,
          "message": {"role": "assistant", "model": "local-plan208-peer", "content": blocks}})
    emit({"type": "result", "subtype": "success", "session_id": SESSION, "is_error": False,
          "num_turns": 1, "duration_ms": 1, "duration_api_ms": 1, "total_cost_usd": 0,
          "usage": {"input_tokens": 1, "output_tokens": 1}, "stop_reason": "end_turn",
          "result": text})


def control(request):
    subtype = request["request"]["subtype"]
    response = {}
    if subtype == "initialize":
        response = {"commands": [], "models": [], "output_styles": []}
    elif subtype == "get_context_usage":
        response = {"totalTokens": 1, "rawMaxTokens": 200000}
    elif subtype == "mcp_status":
        response = {"mcpServers": []}
    emit({"type": "control_response", "response": {
        "subtype": "success", "request_id": request["request_id"], "response": response}})


def main():
    if "--version" in sys.argv:
        print("2.1.0 (local plan208 fixture)")
        return
    observe("connected", pid=os.getpid())
    for line in sys.stdin:
        request = json.loads(line)
        if request["type"] == "control_request":
            control(request)
        elif request["type"] == "user":
            user(request)


if __name__ == "__main__":
    main()
