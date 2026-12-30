#!/usr/bin/env bash
# Print the root of every registered .claude worktree of the given repos (absolute paths) that is in use: a process has
# its cwd inside it, git has it locked, a compose stack's config or a container's bind mount (running or stopped) lives in it,
# or a non-deps file changed in the last RECENT_MIN minutes (default 360; an idle subagent holds no cwd between commands).
# Exits non-zero if any check cannot run, so callers fail closed.
set -uo pipefail
. "$(dirname "$0")/lib.sh"
roots="" locks=""; trap 'rm -f "$roots" "$locks"' EXIT
roots=$(mktemp) && locks=$(mktemp) || { echo "inuse: mktemp failed" >&2; exit 1; }
for r in "$@"; do
  r=$(cd "$r" && pwd -P) || { echo "inuse: cannot resolve repo path" >&2; exit 1; }   # git reports physical paths
  wl=$(git -C "$r" worktree list --porcelain) || { echo "inuse: git worktree list failed: $r" >&2; exit 1; }
  awk -v d="$r/.claude/worktrees/" '/^worktree /{w=substr($0,10); if (index(w,d)==1) print w}' <<< "$wl" >> "$roots" || { echo "inuse: writing roots failed" >&2; exit 1; }
  awk '/^worktree /{w=substr($0,10)} /^locked/{print w}' <<< "$wl" >> "$locks" || { echo "inuse: writing locks failed" >&2; exit 1; }
done
[ -s "$roots" ] || exit 0

# Paths at or inside a worktree, mapped by prefix to every root that encloses them (nested worktrees included).
under_roots() { awk 'NR==FNR{r[$0]=1; next} {for (x in r) if ($0==x || index($0, x"/")==1) print x}' "$roots" -; }

under_roots < "$locks" || { echo "inuse: lock mapping failed" >&2; exit 1; }

cwds=$(lsof -d cwd -Fn 2>/dev/null) || { echo "inuse: lsof failed" >&2; exit 1; }
sed -n 's/^n//p' <<< "$cwds" | under_roots || { echo "inuse: cwd mapping failed" >&2; exit 1; }

docker_state; ds=$?
[ $ds != 2 ] || { echo "inuse: cannot tell whether Docker is running" >&2; exit 1; }
# Also print each path's physical spelling (a file's parent dir), undoing Docker Desktop's /host_mnt prefix.
spellings() {
  sed 's#^/host_mnt/#/#' | while IFS= read -r m; do
    [ -n "$m" ] || continue
    printf '%s\n' "$m" || exit 1
    [ -d "$m" ] || m=$(dirname "$m")
    # An unreadable source (another uid's 0700 dir) keeps only its literal spelling.
    if [ -d "$m" ] && phys=$(cd "$m" 2>/dev/null && pwd -P); then printf '%s\n' "$phys" || exit 1; fi
  done
}
if [ $ds = 0 ]; then
  # Stopped stacks and containers count too: the user may keep them, and their data can live in the worktree.
  stacks=$(docker compose ls -a --format json) || { echo "inuse: docker compose ls failed" >&2; exit 1; }
  cfgs=$(jq -r '.[] | .ConfigFiles' <<< "$stacks") || { echo "inuse: parsing compose stacks failed" >&2; exit 1; }
  printf '%s\n' "$cfgs" | tr ',' '\n' | spellings | under_roots || { echo "inuse: stack mapping failed" >&2; exit 1; }
  ids=$(docker ps -aq) || { echo "inuse: docker ps failed" >&2; exit 1; }
  if [ -n "$ids" ]; then
    fmt='{{range .Mounts}}{{println .Source}}{{end}}'
    if ! mounts=$(docker inspect --format "$fmt" $ids 2>/dev/null); then
      # A concurrent `compose down` can remove a listed container, so retry one by one and ignore only vanished ones.
      mounts=""
      for id in $ids; do
        if out=$(docker inspect --format "$fmt" "$id" 2>&1); then mounts=$mounts$'\n'$out; continue; fi
        case $out in *[Nn]"o such object"*|*[Nn]"o such container"*) ;; *) echo "inuse: docker inspect failed: $out" >&2; exit 1 ;; esac
      done
    fi
    printf '%s\n' "$mounts" | spellings | under_roots || { echo "inuse: mount mapping failed" >&2; exit 1; }
  fi
fi

pids=()
while IFS= read -r w; do
  { out=$(find "$w" \( -name .git -o -name node_modules -o -name .venv -o -name '.*_cache' \) -prune \
      -o -type f -mmin -"${RECENT_MIN:-360}" -print -quit 2>/dev/null) || out=unreadable   # a failed scan counts as in use
    [ -z "$out" ] || printf '%s\n' "$w"; } &
  pids+=($!)
done < "$roots" || { echo "inuse: reading roots failed" >&2; exit 1; }
for p in ${pids[@]+"${pids[@]}"}; do wait "$p" || { echo "inuse: writing result failed" >&2; exit 1; }; done
