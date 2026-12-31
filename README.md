# suite

Personal plugin marketplace for AI coding agents: one repo, installable in Claude Code, Codex, and Cursor.

## Install

**Claude Code** (one-time bootstrap; afterwards everything in suite is on at user scope and tracks `main`)
```
claude plugin marketplace add slow42/suite
claude plugin install suite-sync@suite --scope user
```
On each session start `suite-sync` sets the marketplace to `autoUpdate` and installs every listed plugin you haven't decided on. Opt out of one with `"<name>@suite": false` in `~/.claude/settings.json` `enabledPlugins`; it stays off.

**Codex** (0.164+ reads `.claude-plugin/marketplace.json` natively)
```
codex plugin marketplace add slow42/suite
codex plugin add <name>@suite
```

**Cursor** (Teams/Enterprise): Dashboard → Plugins & MCPs → Team Marketplaces → Import from Repo → `https://github.com/slow42/suite`. Reads `.cursor-plugin/marketplace.json`; untested.

## Plugins

| Plugin | Source | What it does | Claude Code | Codex | Cursor |
|---|---|---|---|---|---|
| suite-sync | local | Enable every suite plugin at user scope; keep the marketplace on autoUpdate; `/suite-sync:sync` runs it mid-session | ✓ | — | — |
| context-analysis | local | Diagnose and cut context/token bloat (MCP tools, memory files) | ✓ | ✓ | ✓ |
| git-protect | local | Block direct commits to main/master | ✓ | trust once¹ | — |
| worktree-shortcut | local | `/wt [task]` creates a task-scoped worktree+branch and switches into it | ✓ | ✓ | ✓ |
| suite-dev | local | Add plugins and skills to this marketplace | ✓ | ✓ | ✓ |
| project-memory | vendored from anthropics/claude-plugins-official | Audit and update CLAUDE.md | ✓ | ✓ | — |
| code-review | anthropics/claude-plugins-official | PR code review | ✓ | —² | — |
| mattpocock-skills | mattpocock/skills (pinned) | Matt Pocock's skill collection | ✓ | ✓ | — |
| herdr | vendored from herdrdev/herdr v0.9.5 | Drive Herdr panes/tabs/workspaces and agents inside it (only when `HERDR_ENV=1`) | ✓ | ✓ | ✓ |
| mintlify | mintlify/mintlify-claude-plugin (pinned) | Write and publish Mintlify docs sites; adds Mintlify Search and Admin MCP servers | ✓ | ✓ | — |
| impeccable | pbakaus/impeccable (pinned) | Frontend design skill (`/impeccable polish`, `audit`, `critique`, …); hooks run a checksum-verified engine binary (fetched from GitHub releases on first use) on UI edits and turn end | ✓ | ✓, hooks trust once¹ | — |
| superpowers-lite | vendored from obra/superpowers v7.0.2 | Skills kept from superpowers to compose with mattpocock-skills: `verification-before-completion`, `receiving-code-review`, `dispatching-parallel-agents`, `finishing-a-development-branch` | ✓ | ✓ | ✓ |
| pstack | cursor/plugins harness/pstack (pinned) | Lauren Tan's workflow and principle skills (`/poteto-mode`, `/unslop`, `/tdd`, …), all slash-only except `setup-pstack`; Cursor-first, mapped to Claude Code by its `docs/harness/claude-code.md`; adds `poteto-agent` and `comment-sicko` subagents (Claude-only) | ✓ | ✓, skills only | — |
| rsi | local | Always-on task workflow (research, spec, implement): a session-start hook routes the first task (ask, ops, quick, fix, feature), enters a worktree for code changes, and runs the matching track; the feature track writes one spec (scope, design ending in the PR structure, tasks) with approval gates on scope and design. Research roles and an independent change verifier ship as subagents (`agents/`; other agents read the same files as briefs). Composes `mattpocock-skills` (grilling, tdd, diagnosing-bugs), `superpowers-lite` (verification, finishing) and, when installed, `pstack` (blast-radius review on a second model, prove-it-works, create-verification-skill when an app has no verify skill, swarm for multi-feature PRs), whose skills it reads by path from the folder the hook names. Say `skip rsi` to opt out of a session | ✓ | skills only³ | skills only³ |
| nucrev | local | Review someone else's PR or stack: a blind agent maps every design decision from the code for your ruling, another checks drift from the design doc, then `code-review` and a vendored thermonuclear quality pass (from cursor-team-kit) find bugs; verified findings post inline plus one summary to GitHub and Slack after you approve the drafts | ✓ | ✓ | ✓ |
| machine-hygiene | local | Keep the machine lean. `disk-prune` skill: survey Docker stacks/images/volumes/build cache, stale `.claude/worktrees` (merged or finished subagent work) and deps in idle worktrees, then delete what you pick with a free-space histogram. Hook (Claude-only): before a dependency install in a `.claude/worktrees` checkout, copy-on-write clone `node_modules`/`.venv` from a checkout with identical lockfiles instead of a multi-GB fresh install | ✓ | skill only | skill only |
| explain | local | `explain` skill: turn a code area, feature or PR stack into one page from a single HTML template: clickable unit map grouped by codebase with plain-language popups, per-unit edge-case sections, worked examples annotated and color-coded by outcome, three looks | ✓ | ✓ | ✓ |

1. Codex runs plugin hooks only after you approve each one in interactive `codex` (requires `[features] hooks = true`).
2. Command-only plugin; Codex converts commands to skills only when a plugin also has a `skills/` folder.

3. The session-start hook is Claude Code only; elsewhere invoke the `route` skill yourself at the start of a task.

Cursor lists only local plugins built purely from skills and MCP servers, which is what [Agent Plugins](https://agent-plugins.org) can carry.

## Tools (non-plugin)

CLI tools that aren't plugins live in `tools/`: `bash tools/install.sh` installs every pinned spec in `tools/uv-tools.txt` via `uv tool install` (needs [uv](https://docs.astral.sh/uv/)). Currently [Headroom](https://github.com/headroomlabs-ai/headroom), a local proxy that compresses tool output before it reaches the LLM. Launch an agent through it per session (proxy exits with the agent; plain `claude` is unaffected):

```
alias cdsp="headroom wrap claude --code-memory serena --code-memory-scope user -- --dangerously-skip-permissions"
headroom wrap codex --code-memory serena   # Codex
```

`--code-memory serena` registers [Serena](https://github.com/oraios/serena) (symbol-level code navigation) via `uvx` on first launch, so it needs no entry in `uv-tools.txt`; `headroom unwrap <tool>` undoes it. The `headroom_retrieve` MCP tool is registered by default so compressed output can be expanded.

## How it works

| File | Role | Edited by |
|---|---|---|
| `.claude-plugin/marketplace.json` | The index. Claude Code and Codex both read it. | hand |
| `plugins/<name>/.claude-plugin/plugin.json` | Plugin manifest for Claude Code and Codex | hand |
| `plugins/<name>/plugin.json` | Agent Plugins 1.0.0 manifest (Cursor and other agent-plugins.org clients) | `scripts/suite.py sync` |
| `.cursor-plugin/marketplace.json` | Cursor's index | `scripts/suite.py sync` |

```
python3 scripts/suite.py new <name> --description "..."   # scaffold a plugin with one skill
python3 scripts/suite.py sync                             # regenerate derived manifests
python3 scripts/suite.py check                            # CI: stale manifests, malformed skills, Codex-invisible sources
```

Own plugins are never pinned (no `version`), so every push reaches every machine; `check` enforces this. External plugins track upstream unless pinned with `sha` to a reviewed commit: mattpocock-skills, mintlify, impeccable and pstack are pinned (bump the sha after reviewing upstream); rsi reads pstack's `skills/blast-radius`, `skills/principle-prove-it-works`, `skills/create-verification-skill`, `skills/swarm` and `docs/harness/claude-code.md`, so confirm they still exist before bumping pstack, Anthropic's code-review tracks `main`. Vendored copies (project-memory, herdr, superpowers-lite) are pinned by content; re-copy to update. Prefer skills over commands: Claude Code runs a skill as `/name`, and every other agent can load it. External plugins must use `git-subdir` or `url` sources; Codex ignores `github`. Names can't start with `claude-` (Claude Code reserves them), and an external plugin's marketplace name must match its own `plugin.json` name (Codex enforces this), so plugins named `claude-*` upstream get vendored and renamed.
