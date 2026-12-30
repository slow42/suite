# machine-hygiene

| Part | What | Runs in |
|---|---|---|
| `disk-prune` skill | Survey and prune Docker stacks/images/volumes/build cache, stale `.claude/worktrees` and deps in idle worktrees, with a free-space histogram. Say "disk is full" or `/disk-prune`. | Claude Code, Codex, Cursor |
| worktree-deps hook | Copy-on-write clones deps into new worktrees (below) | Claude Code only |

suite-sync enables it automatically; to install by hand: `/plugin install machine-hygiene --marketplace slow42/suite`.

## worktree-deps hook

Worktrees under `.claude/worktrees/` (subagent `isolation: "worktree"`, `EnterWorktree`, `/wt`) get copy-on-write clones of `node_modules` and `.venv` instead of fresh multi-GB installs. Worktree creation and removal stay Claude Code's own; nothing changes until an agent installs dependencies.

### How it works

A `PreToolUse` hook on Bash splits the command into steps (following `cd` and subshells, skipping comments and redirections) and looks for project installs: `npm install`/`i`/`add`, `pip install`, `python -m pip install`, `uv sync`/`uv pip install`. Global, `--user`, `--target` and `--prefix` installs are ignored, and so is `npm ci`, which deletes `node_modules` before installing. A bare `pip`/`python -m pip` counts only after `source …/activate` in the same command (otherwise it installs into whatever Python is on PATH); `.venv/bin/pip` and `uv` always count. A `package.json` without its own lockfile that isn't a workspace is a standalone project and gets nothing. Only the npm project the install runs in is cloned, and only while its `node_modules` is missing. When one targets a registered `.claude/worktrees/<name>` checkout that is missing its deps, the hook first clones them from the main checkout or a sibling worktree:

- **npm**: per `package-lock.json` (nested projects with their own lockfile are separate groups), the donor must have exactly the same set of lockfile, `package.json`, `.npmrc`, `.nvmrc`/`.node-version` and `<project>/patches/` files, byte-identical (patches compared on disk, so uncommitted ones count), and its `node_modules/.package-lock.json` must be newer than those files and agree with the lockfile on version, resolved URL and integrity. The project's and each lockfile workspace's `node_modules` are cloned, and only from a donor with no install in progress, no absolute symlink into its own checkout, and identical `patches/` for every workspace.
- **Python**: the nearest `.venv`/`venv` at or above the install's directory. Every requirements/constraints/pyproject/lock/`.python-version` file must be byte-identical, the donor venv must be newer than those files, and its site-packages must not change during the copy. Absolute paths in scripts, `.pth` files and editable-install redirectors are rewritten to the new worktree; if any donor path remains, a path points into another checkout, a python shebang points outside the new venv, or an editable install points at a path missing or empty in the new worktree, the clone is discarded. Venvs holding nothing beyond pip/setuptools, or a non-editable install of a local directory (whose copied sources may differ on this branch), are never donors. Commands that create the venv themselves (`uv venv`, `python -m venv`, `virtualenv`) get no clone.
- Donors that commit anything under `node_modules`, `.venv` or `venv` (any case) are never used. Clones are staged under a temp name and renamed into place only when complete.
- Clones use APFS `clonefile` (macOS) or `--reflink=always` (Linux) and share blocks until a file changes; without copy-on-write nothing is copied.

The install command then runs as an incremental no-op. The hook never blocks a command; any error (or a heredoc in the command) leaves the command to run unchanged. Submodules, bare repos and checkouts outside `.claude/worktrees/` are never touched.

### Measured

A marketplace worktree took 35–70 s and ~0.9 GB, against ~3 GB for a fresh install. The follow-up `npm install` then ran in 18 s.

### Caveats

- Only npm lockfiles are cloned (no pnpm or yarn).
- `rm -rf node_modules` in one command and `npm install` in the next restores a clone; do both in one command (or use `npm ci`) for a truly clean install.
- `du` counts cloned blocks in full, so it overstates what deleting a worktree frees.
- A donor that deleted its last patch without reinstalling still has the patched package, and a clone from it carries that until `npm install` reapplies patches.
- Venv freshness is judged by mtime: if a donor pulled a requirements bump without reinstalling and then installed something unrelated, the clone carries the old pins until you run `pip install -r …`.
- Code generated into `node_modules` (e.g. `prisma generate`) and native modules come from the donor; rerun those steps if your branch changes them.
