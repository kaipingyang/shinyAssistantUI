#!/usr/bin/env python3
"""A local CLI whose initialize answers after AUI_SLOW_INIT_SECS (default 8).

0.5.8.9053 main-loop gate: a warmup that resumes a large session waits for the
CLI's initialize. The fixture never runs tools or contacts a provider; it
answers every other control request with success and every prompt with one
fixed reply.
"""

import json
import os
import sys
import time
import uuid

DELAY = float(os.environ.get("AUI_SLOW_INIT_SECS", "8"))
if not 0 <= DELAY <= 60:
    raise ValueError("Invalid initialize delay")

SESSION = None
for index, arg in enumerate(sys.argv):
    if arg == "--resume" and index + 1 < len(sys.argv):
        SESSION = sys.argv[index + 1]
    elif arg.startswith("--resume="):
        SESSION = arg.split("=", 1)[1]
SESSION = str(uuid.UUID(SESSION)) if SESSION else str(uuid.uuid4())


def emit(value):
    sys.stdout.write(json.dumps(value, separators=(",", ":")) + "\n")
    sys.stdout.flush()


def control(request):
    response = {}
    if request["request"]["subtype"] == "initialize":
        time.sleep(DELAY)
        response = {"commands": [], "models": [], "output_styles": []}
    emit({
        "type": "control_response",
        "response": {
            "subtype": "success", "request_id": request["request_id"],
            "response": response,
        },
    })


def user(request):
    emit({
        "type": "assistant", "session_id": SESSION, "uuid": str(uuid.uuid4()),
        "parent_tool_use_id": None,
        "message": {"role": "assistant", "model": "local-slow-init",
                    "content": [{"type": "text", "text": "SLOW_INIT_REPLY"}]},
    })
    emit({
        "type": "result", "subtype": "success", "session_id": SESSION,
        "is_error": False, "num_turns": 1, "duration_ms": 1, "duration_api_ms": 1,
        "total_cost_usd": 0, "usage": {"input_tokens": 1, "output_tokens": 1},
        "stop_reason": "end_turn", "result": "SLOW_INIT_REPLY", "errors": [],
    })


def main():
    if "--version" in sys.argv:
        print("2.1.0 (local slow-init fixture)")
        return
    for line in sys.stdin:
        request = json.loads(line)
        if request["type"] == "control_request":
            control(request)
        elif request["type"] == "user":
            user(request)


if __name__ == "__main__":
    main()
