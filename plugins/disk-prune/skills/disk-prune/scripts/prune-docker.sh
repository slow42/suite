#!/usr/bin/env bash
# Tear down named compose projects in parallel, then run only the prunes asked for.
# Usage: prune-docker.sh [--images] [--volumes <approved-list-file>] [--build-cache] [--with-volumes <project>]... [project ...]
# Bare projects keep their volumes; --with-volumes <project> also deletes that project's volumes. List each project once.
# --volumes removes only the names in the file (the survey's unused_volumes.txt the user approved); in-use ones are refused by Docker.
set -uo pipefail
DISK=${DISK:-$( [ -d /System/Volumes/Data ] && echo /System/Volumes/Data || echo / )}  # macOS data volume, else root
IMG=0 VOLS="" BLD=0; projects=()   # entries are v:<project> (delete volumes) or k:<project> (keep)
while [ $# -gt 0 ]; do case $1 in
  --images) IMG=1;; --volumes) VOLS=$2; shift;; --build-cache) BLD=1;; --with-volumes) projects+=("v:$2"); shift;;
  -*) echo "unknown option: $1" >&2; exit 2;; *) projects+=("k:$1");; esac; shift; done
# Re-check state right before down: anything not fully exited/created/dead is live and skipped.
for e in ${projects[@]+"${projects[@]}"}; do
  p=${e#?:}; flag=""; [ "${e%%:*}" = v ] && flag=-v
  states=$(docker ps -a --filter "label=com.docker.compose.project=$p" --format '{{.State}}') || { echo "SKIP state check failed: $p"; continue; }
  live=$(printf '%s\n' "$states" | sed -E '/^(exited|created|dead)?$/d') || { echo "SKIP state check failed: $p"; continue; }
  [ -z "$live" ] || { echo "SKIP live stack: $p"; continue; }
  { err=$(docker compose -p "$p" down $flag --remove-orphans 2>&1 >/dev/null) || echo "FAILED down: $p: $err"; } &
done; wait
# Independent of images/volumes; piped rather than logged to a temp file, which a full disk cannot create.
[ $BLD = 1 ] && { docker builder prune -af 2>&1 | tail -1 | sed 's/^/build cache: /' & }
[ $IMG = 1 ] && docker image prune -af | tail -1
if [ -n "$VOLS" ]; then
  n=0
  while read -r v; do
    [ -n "$v" ] || continue
    if err=$(docker volume rm "$v" 2>&1 >/dev/null); then n=$((n+1)); else echo "FAILED volume rm: $v: $err"; fi
  done < "$VOLS"
  echo "volumes removed: $n"
fi
wait
df -h "$DISK" | tail -1
