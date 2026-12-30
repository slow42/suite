#!/usr/bin/env bash
# Delete regenerable dirs (dir paths on stdin, from survey's deps.tsv column 2) inside worktrees, keeping code and git state.
# Re-checks each worktree is idle (inuse.sh) and each dir is a real, gitignored dir; renames into the repo's trash, then a detached job deletes it.
set -uo pipefail
here=$(dirname "$0"); repos=(); ok=0; mb=0
paths=$(cat); [ -n "$paths" ] || { echo "nothing to strip"; exit 0; }
busy=$(sed -n 's#^\(.*\)/\.claude/worktrees/.*#\1#p' <<< "$paths" | sort -u | tr '\n' '\0' | xargs -0 bash "$here/inuse.sh")
while read -r d; do
  [ -e "$d" ] || continue   # its worktree was removed in the same run
  w=$(sed -n 's#^\(.*/\.claude/worktrees/[^/]*\)/.*#\1#p' <<< "$d"); r=${w%/.claude/worktrees/*}
  [ -n "$w" ] && [ -d "$d" ] && [ ! -L "$d" ] || { echo "SKIP not a dir inside a worktree: $d"; continue; }
  grep -qxF "$w" <<< "$busy" && { echo "SKIP worktree in use: $d"; continue; }
  git -C "$w" check-ignore -q "${d#"$w"/}" 2>/dev/null || { echo "SKIP not gitignored: $d"; continue; }
  mkdir -p "$r/.claude/worktrees/.trash" && mv "$d" "$r/.claude/worktrees/.trash/$(basename "$w").$(tr / _ <<< "${d#"$w"/}").$$" \
    && ok=$((ok+1)) && repos+=("$r")
done <<< "$paths"
echo "stripped: $ok dirs (space frees as background delete runs; reinstall deps before using those worktrees)"
for r in $(printf '%s\n' "${repos[@]}" | sort -u); do
  nohup bash -c 'ls -d "$1"/.claude/worktrees/.trash/* 2>/dev/null | xargs -P 8 -I{} rm -rf {}' _ "$r" >/dev/null 2>&1 &
done
