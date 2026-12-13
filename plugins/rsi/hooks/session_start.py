#!/usr/bin/env python3
"""SessionStart hook: tell the agent to route the first task through rsi."""

import json

CONTEXT = (
    "RSI is on. Before doing anything else with the user's first request, invoke the `rsi:route` skill "
    "to classify the task, isolate code changes in a worktree, and run the matching track. "
    "If the user says 'skip rsi', 'skip workflow' or 'no workflow', stand down for the session."
)

print(json.dumps({"hookSpecificOutput": {"hookEventName": "SessionStart", "additionalContext": CONTEXT}}))
