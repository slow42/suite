#!/usr/bin/env bash
# Tear down named compose projects (with volumes) in parallel, then run only the prunes asked for.
# Usage: prune-docker.sh [--images] [--volumes] [--build-cache] [project ...]
# --volumes deletes every named volume no container uses, not just these projects': confirm that list first.
set -uo pipefail
DISK=${DISK:-$( [ -d /System/Volumes/Data ] && echo /System/Volumes/Data || echo / )}  # macOS data volume, else root
IMG=0 VOL=0 BLD=0; projects=()
for a in "$@"; do case $a in --images) IMG=1;; --volumes) VOL=1;; --build-cache) BLD=1;; *) projects+=("$a");; esac; done
# Re-check state right before down -v: anything not fully exited/created/dead is live and skipped.
for p in "${projects[@]}"; do
  live=$(docker ps -a --filter "label=com.docker.compose.project=$p" --format '{{.State}}' | grep -cvE '^(exited|created|dead)$')
  if [ "$live" -gt 0 ]; then echo "SKIP live stack: $p"; continue; fi
  docker compose -p "$p" down -v --remove-orphans >/dev/null 2>&1 &
done; wait
log=$(mktemp)
[ $BLD = 1 ] && { docker builder prune -af >"$log" 2>&1 & }   # independent of images/volumes
[ $IMG = 1 ] && docker image prune -af | tail -1
[ $VOL = 1 ] && docker volume prune -af | tail -1
wait; [ $BLD = 1 ] && tail -1 "$log"; rm -f "$log"
df -h "$DISK" | tail -1
