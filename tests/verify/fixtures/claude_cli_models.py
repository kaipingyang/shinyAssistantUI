#!/usr/bin/env python3
"""Local-only peer for the CLI model list gate (0.5.8.9019).

A variant of claude_file_preview.py whose initialize response carries a
`models` list shaped like the real Claude Code CLI's (recorded 2026-12-13 with
CLI 2.1.346). It never contacts a provider and never runs tools.
  AUI_CM_INIT_DELAY  seconds to wait before answering initialize (default 4),
                     so the gate can see the built-in list before connect.
  AUI_CM_DROP        comma-separated model values left out of the list.
Every control request is appended to $HOME/controls.log as one JSON line.
"""

import json
import os
from pathlib import Path
import sys
import threading
import time
import uuid

ROOT = Path(os.environ["HOME"]).resolve()
DELAY = float(os.environ.get("AUI_CM_INIT_DELAY", "4"))
DROP = {v for v in os.environ.get("AUI_CM_DROP", "").split(",") if v}
if not 0 <= DELAY <= 30 or not (ROOT / ".shinyassistantui").exists():
    raise ValueError("The model-list peer requires an isolated fixture HOME")
LOCK = threading.RLock()
SESSION = str(uuid.uuid4())

MODELS = [
    {"value": "default", "displayName": "Default (recommended)",
     "description": "Use the default model (currently Opus 5.5) · fixture"},
    {"value": "opus", "displayName": "claude-opus-5.5[1m]",
     "description": "Custom Opus model (1M context)"},
    {"value": "fable", "displayName": "Fable", "description": "Fable fixture model"},
    {"value": "sonnet", "displayName": "claude-sonnet-5.5[1m]",
     "description": "Custom Sonnet model (1M context)"},
    {"value": "haiku", "displayName": "claude-haiku-4.5", "description": "Haiku fixture model"},
]


def emit(value):
    with LOCK:
        sys.stdout.write(json.dumps(value, separators=(",", ":")) + "\n")
        sys.stdout.flush()


def note(request):
    with LOCK, (ROOT / "controls.log").open("a", encoding="utf-8") as output:
        output.write(json.dumps(request["request"], separators=(",", ":")) + "\n")


def control(request):
    note(request)
    subtype = request["request"]["subtype"]
    response = {}
    if subtype == "initialize":
        time.sleep(DELAY)
        response = {"commands": [], "output_styles": [],
                    "models": [m for m in MODELS if m["value"] not in DROP]}
    elif subtype == "get_context_usage":
        response = {"totalTokens": 1, "rawMaxTokens": 200000}
    emit({"type": "control_response", "response": {
        "subtype": "success", "request_id": request["request_id"], "response": response}})


def user(request):
    text = "MODEL_LIST_REPLY"
    emit({"type": "assistant", "session_id": SESSION, "uuid": str(uuid.uuid4()),
          "parent_tool_use_id": None,
          "message": {"role": "assistant", "model": "local-model-list-peer",
                      "content": [{"type": "text", "text": text}]}})
    emit({"type": "result", "subtype": "success", "session_id": SESSION, "is_error": False,
          "num_turns": 1, "duration_ms": 1, "duration_api_ms": 1, "total_cost_usd": 0,
          "usage": {"input_tokens": 1, "output_tokens": 1}, "stop_reason": "end_turn",
          "result": text, "errors": []})


def main():
    if "--version" in sys.argv:
        print("2.1.346 (local model-list fixture)")
        return
    for line in sys.stdin:
        request = json.loads(line)
        if request["type"] == "control_request":
            # initialize may sleep; answer it off the reader thread.
            threading.Thread(target=control, args=(request,), daemon=True).start()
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
