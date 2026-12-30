#!/usr/bin/env bash
# Print the root of every registered .claude worktree of the given repos (absolute paths) that is in use: a process has
# its cwd inside it, git has it locked, a running compose stack's config lives in it, or a non-deps file changed in the
# last RECENT_MIN minutes (default 360; an idle subagent holds no cwd between commands).
# Exits non-zero if any check cannot run, so callers fail closed.
set -uo pipefail
roots=$(mktemp); trap 'rm -f "$roots"' EXIT
for r in "$@"; do
  wl=$(git -C "$r" worktree list --porcelain) || { echo "inuse: git worktree list failed: $r" >&2; exit 1; }
  awk -v d="$r/.claude/worktrees/" '/^worktree /{w=substr($0,10); if (index(w,d)==1) print w}' <<< "$wl" >> "$roots"
  awk -v d="$r/.claude/worktrees/" '/^worktree /{w=substr($0,10)} /^locked/ && index(w,d)==1 {print w}' <<< "$wl"
done
[ -s "$roots" ] || exit 0

# Paths that point inside a worktree, mapped to its root by prefix.
under_roots() { awk 'NR==FNR{r[$0]=1; next} {for (x in r) if ($0==x || index($0, x"/")==1) print x}' "$roots" -; }

cwds=$(lsof -d cwd -Fn 2>/dev/null) || { echo "inuse: lsof failed" >&2; exit 1; }
sed -n 's/^n//p' <<< "$cwds" | under_roots

if docker info >/dev/null 2>&1; then   # Docker not running means no running stacks
  stacks=$(docker compose ls --format json) || { echo "inuse: docker compose ls failed" >&2; exit 1; }
  jq -r '.[] | select(.Status | test("running|restarting|paused")) | .ConfigFiles' <<< "$stacks" | tr ',' '\n' | under_roots
fi

while read -r w; do
  [ -n "$(find "$w" -maxdepth 4 \( -name .git -o -name node_modules -o -name .venv -o -name '.*_cache' \) -prune \
    -o -type f -mmin -"${RECENT_MIN:-360}" -print -quit 2>/dev/null)" ] && echo "$w" &
done < "$roots"; wait
