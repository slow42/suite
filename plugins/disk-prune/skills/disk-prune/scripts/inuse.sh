#!/usr/bin/env bash
# Print the root of every .claude worktree that is in use: a process has its cwd inside it, git has it locked, or a file
# outside deps changed in the last RECENT_MIN minutes (default 360; an idle subagent holds no cwd between commands).
# Args: repo paths (absolute). Running compose stacks are checked separately by survey.sh.
set -uo pipefail
{
  lsof -d cwd -Fn 2>/dev/null | sed -n 's#^n\(.*/\.claude/worktrees/[^/]*\).*#\1#p'
  for r in "$@"; do
    git -C "$r" worktree list --porcelain 2>/dev/null | awk '/^worktree /{w=substr($0,10)} /^locked/{print w}'
    for w in "$r"/.claude/worktrees/*/; do w=${w%/}
      [ -n "$(find "$w" -maxdepth 4 \( -name .git -o -name node_modules -o -name .venv -o -name '.*_cache' \) -prune \
        -o -type f -mmin -"${RECENT_MIN:-360}" -print -quit 2>/dev/null)" ] && echo "$w"
    done &
  done; wait
} | grep -v '/\.claude/worktrees/\.trash' | sort -u
