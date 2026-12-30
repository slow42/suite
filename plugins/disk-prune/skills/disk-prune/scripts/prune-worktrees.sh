#!/usr/bin/env bash
# Remove worktrees listed (one absolute path per line) on stdin, keeping their branches.
# Each dir is renamed into a fresh trash dir in <repo>/.claude/worktrees (gitignored, instant, same volume), only its own
# metadata entry is removed, then exactly those trash dirs are deleted in a detached job so the call returns at once.
# Refuses worktrees in use (inuse.sh, which must succeed), mid-bisect/rebase/merge, with tracked edits or with initialized submodules;
# --untracked-ok allows untracked files.
set -uo pipefail
here=$(dirname "$0"); . "$here/lib.sh"
UNTR_OK=0; [ "${1:-}" = "--untracked-ok" ] && UNTR_OK=1
paths=$(cat); [ -n "$paths" ] || { echo "nothing to remove"; exit 0; }
repos=$(printf '%s\n' "$paths" | while read -r p; do if [ -d "$p" ]; then repo_of "$p" || :; fi; done | sort -u) \
  || { echo "ABORT: listing repos failed"; exit 1; }
busy=$(printf '%s\n' "$repos" | tr '\n' '\0' | xargs -0 bash "$here/inuse.sh") || { echo "ABORT: in-use check failed"; exit 1; }
trashes=(); ok=0
while read -r p; do
  [ -d "$p" ] || { echo "SKIP missing: $p"; continue; }
  [ "$(worktree_of "$p")" = "$p" ] || { echo "SKIP not a registered .claude worktree root: $p"; continue; }
  r=$(repo_of "$p")
  has_line "$busy" "$p" && { echo "SKIP in use: $p"; continue; }
  mid_operation "$p" && { echo "SKIP bisect, rebase, merge or cherry-pick in progress: $p"; continue; }
  st=$(git -C "$p" status --porcelain --untracked-files=normal 2>/dev/null) || { echo "SKIP status failed: $p"; continue; }
  if ! git -C "$p" symbolic-ref -q HEAD >/dev/null && [ -z "$(git -C "$p" for-each-ref --contains HEAD --count=1 refs/heads refs/remotes refs/tags)" ]; then
    echo "SKIP detached HEAD not on any ref: $p"; continue; fi
  tracked=$(printf '%s\n' "$st" | sed -e '/^??/d' -e '/^$/d') || { echo "SKIP status failed: $p"; continue; }
  [ -z "$tracked" ] || { echo "SKIP tracked edits: $p"; continue; }
  if [ $UNTR_OK = 0 ] && [[ $'\n'$st == *$'\n??'* ]]; then echo "SKIP untracked files: $p"; continue; fi
  has_submodules "$p" && { echo "SKIP initialized submodules: $p"; continue; }
  busy_now "$r" "$p" && { echo "SKIP in use (re-check): $p"; continue; }
  t=$(new_trash "$r") || { echo "SKIP unsafe trash location: $p"; continue; }
  mv "$p" "$t/" || { rmdir "$t" 2>/dev/null; echo "SKIP move failed: $p (check $t)"; continue; }
  # With the dir gone, `worktree remove` drops just this entry, unlike `prune`, which also drops other missing ones.
  if git -C "$r" worktree remove "$p"; then trashes+=("$t"); ok=$((ok+1))
  elif mv "$t/$(basename "$p")" "$p"; then rmdir "$t" 2>/dev/null; echo "SKIP metadata removal failed, restored: $p"
  else : > "$t/.keep"; echo "SKIP metadata removal and restore failed, NOT deleted, worktree is now at: $t/$(basename "$p")"; fi
done < <(printf '%s\n' "$paths")   # not a here-string, which needs temp space
echo "removed: $ok (space frees as background delete runs)"
bg_delete "${trashes[@]:-}"
