#!/usr/bin/env bash
# Tear down the named compose projects (with volumes) in parallel, then prune unused images, volumes and build cache.
# Usage: prune-docker.sh [project ...]   (no args = prune only)
set -uo pipefail
DISK=${DISK:-$( [ -d /System/Volumes/Data ] && echo /System/Volumes/Data || echo / )}  # macOS data volume, else root
for p in "$@"; do docker compose -p "$p" down -v --remove-orphans >/dev/null 2>&1 & done; wait
docker builder prune -af >"${TMPDIR:-/tmp}/builder-prune.log" 2>&1 &   # independent of images/volumes
docker image prune -af | tail -1
docker volume prune -af | tail -1
wait; tail -1 "${TMPDIR:-/tmp}/builder-prune.log"
df -h "$DISK" | tail -1
