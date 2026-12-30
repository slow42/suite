#!/usr/bin/env bash
# Delete leftover trash dirs (paths on stdin, from survey's trash.tsv column 1), in the foreground so failures are seen.
# Each must be a real .trash-XXXXXX dir in a repo's .claude/worktrees, hold no still-registered worktree and be idle.
set -uo pipefail
here=$(dirname "$0"); . "$here/lib.sh"

# holds_live_worktree <repo> <trash dir>: git still registers one of its worktrees at a path that no longer exists.
# Asked of git by path, since a moved worktree's own relative gitdir no longer resolves.
holds_live_worktree() {
  local r=$1 g orig wl
  wl=$(git -C "$r" worktree list --porcelain 2>/dev/null) || return 0
  for g in "$2"/*/.git "$2"/.[!.]*/.git; do
    [ -f "$g" ] || continue
    orig=${g%/.git}; orig=$r/.claude/worktrees/${orig##*/}
    [ ! -e "$orig" ] && has_line "$wl" "worktree $orig" && return 0
  done
  return 1
}

ok=0
while IFS= read -r t; do
  [ -n "$t" ] || continue
  case ${t##*/} in .trash-??????) ;; *) echo "SKIP not a trash dir: $t"; continue ;; esac
  [ -d "$t" ] && [ ! -L "$t" ] || { echo "SKIP missing or not a real dir: $t"; continue; }
  r=$(cd "$t/../../.." && pwd -P) && [ "$(cd "$t" && pwd -P)" = "$r/.claude/worktrees/${t##*/}" ] \
    && [ ! -L "$r/.claude" ] && [ ! -L "$r/.claude/worktrees" ] || { echo "SKIP not in a repo's .claude/worktrees: $t"; continue; }
  [ ! -e "$t/.keep" ] && ! holds_live_worktree "$r" "$t" || { echo "SKIP holds a worktree that was never removed, recover it by hand: $t"; continue; }
  busy_now "$r" "$r/.claude/worktrees/${t##*/}" && { echo "SKIP in use: $t"; continue; }
  if err=$(rm -rf -- "$t" 2>&1); then ok=$((ok+1)); else echo "FAILED $t: $(printf '%s\n' "$err" | sed -n '1,3p')"; fi
done
echo "trash dirs deleted: $ok"
