#!/usr/bin/env python3
"""Parse `codex exec --json` JSONL event streams to extract token usage, shell/tool calls, and line-1 verdict."""
import json
import pathlib
import sys
from typing import Any


def main() -> None:
    if len(sys.argv) < 2:
        print("Usage: parse_codex_jsonl.py <jsonl_file> [last_msg_file]", file=sys.stderr)
        sys.exit(1)

    jsonl_path = pathlib.Path(sys.argv[1])
    last_msg_path = pathlib.Path(sys.argv[2]) if len(sys.argv) > 2 else None

    cmd_events: list[str] = []
    seen_item_ids: set[str] = set()
    started_only: dict[str] = {}
    event_types: list[str] = []
    usages: list[dict[str, Any]] = []
    agent_messages: list[str] = []

    for raw in jsonl_path.read_text(errors="replace").splitlines():
        raw = raw.strip()
        if not raw.startswith("{"):
            continue
        try:
            ev = json.loads(raw)
        except json.JSONDecodeError:
            continue

        ev_type = ev.get("type", "unknown")
        event_types.append(ev_type)

        item = ev.get("item") or {}
        item_type = item.get("type", "")
        item_id = str(item.get("id") or "")
        if item_type in ("command_execution", "mcp_tool_call", "tool_call", "local_shell_call"):
            cmd = item.get("command") or item.get("name") or json.dumps(item, ensure_ascii=False)[:120]
            if ev_type == "item.completed":
                if item_id:
                    if item_id in seen_item_ids:
                        continue
                    seen_item_ids.add(item_id)
                    started_only.pop(item_id, None)
                elif f"item.completed:{item_type}:{cmd}" in cmd_events:
                    continue
                cmd_events.append(f"{ev_type}:{item_type}:{cmd}")
            elif ev_type == "item.started":
                if item_id:
                    if item_id not in seen_item_ids:
                        started_only[item_id] = f"{ev_type}:{item_type}:{cmd}"
                elif f"item.started:{item_type}:{cmd}" not in cmd_events:
                    cmd_events.append(f"{ev_type}:{item_type}:{cmd}")
        elif "command" in ev and ev_type not in ("turn.completed",):
            cmd_events.append(f"{ev_type}:{ev.get('command')}")

        if item_type in ("agent_message", "message") and ev_type == "item.completed":
            txt = item.get("text") or ""
            if txt:
                agent_messages.append(txt)

        if "usage" in ev and isinstance(ev["usage"], dict):
            usages.append(ev["usage"])

    cmd_events.extend(started_only.values())

    final_text = ""
    if last_msg_path and last_msg_path.exists():
        final_text = last_msg_path.read_text(errors="replace").strip()
    elif agent_messages:
        final_text = agent_messages[-1].strip()

    first_line = final_text.splitlines()[0] if final_text else "(empty)"

    total_usage: dict[str, int] = {}
    for u in usages:
        for k, v in u.items():
            if isinstance(v, int):
                total_usage[k] = total_usage.get(k, 0) + v
            elif isinstance(v, dict):
                for sk, sv in v.items():
                    if isinstance(sv, int):
                        key = f"{k}.{sk}"
                        total_usage[key] = total_usage.get(key, 0) + sv

    summary = {
        "first_line": first_line,
        "tool_events_count": len(cmd_events),
        "tool_events": cmd_events,
        "turns_with_usage": len(usages),
        "usage_sum": total_usage,
        "event_types_count": len(event_types),
    }
    print(json.dumps(summary, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
