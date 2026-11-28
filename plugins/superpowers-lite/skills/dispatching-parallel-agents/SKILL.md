---
name: dispatching-parallel-agents
description: Use when facing two or more independent tasks or failures (different test files, subsystems, bugs, or research questions) that need no shared state and no sequencing. Dispatches one focused subagent per problem domain, concurrently. Triggers on "these N things are unrelated", "investigate in parallel", several failing suites with different causes.
---

# Dispatching parallel agents

One agent per independent problem domain, all dispatched at once. Each agent gets an isolated context you construct, so it stays focused and your own context stays free for coordination. Never let agents inherit your session history.

## When to use

Use when all of these hold:
- 2+ problems with different root causes (separate test files, subsystems, bugs)
- each is understandable without context from the others
- no shared state: agents won't edit the same files or use the same resources

Don't use when failures may be related (fixing one might fix the others; investigate together first), when you still need to understand overall system state, when you don't yet know what's broken, or when agents would interfere. Then use one agent, or sequential ones.

## Pattern

1. **Split** the problems into independent domains (e.g. one test file or subsystem each).
2. **Write a focused task per agent**:
   - scope: the specific file or subsystem
   - goal: e.g. make these tests pass
   - constraints: e.g. "don't change production code", "don't just raise timeouts; find the root cause"
   - the context it needs: error messages, test names, relevant paths
   - expected output: summary of the root cause and exactly what changed
3. **Dispatch all agents in the same response.** Several dispatch calls in one message run in parallel; one per message runs sequentially.
4. **Integrate**: read each summary, check that no two agents touched the same code, run the full suite, and spot-check, because agents make systematic errors. Don't accept a "fixed" report without the diff and a test run.

## Prompt mistakes

| Bad | Good |
|---|---|
| "Fix all the tests" (too broad) | "Fix `abort.test.ts`" |
| "Fix the race condition" (no context) | Paste the failing test names and errors |
| No constraints (agent refactors everything) | "Tests only" / "Don't touch production code" |
| "Fix it" (no output spec) | "Return root cause and changes made" |

## Example

6 failures across 3 files after a refactor: abort timing (3), batch completion (2), approval race (1). Three independent domains → three agents in one message → three unrelated fixes, no conflicts, suite green.
