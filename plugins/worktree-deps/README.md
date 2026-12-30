# worktree-deps (Claude Code only)

Every git worktree Claude Code creates (`EnterWorktree`, `/wt`, `--worktree`, subagent `isolation: "worktree"`) gets copy-on-write clones of its dependency dirs instead of a fresh install, so a new worktree costs its source checkout (~0.3 GB in a large repo) rather than several GB of `node_modules` and `.venv`.

suite-sync enables it automatically; to install by hand: `/plugin install worktree-deps --marketplace slow42/suite`.

## How it works

- A `WorktreeCreate` hook replaces Claude Code's default creation with the same result: `.claude/worktrees/<name>`, branch `worktree-<name>`, base from `worktree.baseRef`, `.worktreeinclude` files copied.
- It then clones `node_modules` (per lockfile dir, workspace packages included) and `.venv`/`venv` from the main checkout or the newest registered sibling worktree without tracked edits whose dependency specs have identical git blobs: lockfile, every `package.json`, `.npmrc` and `patches/` under the lockfile dir for JS; every requirements/pyproject/lock file for Python. No match, no clone: the agent installs as before. Donors are your own checkouts, so a hand-patched `node_modules` in one of them would propagate; reinstall there if you suspect that.
- Clones use APFS `clonefile` on macOS and `--reflink=always` on Linux and share disk blocks until a file changes; without copy-on-write support nothing is copied. Cloned venvs get the donor's absolute path rewritten in scripts, `.pth` files and editable-install finders. Clone failures never fail creation.
- Since the hook made the worktree, a `WorktreeRemove` hook removes it: renamed into a temp trash dir and deleted in the background; the branch is deleted only when another ref already holds its tip.

## Caveats

- After a lockfile change, update incrementally (`npm install`, `pip install -r …`). `npm ci` deletes the clone and pays for a full install.
- `worktree.sparsePaths` is not applied to hook-created worktrees.
- `du` counts cloned blocks in full, so it overstates what deleting a worktree frees.
