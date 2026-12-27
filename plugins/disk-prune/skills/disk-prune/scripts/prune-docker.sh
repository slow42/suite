#!/usr/bin/env bash
# Tear down named compose projects (with volumes) in parallel, then run only the prunes asked for.
# Usage: prune-docker.sh [--images] [--volumes <approved-list-file>] [--build-cache] [project ...]
# --volumes removes only the names in the file (the survey's unused_volumes.txt the user approved); in-use ones are refused by Docker.
set -uo pipefail
DISK=${DISK:-$( [ -d /System/Volumes/Data ] && echo /System/Volumes/Data || echo / )}  # macOS data volume, else root
IMG=0 VOLS="" BLD=0; projects=()
while [ $# -gt 0 ]; do case $1 in --images) IMG=1;; --volumes) VOLS=$2; shift;; --build-cache) BLD=1;; *) projects+=("$1");; esac; shift; done
# Re-check state right before down -v: anything not fully exited/created/dead is live and skipped.
for p in "${projects[@]}"; do
  states=$(docker ps -a --filter "label=com.docker.compose.project=$p" --format '{{.State}}') || { echo "SKIP state check failed: $p"; continue; }
  if grep -qvE '^(exited|created|dead)$' <<< "$states" && [ -n "$states" ]; then echo "SKIP live stack: $p"; continue; fi
  docker compose -p "$p" down -v --remove-orphans >/dev/null 2>&1 &
done; wait
log=$(mktemp)
[ $BLD = 1 ] && { docker builder prune -af >"$log" 2>&1 & }   # independent of images/volumes
[ $IMG = 1 ] && docker image prune -af | tail -1
[ -n "$VOLS" ] && { n=0; while read -r v; do [ -n "$v" ] && docker volume rm "$v" >/dev/null 2>&1 && n=$((n+1)); done < "$VOLS"; echo "volumes removed: $n"; }
wait; [ $BLD = 1 ] && tail -1 "$log"; rm -f "$log"
df -h "$DISK" | tail -1
