# worktree-deps (Claude Code only)

Worktrees under `.claude/worktrees/` (subagent `isolation: "worktree"`, `EnterWorktree`, `/wt`) get copy-on-write clones of `node_modules` and `.venv` instead of fresh multi-GB installs. Worktree creation and removal stay Claude Code's own; nothing changes until an agent installs dependencies.

suite-sync enables it automatically; to install by hand: `/plugin install worktree-deps --marketplace slow42/suite`.

## How it works

A `PreToolUse` hook on Bash splits the command into steps (following `cd`) and looks for steps whose program is an installer: `npm ci`/`install`, `pip install`, `python -m pip install`, `uv sync`/`uv pip install`. When one targets a registered `.claude/worktrees/<name>` checkout that is missing its deps, the hook first clones them from the main checkout or a sibling worktree:

- **npm**: per `package-lock.json` (nested projects with their own lockfile are separate groups), the lockfile and every `package.json`, `.npmrc` and `patches/` file under it must be byte-identical in both working trees, and the donor's `node_modules/.package-lock.json` must be newer than those files and agree with the lockfile on version, resolved URL and integrity. Each workspace's `node_modules` is cloned.
- **Python**: every requirements/constraints/pyproject/lock/`.python-version` file must be byte-identical, and the donor venv must be newer than those files. Absolute paths in scripts, `.pth` files and editable-install redirectors are rewritten to the new worktree; if any donor path or a python shebang outside the new venv remains, the clone is discarded. Commands that create the venv themselves (`uv venv`, `python -m venv`, `virtualenv`) get no clone.
- Donors that commit anything under `node_modules`, `.venv` or `venv` (any case) are never used. Clones are staged under a temp name and renamed into place only when complete.
- Clones use APFS `clonefile` (macOS) or `--reflink=always` (Linux) and share blocks until a file changes; without copy-on-write nothing is copied.

The install command then runs as an incremental no-op. A bare `[cd X &&] npm ci` whose own `node_modules` is a clone that still matches its lockfile is denied with a message, because it would delete the clone and reinstall everything: run `npm install`, or `WORKTREE_DEPS_ALLOW_CI=1 npm ci` to force it. Commands that do anything else (`git pull && npm ci`) always run as written. Any error leaves the command to run unchanged. Submodules, bare repos and checkouts outside `.claude/worktrees/` are never touched.

## Measured

A marketplace worktree took 35–70 s and ~0.9 GB, against ~3 GB for a fresh install. The follow-up `npm install` then ran in 18 s.

## Caveats

- Only npm lockfiles are cloned (no pnpm or yarn).
- `du` counts cloned blocks in full, so it overstates what deleting a worktree frees.
- Venv freshness is judged by mtime: if a donor pulled a requirements bump without reinstalling and then installed something unrelated, the clone carries the old pins until you run `pip install -r …`.
- Code generated into `node_modules` (e.g. `prisma generate`) and native modules come from the donor; rerun those steps if your branch changes them.
