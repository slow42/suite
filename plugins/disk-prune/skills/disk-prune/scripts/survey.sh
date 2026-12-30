#!/usr/bin/env bash
# Read-only survey of Docker stacks and .claude worktrees. Writes TSVs to $1 (default: mktemp dir) and prints a summary.
set -uo pipefail
DISK=${DISK:-$( [ -d /System/Volumes/Data ] && echo /System/Volumes/Data || echo / )}  # macOS data volume, else root
OUT=${1:-$(mktemp -d)}; mkdir -p "$OUT"; ROOT=${REPOS_ROOT:-$HOME/repos}; MINAGE=${MIN_AGE_DAYS:-7}
df -h "$DISK" | tail -1 | awk '{print "free: "$4" ("$5" used)"}'

# Docker: stopped compose projects, and worktree paths that still have a running stack.
if docker info >/dev/null 2>&1; then
  docker compose ls -a --format json | jq -r '.[] | [.Name, .Status, .ConfigFiles] | @tsv' > "$OUT/stacks.tsv"
  awk -F'\t' '{s=$2; gsub(/(exited|created|dead)\([0-9]+\)(, )?/,"",s)} s==""' "$OUT/stacks.tsv" > "$OUT/stopped.tsv"
  awk -F'\t' '{s=$2; gsub(/(exited|created|dead)\([0-9]+\)(, )?/,"",s)} s!=""{print $3}' "$OUT/stacks.tsv" | tr ',' '\n' \
    | sed -n 's#^\(.*/\.claude/worktrees/[^/]*\)/.*#\1#p' | sort -u > "$OUT/running_wt.txt"
  docker system df --format json > "$OUT/dockerdf.json"; docker system df
  echo "stopped stacks: $(wc -l < "$OUT/stopped.tsv")"
  # Named volumes no container uses: what --volumes deletes beyond the chosen stacks' own.
  docker volume ls -q --filter dangling=true > "$OUT/unused_volumes.txt"
  echo "unused volumes (already orphaned): $(wc -l < "$OUT/unused_volumes.txt") -> $OUT/unused_volumes.txt"
else
  echo "docker not running; skipping"; : > "$OUT/running_wt.txt"; : > "$OUT/stopped.tsv"
fi

# Worktrees: one git repo per .claude/worktrees dir; repo path kept absolute (basenames collide).
find "$ROOT" -maxdepth 5 -type d -path '*/.claude/worktrees' -not -path '*/.claude/worktrees/*' \
  | sed 's#/\.claude/worktrees$##' | while read -r r; do git -C "$r" rev-parse --git-dir >/dev/null 2>&1 && echo "$r"; done > "$OUT/repos.txt"
tr '\n' '\0' < "$OUT/repos.txt" | xargs -0 bash "$(dirname "$0")/inuse.sh" > "$OUT/inuse.txt" \
  || { echo "in-use check failed; refusing to classify worktrees" >&2; exit 1; }
cat "$OUT/running_wt.txt" >> "$OUT/inuse.txt"; sort -u -o "$OUT/inuse.txt" "$OUT/inuse.txt"

# PR states per repo in parallel; fork PRs count only when OPEN. OPEN beats MERGED beats CLOSED for reused branch names.
: > "$OUT/prs.tsv"
while read -r r; do
  ( cd "$r" && gh pr list --state all --limit 1000 --json headRefName,state,isCrossRepository \
      -q '.[] | select((.isCrossRepository|not) or .state=="OPEN") | "'"$r"'\t\(.headRefName)\t\(.state)"' 2>/dev/null > "$OUT/pr.$$.$RANDOM" ) &
done < "$OUT/repos.txt"; wait
cat "$OUT"/pr.* > "$OUT/prs.tsv" 2>/dev/null; rm -f "$OUT"/pr.*

stat_one() { # repo<TAB>path<TAB>branch<TAB>locked -> adds on_ref (another branch holding HEAD, or -) and born_d
  IFS=$'\t' read -r r p b l <<< "$1"
  if [ ! -d "$p" ]; then return; fi
  ts=$(git -C "$p" log -1 --format=%ct 2>/dev/null || echo 0); age=$(( ($(date +%s) - ts) / 86400 ))
  st=$(git -C "$p" status --porcelain 2>/dev/null) || { printf '%s\t%s\t%s\t0\t-1\t0\t?\t0\t%s\t-\t0\n' "$r" "$p" "$b" "$l"; return; }
  if [ "$b" = - ] && [ -z "$(git -C "$p" for-each-ref --contains HEAD --count=1 2>/dev/null)" ]; then
    printf '%s\t%s\t%s\t0\t-1\t0\t?\t0\t%s\t-\t0\n' "$r" "$p" "$b" "$l"; return; fi
  if [ -z "$st" ]; then dirty=0; untr=0; else dirty=$(grep -vc "^??" <<< "$st"); untr=$(grep -c "^??" <<< "$st"); fi
  local_only=$(git -C "$p" rev-list --count HEAD --not --remotes 2>/dev/null || echo "?")
  sz=0
  on=$(git -C "$p" for-each-ref --contains HEAD --format='%(refname:short)' refs/heads refs/remotes 2>/dev/null \
    | awk -v b="$b" '$0!=b && $0!~/\/HEAD$/ && substr($0,index($0,"/")+1)!=b {print; exit}')
  born=$(stat -f %B "$p" 2>/dev/null || stat -c %W "$p" 2>/dev/null || echo 0); born=$(( ($(date +%s) - born) / 86400 ))
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$r" "$p" "$b" "$age" "$dirty" "$untr" "$local_only" "$sz" "$l" "${on:--}" "$born"
}
export -f stat_one
while read -r r; do
  git -C "$r" worktree list --porcelain | awk -v r="$r" '
    /^worktree /{p=substr($0,10); b="-"; l="no"} /^branch /{b=substr($0,19)} /^locked/{l="yes"}
    /^$/{ if (p ~ /\/\.claude\/worktrees\//) print r"\t"p"\t"b"\t"l }
    END{ if (p ~ /\/\.claude\/worktrees\//) print r"\t"p"\t"b"\t"l }' | sort -u
done < "$OUT/repos.txt" | tr '\n' '\0' | xargs -0 -n1 -P 16 bash -c 'stat_one "$1"' _ > "$OUT/wt_raw.tsv"

# Classify. A: PR merged/closed, or no PR and HEAD already on another branch (finished subagent work) and the worktree is a day old;
# no tracked edits either way. B: no PR, no tracked edits, older than MINAGE. KEEP otherwise.
# In use (process cwd inside, lock, running stack), failed git status (-1), or unreachable detached HEAD (-1) always KEEP. Trailing * = has untracked files that removal deletes.
awk -F'\t' -v OFS='\t' -v min="$MINAGE" '
  FILENAME==ARGV[1] {k=$1"\t"$2; if (!(k in pr) || $3=="OPEN" || ($3=="MERGED" && pr[k]=="CLOSED")) pr[k]=$3; next}
  FILENAME==ARGV[2] {busy[$1]=1; next}
  { s=pr[$1"\t"$3]; if (s=="") s="noPR"
    t="KEEP"
    if ($9=="yes" || ($2 in busy) || $5!=0) t="KEEP"
    else if (s=="MERGED" || s=="CLOSED") t="A"
    else if (s=="noPR" && $10!="-" && $11>=1) {t="A"; s="on:"$10}
    else if (s=="noPR" && $4>=min) t="B"
    if (t!="KEEP" && $6>0) t=t"*"
    print t, s, $0 }' "$OUT/prs.tsv" "$OUT/inuse.txt" "$OUT/wt_raw.tsv" \
  > "$OUT/classified.tsv"

# Bulk PR lists truncate on busy repos: confirm each no-PR candidate (B, on:<ref>) by exact head branch, and size only candidates.
verify() {
  IFS=$'\t' read -r t s r p b rest <<< "$1"
  if [[ $t == B* || $s == on:* ]]; then
    st=$(cd "$r" && gh pr list --head "$b" --state all --json state,isCrossRepository -q 'if any(.[]; .state=="OPEN") then "OPEN" else ([.[] | select(.isCrossRepository|not) | .state] | if index("MERGED") then "MERGED" elif length>0 then "CLOSED" else "noPR" end) end' 2>/dev/null) || st=ERR
    case $st in MERGED|CLOSED) t=A${t#[AB]}; s=$st;; noPR) ;; *) t=KEEP; s=${st:-ERR};; esac
  fi
  [ "$t" != KEEP ] && sz=$(du -sm "$p" 2>/dev/null | cut -f1) || sz=0
  IFS=$'\t' read -ra f <<< "$1"; f[0]=$t; f[1]=$s; f[9]=$sz
  (IFS=$'\t'; echo "${f[*]}")
}
export -f verify
tr '\n' '\0' < "$OUT/classified.tsv" | xargs -0 -n1 -P 16 bash -c 'verify "$1"' _ \
  | sort -t$'\t' -k1,1 -k10,10nr > "$OUT/worktrees.tsv"
echo "cols: tier pr repo path branch age_d tracked_dirty untracked local_only_commits MB(candidates only) locked on_ref born_d"
awk -F'\t' '{n[$1]++; s[$1]+=$10} END{for (t in n) printf "tier %-5s %4d worktrees %8.1f GB\n", t, n[t], s[t]/1024}' "$OUT/worktrees.tsv" | sort

# Regenerable dirs (gitignored deps and caches) in every worktree not in use, removal candidates included.
deps_one() {
  p=$1
  find "$p" -maxdepth 4 -name .git -prune -o -type d \( -name node_modules -o -name .venv -o -name venv -o -name .mypy_cache \
      -o -name .pytest_cache -o -name .ruff_cache -o -name .next -o -name .turbo \) -prune -print 2>/dev/null \
    | while read -r d; do
        [ -L "$d" ] && continue; git -C "$p" check-ignore -q "${d#"$p"/}" 2>/dev/null || continue
        printf '%s\t%s\t%s\n' "$p" "$d" "$(du -sm "$d" 2>/dev/null | cut -f1)"
      done
}
export -f deps_one
cut -f4 "$OUT/worktrees.tsv" | grep -vxFf "$OUT/inuse.txt" | tr '\n' '\0' | xargs -0 -n1 -P 16 bash -c 'deps_one "$1"' _ > "$OUT/deps.tsv"
awk -F'\t' '{s+=$3} END{printf "deps in idle worktrees: %d dirs %.1f GB -> %s/deps.tsv (worktree, dir, MB)\n", NR, s/1024, "'"$OUT"'"}' "$OUT/deps.tsv"
echo "out: $OUT"
