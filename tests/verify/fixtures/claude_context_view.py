#!/usr/bin/env python3
"""Local-only peer for the context-view gate (0.5.8.9021).

It never executes tools and never contacts a provider. Prompts set how many
message tokens the conversation holds, so the composer ring walks through the
three states; get_context_usage answers with realistic categories (system
prompt, tools, MCP tools with per-tool rows, memory files, messages, free
space, autocompact buffer) and every result carries cache read / cache write
usage. "/compact" (the Compact button) behaves like the CLI's manual compact.
  CTX_NORMAL  -> 62.4k used (31 % of 200k, Normal)
  CTX_WARN    -> 128k used (27k before the 155k auto-compact threshold, Warning)
  CTX_CRIT    -> 149.5k used (5.5k left, Critical)
Every frame it receives is noted in $HOME/peer-observed.jsonl for the gate.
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
    raise ValueError("The context-view peer requires an isolated fixture HOME")

LOCK = threading.RLock()
SESSION = str(uuid.uuid4())
WINDOW = 200000
THRESHOLD = 155000
FIXED = [("System prompt", 3100), ("System tools", 14200), ("MCP tools", 9800),
         ("Custom agents", 1200), ("Memory files", 6400)]
MESSAGES = {"CTX_NORMAL": 27700, "CTX_WARN": 93300, "CTX_CRIT": 114800}
STATE = {"messages": 0, "turns": 0, "cost": 0.0}
MCP_TOOLS = [("codegraph_explore", "codegraph", 2900), ("AskUserForm", "ui", 1400),
             ("browser_navigate", "browser", 1100), ("browser_snapshot", "browser", 900)] + [
    (f"tool_{i:02d}", "extra", 350) for i in range(10)]


def observe(kind, **fields):
    with LOCK, (ROOT / "peer-observed.jsonl").open("a", encoding="utf-8") as output:
        output.write(json.dumps({"kind": kind, **fields}) + "\n")


def emit(value):
    with LOCK:
        sys.stdout.write(json.dumps(value, separators=(",", ":")) + "\n")
        sys.stdout.flush()


def usage_reply():
    messages = STATE["messages"]
    used = sum(tokens for _, tokens in FIXED) + messages
    categories = [{"name": name, "tokens": tokens} for name, tokens in FIXED]
    categories.append({"name": "Messages", "tokens": messages})
    categories.append({"name": "Free space", "tokens": max(0, THRESHOLD - used)})
    categories.append({"name": "Autocompact buffer", "tokens": WINDOW - THRESHOLD})
    third = messages // 3
    return {
        "model": "claude-sonnet-4.6", "totalTokens": used, "maxTokens": WINDOW, "rawMaxTokens": WINDOW,
        "percentage": round(used * 100 / WINDOW), "isAutoCompactEnabled": True,
        "autoCompactThreshold": THRESHOLD, "categories": categories,
        "messageBreakdown": {"toolCallTokens": third // 4, "toolResultTokens": third * 2,
                             "assistantMessageTokens": third // 2, "userMessageTokens": third // 4,
                             "attachmentTokens": 0},
        "memoryFiles": [{"path": str(ROOT / "CLAUDE.md"), "tokens": 4100},
                        {"path": str(ROOT / "memory" / "MEMORY.md"), "tokens": 1600},
                        {"path": str(ROOT / "rules" / "language.md"), "tokens": 700}],
        "mcpTools": [{"name": n, "serverName": s, "tokens": t} for n, s, t in MCP_TOOLS],
        "skills": {"totalSkills": 9, "includedSkills": 9, "tokens": 900},
    }


def result(text):
    STATE["turns"] += 1
    STATE["cost"] += 0.0344
    emit({"type": "result", "subtype": "success", "session_id": SESSION, "is_error": False,
          "num_turns": STATE["turns"], "duration_ms": 7000, "duration_api_ms": 6000,
          "total_cost_usd": round(STATE["cost"], 4),
          "usage": {"input_tokens": 1600, "cache_read_input_tokens": 58100,
                    "cache_creation_input_tokens": 4300 + STATE["turns"], "output_tokens": 300},
          "stop_reason": "end_turn", "result": text, "errors": []})


def assistant(text):
    emit({"type": "stream_event", "session_id": SESSION, "uuid": str(uuid.uuid4()), "parent_tool_use_id": None,
          "event": {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": text}}})
    emit({"type": "assistant", "session_id": SESSION, "uuid": str(uuid.uuid4()), "parent_tool_use_id": None,
          "message": {"role": "assistant", "model": "local-context-peer",
                      "content": [{"type": "text", "text": text}]}})


def user(request):
    content = request["message"]["content"]
    if isinstance(content, list):
        content = "".join(part.get("text", "") for part in content)
    content = content.strip()
    observe("user", text=content[:40])
    if content.startswith("/compact"):
        emit({"type": "system", "subtype": "status", "status": "compacting", "session_id": SESSION})

        def compact():
            time.sleep(1)
            STATE["messages"] = 2000
            emit({"type": "system", "subtype": "compact_boundary", "session_id": SESSION,
                  "compact_metadata": {"trigger": "manual", "pre_tokens": 149500}})
            result("COMPACT_SUMMARY")
            observe("compact_completed")
        threading.Thread(target=compact, daemon=True).start()
        return
    key = content.split()[0] if content else ""
    if key not in MESSAGES:
        raise ValueError(f"Unexpected synthetic prompt: {content[:80]!r}")
    STATE["messages"] = MESSAGES[key]
    assistant(f"{key}_DONE")
    result(f"{key}_DONE")


def control(request):
    subtype = request["request"]["subtype"]
    response = {}
    if subtype == "initialize":
        response = {"commands": [], "models": [], "output_styles": []}
    elif subtype == "get_context_usage":
        observe("get_context_usage")
        response = usage_reply()
    # Other controls (model, permission mode, MCP status, ...) get an empty success.
    emit({"type": "control_response", "response": {
        "subtype": "success", "request_id": request["request_id"], "response": response}})


def main():
    if "--version" in sys.argv:
        print("2.1.0 (local context-view fixture)")
        return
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
