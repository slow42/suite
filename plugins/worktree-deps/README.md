# worktree-deps (Claude Code only)

Worktrees under `.claude/worktrees/` (subagent `isolation: "worktree"`, `EnterWorktree`, `/wt`) get copy-on-write clones of `node_modules` and `.venv` instead of fresh multi-GB installs. Worktree creation and removal stay Claude Code's own; nothing changes until an agent installs dependencies.

suite-sync enables it automatically; to install by hand: `/plugin install worktree-deps --marketplace slow42/suite`.

## How it works

A `PreToolUse` hook on Bash looks for install commands (`npm ci`/`install`, `pip install`, `python -m venv`, `uv sync`/`pip install`/`venv`). When one targets a registered `.claude/worktrees/<name>` checkout that is missing its deps, the hook first clones them from the main checkout or a sibling worktree:

- **npm**: per `package-lock.json`, the lockfile and every `package.json`, `.npmrc` and `patches/` file under it must be byte-identical in both working trees, and the donor's `node_modules/.package-lock.json` must agree with its lockfile (no stale or hand-modified install). Each workspace's `node_modules` is cloned.
- **Python**: every requirements/constraints/pyproject/lock/`.python-version` file must be byte-identical, and the donor venv must be newer than those files. Absolute paths in scripts, `.pth` files and editable-install redirectors are rewritten to the new worktree; if any donor path remains, the clone is discarded.
- Clones use APFS `clonefile` (macOS) or `--reflink=always` (Linux) and share blocks until a file changes; without copy-on-write nothing is copied.

The install command then runs as an incremental no-op. `npm ci` over a clone is denied with a message, because it would delete the clone and reinstall everything: run `npm install`, or prefix `WORKTREE_DEPS_ALLOW_CI=1` to force it. Any error leaves the command to run unchanged. Submodules, bare repos and checkouts outside `.claude/worktrees/` are never touched.

## Measured

A marketplace worktree took ~70 s and ~0.9 GB, against ~3 GB for a fresh install. The follow-up `npm install` then ran in 18 s.

## Caveats

- Only npm lockfiles are cloned (no pnpm or yarn).
- `du` counts cloned blocks in full, so it overstates what deleting a worktree frees.
