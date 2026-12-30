#!/usr/bin/env bash
# Delete regenerable dirs (dir paths on stdin, from survey's deps.tsv column 2) inside worktrees, keeping code and git state.
# Each dir must be a real, gitignored dir physically inside a registered, idle .claude worktree (inuse.sh, which must
# succeed); it is renamed into a fresh trash dir, which a detached job deletes at once, so a killed run leaves no backlog.
set -uo pipefail
here=$(dirname "$0"); . "$here/lib.sh"
paths=$(cat); [ -n "$paths" ] || { echo "nothing to strip"; exit 0; }
repos=$(printf '%s\n' "$paths" | while read -r d; do if [ -e "$d" ]; then repo_of "$d" || :; fi; done | sort -u) \
  || { echo "ABORT: listing repos failed"; exit 1; }
busy=$(printf '%s\n' "$repos" | tr '\n' '\0' | xargs -0 bash "$here/inuse.sh") || { echo "ABORT: in-use check failed"; exit 1; }
ok=0
while read -r d; do
  [ -e "$d" ] || continue   # its worktree was removed in the same run
  [ -d "$d" ] && [ ! -L "$d" ] || { echo "SKIP not a real dir: $d"; continue; }
  w=$(worktree_of "$d") || { echo "SKIP not inside a registered .claude worktree: $d"; continue; }
  case "$(cd "$d/.." && pwd -P)/" in "$(cd "$w" && pwd -P)/"*) ;; *) echo "SKIP reached through a symlink: $d"; continue;; esac
  has_line "$busy" "$w" && { echo "SKIP worktree in use: $d"; continue; }
  rel=${d#"$w"/}
  git -C "$w" check-ignore -q "${rel%/}/" 2>/dev/null || { echo "SKIP not gitignored: $d"; continue; }
  [ -z "$(find "$d" -maxdepth 3 -name .git -print -quit 2>/dev/null)" ] || { echo "SKIP holds a git checkout (pip -e src clone?): $d"; continue; }
  busy_now "$(repo_of "$w")" "$w" && { echo "SKIP in use (re-check): $d"; continue; }
  t=$(new_trash "$(repo_of "$w")") || { echo "SKIP unsafe trash location: $d"; continue; }
  if mv "$d" "$t/"; then bg_delete "$t"; ok=$((ok+1)); else rmdir "$t" 2>/dev/null; echo "SKIP move failed: $d (check $t)"; fi
done < <(printf '%s\n' "$paths")   # not a here-string, which needs temp space
echo "stripped: $ok dirs (space frees as background delete runs; reinstall deps before using those worktrees)"
