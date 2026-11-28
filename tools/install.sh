#!/usr/bin/env bash
# Install the CLI tools in uv-tools.txt. Idempotent: re-running upgrades to the pinned version.
set -euo pipefail
command -v uv >/dev/null || { echo "install uv first: https://docs.astral.sh/uv/" >&2; exit 1; }
while read -r spec; do
  [[ -z "$spec" || "$spec" == \#* ]] && continue
  uv tool install --force --python 3.13 "$spec"
done < "$(dirname "$0")/uv-tools.txt"
