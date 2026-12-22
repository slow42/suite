#!/usr/bin/env python3
"""SessionStart hook: route the first task through rsi, and say where pstack is installed."""

import json
from pathlib import Path

INSTALLED = Path.home() / ".claude" / "plugins" / "installed_plugins.json"
CONTEXT = (
    "RSI is on. Before doing anything else with the user's first request, invoke the `rsi:route` skill "
    "to classify the task, isolate code changes in a worktree, and run the matching track. "
    "If the user says 'skip rsi', 'skip workflow' or 'no workflow', stand down for the session."
)


def pstack_root() -> str | None:
    try:
        plugins = json.loads(INSTALLED.read_text())["plugins"]
    except (OSError, ValueError, KeyError):
        return None
    for key, installs in plugins.items():
        if key.split("@")[0] == "pstack" and installs:
            return installs[0]["installPath"]
    return None


root = pstack_root()
context = CONTEXT + (f" pstack is installed at {root}; rsi steps that name `<pstack>` mean that folder." if root else "")
print(json.dumps({"hookSpecificOutput": {"hookEventName": "SessionStart", "additionalContext": context}}))
