#!/usr/bin/env bash
# List leftover .trash-* dirs of the repos in <survey-dir>/repos.txt, rewrite <survey-dir>/trash.tsv (path, MB) and show
# their delete errors. Used by the survey, and again after an apply run: what is listed here was not freed.
set -uo pipefail
. "$(dirname "$0")/lib.sh"
OUT=${1:?usage: trash-report.sh <survey-dir>}
[ -r "$OUT/repos.txt" ] || { echo "no survey repo list in $OUT" >&2; exit 1; }
# Printed from a variable so the listing still shows when a full disk blocks the file.
list=$(while IFS= read -r r; do
  for t in "$r"/.claude/worktrees/.trash-*; do
    if [ -d "$t" ] && [ ! -L "$t" ]; then printf '%s\t%s\n' "$t" "$(du -sm "$t" 2>/dev/null | cut -f1)"; fi
  done
done < "$OUT/repos.txt")
if [ -z "$list" ]; then : > "$OUT/trash.tsv"; echo "no leftover trash dirs"; exit 0; fi
printf '%s\n' "$list" > "$OUT/trash.tsv"
printf '%s\n' "$list" | awk -F'\t' '{s+=$2; print "  "$1"  "$2" MB"} END{printf "leftover trash dirs: %d, %.1f GB -> %s (path, MB)\n", NR, s/1024, f}' f="$OUT/trash.tsv"
log=$TRASH_LOG
if [ -f "$log" ] && [ ! -L "$log" ]; then
  # Only rm errors about the leftover trash dirs, control characters stripped.
  errs=$(printf '%s\n' "$list" | cut -f1 | grep -F -f - "$log" | grep '^rm: ' | tr -d '\000-\010\013-\037\177' | tail -3)
  [ -z "$errs" ] || { echo "delete errors from $log:"; printf '%s\n' "$errs"; }
fi
