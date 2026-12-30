#!/usr/bin/env bash
# Remove worktrees listed (one absolute path per line) on stdin, keeping their branches.
# Each dir is renamed into <repo>/.claude/worktrees/.trash (gitignored, instant, same volume), worktree metadata pruned,
# then the trash is deleted in a detached background job so the call returns at once.
# Refuses worktrees in use (inuse.sh) and ones with tracked edits; --untracked-ok also allows untracked files.
set -uo pipefail
busy=$(lsof -d cwd -Fn 2>/dev/null | sed -n 's/^n//p')
UNTR_OK=0; [ "${1:-}" = "--untracked-ok" ] && UNTR_OK=1
repos=(); ok=0
while read -r p; do
  [ -d "$p" ] || { echo "SKIP missing: $p"; continue; }
  r=${p%/.claude/worktrees/*}
  wl=$(git -C "$r" worktree list --porcelain 2>/dev/null) || { echo "SKIP worktree list failed: $p"; continue; }
  grep -qxF "worktree $p" <<< "$wl" || { echo "SKIP not a registered worktree: $p"; continue; }
  if awk -v p="$p" '$0=="worktree "p{f=1;next} /^worktree /{f=0} f&&/^locked/{x=1} END{exit !x}' <<< "$wl"; then
    echo "SKIP locked: $p"; continue; fi
  if grep -qE "^$(printf '%s' "$p" | sed 's/[][\.*^$+?(){}|/]/\\&/g')(/|$)" <<< "$busy"; then echo "SKIP process inside: $p"; continue; fi
  st=$(git -C "$p" status --porcelain 2>/dev/null) || { echo "SKIP status failed: $p"; continue; }
  if ! git -C "$p" symbolic-ref -q HEAD >/dev/null && [ -z "$(git -C "$p" for-each-ref --contains HEAD --count=1)" ]; then
    echo "SKIP detached HEAD not on any ref: $p"; continue; fi
  if grep -qv '^??' <<< "$st" && [ -n "$st" ]; then echo "SKIP tracked edits: $p"; continue; fi
  if [ $UNTR_OK = 0 ] && grep -q '^??' <<< "$st"; then echo "SKIP untracked files: $p"; continue; fi
  mkdir -p "$r/.claude/worktrees/.trash" && mv "$p" "$r/.claude/worktrees/.trash/$(basename "$p").$$" && ok=$((ok+1)) && repos+=("$r")
done
for r in $(printf '%s\n' "${repos[@]}" | sort -u); do git -C "$r" worktree prune; done
echo "removed: $ok (space frees as background delete runs)"
for r in $(printf '%s\n' "${repos[@]}" | sort -u); do
  nohup bash -c 'ls -d "$1"/.claude/worktrees/.trash/* 2>/dev/null | xargs -P 8 -I{} rm -rf {}' _ "$r" >/dev/null 2>&1 &
done
