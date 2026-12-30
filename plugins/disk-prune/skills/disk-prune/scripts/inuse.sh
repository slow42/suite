#!/usr/bin/env bash
# Print the root of every registered .claude worktree of the given repos (absolute paths) that is in use: a process has
# its cwd inside it, git has it locked, a running compose stack's config or a running container's bind mount lives in it,
# or a non-deps file changed in the last RECENT_MIN minutes (default 360; an idle subagent holds no cwd between commands).
# Exits non-zero if any check cannot run, so callers fail closed.
set -uo pipefail
. "$(dirname "$0")/lib.sh"
roots=$(mktemp); locks=$(mktemp); trap 'rm -f "$roots" "$locks"' EXIT
for r in "$@"; do
  wl=$(git -C "$r" worktree list --porcelain) || { echo "inuse: git worktree list failed: $r" >&2; exit 1; }
  awk -v d="$r/.claude/worktrees/" '/^worktree /{w=substr($0,10); if (index(w,d)==1) print w}' <<< "$wl" >> "$roots"
  awk '/^worktree /{w=substr($0,10)} /^locked/{print w}' <<< "$wl" >> "$locks"
done
[ -s "$roots" ] || exit 0

# Paths at or inside a worktree, mapped by prefix to every root that encloses them (nested worktrees included).
under_roots() { awk 'NR==FNR{r[$0]=1; next} {for (x in r) if ($0==x || index($0, x"/")==1) print x}' "$roots" -; }

under_roots < "$locks" || { echo "inuse: lock mapping failed" >&2; exit 1; }

cwds=$(lsof -d cwd -Fn 2>/dev/null) || { echo "inuse: lsof failed" >&2; exit 1; }
sed -n 's/^n//p' <<< "$cwds" | under_roots || { echo "inuse: cwd mapping failed" >&2; exit 1; }

docker_state; ds=$?
[ $ds != 2 ] || { echo "inuse: cannot tell whether Docker is running" >&2; exit 1; }
if [ $ds = 0 ]; then
  stacks=$(docker compose ls --format json) || { echo "inuse: docker compose ls failed" >&2; exit 1; }
  cfgs=$(jq -r '.[] | select(.Status | test("running|restarting|paused")) | .ConfigFiles' <<< "$stacks") \
    || { echo "inuse: parsing compose stacks failed" >&2; exit 1; }
  tr ',' '\n' <<< "$cfgs" | under_roots || { echo "inuse: stack mapping failed" >&2; exit 1; }
  ids=$(docker ps -q) || { echo "inuse: docker ps failed" >&2; exit 1; }
  if [ -n "$ids" ]; then
    mounts=$(docker inspect --format '{{range .Mounts}}{{println .Source}}{{end}}' $ids) \
      || { echo "inuse: docker inspect failed" >&2; exit 1; }
    # Docker Desktop may prefix /host_mnt, and a source may be a symlinked path, so map both spellings.
    sed 's#^/host_mnt/#/#' <<< "$mounts" | while IFS= read -r m; do
      printf '%s\n' "$m"; if [ -n "$m" ] && [ -d "$m" ]; then (cd "$m" && pwd -P); fi
    done | under_roots || { echo "inuse: mount mapping failed" >&2; exit 1; }
  fi
fi

while IFS= read -r w; do
  { out=$(find "$w" \( -name .git -o -name node_modules -o -name .venv -o -name '.*_cache' \) -prune \
      -o -type f -mmin -"${RECENT_MIN:-360}" -print -quit 2>/dev/null) || out=unreadable   # a failed scan counts as in use
    [ -z "$out" ] || printf '%s\n' "$w"; } &
done < "$roots"; wait
