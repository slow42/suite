#!/usr/bin/env python3
"""WorktreeRemove hook: remove a worktree that worktree_create.py made. Claude Code no longer removes it itself.
The dir is renamed into a fresh trash dir (instant), then deleted by a detached process so large node_modules don't block.
The branch is deleted only when another ref already holds its tip, so no commit can be lost."""
from __future__ import annotations

import json
import subprocess
import sys
import tempfile
from pathlib import Path


def git(*args: str, cwd: Path) -> subprocess.CompletedProcess:
    return subprocess.run(["git", *args], cwd=cwd, capture_output=True, text=True, timeout=60)


def main() -> int:
    path = Path(json.load(sys.stdin)["worktree_path"])
    if not path.exists():
        return 0
    common = git("rev-parse", "--path-format=absolute", "--git-common-dir", cwd=path)
    if common.returncode != 0:
        print(f"worktree-remove: not a git worktree: {path}", file=sys.stderr)
        return 1
    root = Path(common.stdout.strip()).parent
    wt_dir = root / ".claude/worktrees"
    listing = git("worktree", "list", "--porcelain", cwd=root).stdout
    if path.parent != wt_dir or f"worktree {path}\n" not in listing + "\n" or any(p.is_symlink() for p in (root / ".claude", wt_dir)):
        print(f"worktree-remove: refusing, not a registered worktree under {wt_dir}: {path}", file=sys.stderr)
        return 1
    branch = git("symbolic-ref", "--short", "-q", "HEAD", cwd=path).stdout.strip()
    trash = Path(tempfile.mkdtemp(prefix=".trash-", dir=wt_dir))
    path.rename(trash / path.name)
    git("worktree", "prune", cwd=root)
    if branch:
        holders = git("for-each-ref", "--contains", f"refs/heads/{branch}", "--format=%(refname)", cwd=root).stdout.split()
        if any(h != f"refs/heads/{branch}" and not h.endswith("/HEAD") for h in holders):
            git("branch", "-D", branch, cwd=root)
    subprocess.Popen(["rm", "-rf", str(trash)], start_new_session=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return 0


if __name__ == "__main__":
    sys.exit(main())
