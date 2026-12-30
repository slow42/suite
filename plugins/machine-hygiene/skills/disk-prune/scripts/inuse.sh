#!/usr/bin/env bash
# Print the root of every registered .claude worktree of the given repos (absolute paths) that is in use: a process has
# its cwd inside it, git has it locked, a compose stack's config or a container's bind mount (running or stopped) lives in it,
# or a non-deps file changed in the last RECENT_MIN minutes (default 360; an idle subagent holds no cwd between commands).
# Exits non-zero if any check cannot run, so callers fail closed.
set -uo pipefail
. "$(dirname "$0")/lib.sh"
# Lists live in variables: temp files, here-strings and heredocs all fail on a full disk, which is when this runs.
roots="" locks=""
for r in "$@"; do
  [ -n "$r" ] || continue   # `cd ""` would silently check the current directory's repo
  r=$(cd "$r" && pwd -P) || { echo "inuse: cannot resolve repo path" >&2; exit 1; }   # git reports physical paths
  wl=$(git -C "$r" worktree list --porcelain) || { echo "inuse: git worktree list failed: $r" >&2; exit 1; }
  out=$(printf '%s\n' "$wl" | awk -v d="$r/.claude/worktrees/" '/^worktree /{w=substr($0,10); if (index(w,d)==1) print w}') \
    || { echo "inuse: listing roots failed" >&2; exit 1; }
  [ -z "$out" ] || roots=$roots$out$'\n'
  out=$(printf '%s\n' "$wl" | awk '/^worktree /{w=substr($0,10)} /^locked/{print w}') || { echo "inuse: listing locks failed" >&2; exit 1; }
  [ -z "$out" ] || locks=$locks$out$'\n'
done
[ -n "$roots" ] || exit 0

# Paths at or inside a worktree, mapped by prefix to every root that encloses them (nested worktrees included).
under_roots() {
  { printf '%s\001\n' "$roots"; cat; } \
    | awk '$0=="\001"{paths=1; next} !paths{if ($0!="") r[$0]=1; next} {for (x in r) if ($0==x || index($0, x"/")==1) print x}'
}

printf '%s' "$locks" | under_roots || { echo "inuse: lock mapping failed" >&2; exit 1; }

cwds=$(cwd_paths) || { echo "inuse: lsof failed" >&2; exit 1; }
printf '%s\n' "$cwds" | under_roots || { echo "inuse: cwd mapping failed" >&2; exit 1; }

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
  cfgs=$(printf '%s\n' "$stacks" | jq -r '.[] | .ConfigFiles') || { echo "inuse: parsing compose stacks failed" >&2; exit 1; }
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

deps_expr
printf '%s' "$roots" | {
  pids=()
  while IFS= read -r w; do
    # -mindepth 1: a worktree that is itself named like a deps dir must still be scanned.
    { out=$(find "$w" -mindepth 1 \( -name .git -o "${DEPS_EXPR[@]}" \) -prune \
        -o -type f -mmin -"${RECENT_MIN:-360}" -print -quit 2>/dev/null) || out=unreadable   # a failed scan counts as in use
      [ -z "$out" ] || printf '%s\n' "$w"; } &
    pids+=($!)
  done
  for p in ${pids[@]+"${pids[@]}"}; do wait "$p" || exit 1; done
} || { echo "inuse: recent-file check failed" >&2; exit 1; }
