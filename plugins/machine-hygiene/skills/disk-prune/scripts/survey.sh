#!/usr/bin/env bash
# Read-only survey of Docker stacks and .claude worktrees. Writes TSVs to $1 (default: mktemp dir) and prints a summary.
set -uo pipefail
. "$(dirname "$0")/lib.sh"
DISK=${DISK:-$( [ -d /System/Volumes/Data ] && echo /System/Volumes/Data || echo / )}  # macOS data volume, else root
OUT=${1:-$(mktemp -d)}; { mkdir -p "$OUT" && OUT=$(cd "$OUT" && pwd -P); } || { echo "cannot use output dir $OUT"; exit 1; }; ROOT=${REPOS_ROOT:-$HOME/repos}; MINAGE=${MIN_AGE_DAYS:-7}
df -h "$DISK" | tail -1 | awk '{print "free: "$4" ("$5" used)"}'

# Docker: stopped compose projects and volumes.
docker_state; ds=$?
if [ $ds = 0 ]; then
  docker compose ls -a --format json | jq -r '.[] | [.Name, .Status, .ConfigFiles] | @tsv' > "$OUT/stacks.tsv" \
    || { echo "listing compose stacks failed" >&2; exit 1; }
  awk -F'\t' '{s=$2; gsub(/(exited|created|dead)\([0-9]+\)(, )?/,"",s)} s==""' "$OUT/stacks.tsv" > "$OUT/stopped.tsv" \
    || { echo "writing stopped stacks failed" >&2; exit 1; }
  docker system df --format json > "$OUT/dockerdf.json"; docker system df
  echo "stopped stacks: $(wc -l < "$OUT/stopped.tsv")"
  # stack_vols <project>: volumes carrying its label or mounted by its containers (anonymous ones have no project label).
  stack_vols() {
    local labelled ids mounted=""
    labelled=$(docker volume ls --filter "label=com.docker.compose.project=$1" --format '{{.Name}}') || return 1
    ids=$(docker ps -aq --filter "label=com.docker.compose.project=$1") || return 1
    [ -z "$ids" ] || mounted=$(docker inspect --format '{{range .Mounts}}{{if eq .Type "volume"}}{{println .Name}}{{end}}{{end}}' $ids) || return 1
    printf '%s\n%s\n' "$labelled" "$mounted" | sed '/^$/d' | sort -u
  }
  # One row per stopped stack volume (project, status, volume or - for none or ? if unlisted, size).
  dfv=$(docker system df -v --format json 2>/dev/null) || dfv=""
  while IFS=$'\t' read -r name status _; do
    if ! vols=$(stack_vols "$name"); then
      printf '%s\t%s\t?\t?\n' "$name" "$status"
    elif [ -z "$vols" ]; then printf '%s\t%s\t-\t0B\n' "$name" "$status"
    else while IFS= read -r v; do
        size=$(printf '%s\n' "$dfv" | jq -r --arg v "$v" '.Volumes[] | select(.Name==$v) | .Size' 2>/dev/null)
        printf '%s\t%s\t%s\t%s\n' "$name" "$status" "$v" "${size:-?}"
      done < <(printf '%s\n' "$vols"); fi
  done < "$OUT/stopped.tsv" > "$OUT/stack_volumes.tsv"
  awk -F'\t' '{printf "  %s  %s  volume %s %s\n", $1, $2, $3, $4}' "$OUT/stack_volumes.tsv"
  # Orphaned named volumes, minus any belonging to a listed stack: those are only deleted by that stack's own answer.
  # Rows are (name, compose project or -, size); the .txt of bare names is what prune-docker.sh reads. Anonymous volumes
  # go to their own list: nothing says which removed stack's data they hold, so the bulk option never includes them.
  : > "$OUT/unused_volumes.tsv"; : > "$OUT/anon_volumes.tsv"
  { docker volume ls --filter dangling=true --format '{{.Name}}\t{{.Label "com.docker.compose.project"}}\t{{.Labels}}' \
    | awk -F'\t' 'FILENAME!="-"{stack[$1]=1; next} !($2 in stack){
        anon = $3 ~ /(^|,)com\.docker\.volume\.anonymous=/ || (length($1)==64 && $1 !~ /[^0-9a-f]/)
        print $1"\t"($2==""?"-":$2)"\t"(anon?"anon":"unused")}' "$OUT/stacks.tsv" - \
    | while IFS=$'\t' read -r v proj list; do
        size=$(printf '%s\n' "$dfv" | jq -r --arg v "$v" '.Volumes[] | select(.Name==$v) | .Size' 2>/dev/null)
        printf '%s\t%s\t%s\n' "$v" "$proj" "${size:-?}" >> "$OUT/${list}_volumes.tsv"
      done && cut -f1 "$OUT/unused_volumes.tsv" > "$OUT/unused_volumes.txt"; } \
    || { : > "$OUT/unused_volumes.tsv"; : > "$OUT/anon_volumes.tsv"; : > "$OUT/unused_volumes.txt"; echo "listing unused volumes failed; offering none"; }
  echo "unused volumes (already orphaned): $(wc -l < "$OUT/unused_volumes.txt") -> $OUT/unused_volumes.tsv"
  awk -F'\t' '{printf "  %s  project %s  %s\n", $1, $2, $3}' "$OUT/unused_volumes.tsv"
  echo "anonymous orphaned volumes (separate opt-in): $(wc -l < "$OUT/anon_volumes.tsv") -> $OUT/anon_volumes.tsv"
else
  echo "docker not running or unreachable; skipping"
  rm -f "$OUT/dockerdf.json"
  : > "$OUT/stopped.tsv"; : > "$OUT/stack_volumes.tsv"; : > "$OUT/unused_volumes.txt"; : > "$OUT/unused_volumes.tsv"; : > "$OUT/anon_volumes.tsv"
fi

: > "$OUT/omitted.txt"
# Worktrees: one main checkout per repo, as a physical absolute path to match git's (basenames collide).
# -L follows symlinked root and repo dirs; maxdepth bounds loops, and sort -u merges repos reached twice.
ROOT=$(cd "$ROOT" 2>/dev/null && pwd -P) || ROOT=${REPOS_ROOT:-$HOME/repos}
find -L "$ROOT" -maxdepth 5 \( -name node_modules -o -name .git \) -prune -o -type d -path '*/.claude/worktrees' -print -prune 2>/dev/null \
  | sed 's#/\.claude/worktrees$##' | while IFS= read -r r; do
      [ ! -L "$r/.claude" ] && [ ! -L "$r/.claude/worktrees" ] && git -C "$r" rev-parse --git-dir >/dev/null 2>&1 || continue
      # Same rule as apply (worktree_of): everything hangs off the main checkout git reports.
      if m=$(repo_of "$r"); then (cd "$m" && pwd -P); else echo "$r (no main checkout with a .git dir)" >> "$OUT/omitted.txt"; fi
    done | sort -u > "$OUT/repos.txt"
# Trash left by an interrupted or failed background delete.
bash "$(dirname "$0")/trash-report.sh" "$OUT" || exit 1
[ -s "$OUT/repos.txt" ] || echo "no git repos with .claude/worktrees found under $ROOT (set REPOS_ROOT)"
tr '\n' '\0' < "$OUT/repos.txt" | xargs -0 bash "$(dirname "$0")/inuse.sh" > "$OUT/inuse.txt" \
  || { echo "in-use check failed; refusing to classify worktrees" >&2; exit 1; }
sort -u -o "$OUT/inuse.txt" "$OUT/inuse.txt" || { echo "writing in-use list failed" >&2; exit 1; }

# PR states and head shas per repo in parallel; fork PRs count only when OPEN. OPEN beats MERGED beats CLOSED for reused branch names.
# openprs.tsv holds every open PR (repo, head branch, head sha) plus a `repo<TAB><TAB>` row when that repo's list is complete.
PRDIR=$(mktemp -d) || exit 1; trap 'rm -rf "$PRDIR"' EXIT
: > "$OUT/gh_errors.txt"
# gh_failed <repo> <stderr file>: note the first line for the summary; affected candidates end up KEEP ERR.
gh_failed() {
  local msg; msg=$(sed -n '/./{p;q;}' "$2" 2>/dev/null | tr -d '\000-\037\177')
  printf '%s\t%s\n' "$1" "${msg:-gh exited non-zero without a message}" >> "$OUT/gh_errors.txt"
}
# no_remote <repo>: true only when git positively reports none.
no_remote() { local x; x=$(git -C "$1" remote 2>/dev/null) && [ -z "$x" ]; }
i=0
while IFS= read -r r; do
  i=$((i+1))
  if no_remote "$r"; then printf '%s\t\t\n' "$r" > "$PRDIR/open.$i"; continue; fi   # no remote: no PRs, a complete empty list
  ( cd "$r" && gh pr list --state all --limit 1000 --json headRefName,headRefOid,state,isCrossRepository \
      -q '.[] | select((.isCrossRepository|not) or .state=="OPEN") | "'"$r"'\t\(.headRefName)\t\(.state)\t\(.headRefOid)"' 2> "$PRDIR/err.all.$i" > "$PRDIR/all.$i" || gh_failed "$r" "$PRDIR/err.all.$i" ) &
  ( if ! open=$(cd "$r" && gh pr list --state open --limit 10000 --json headRefName,headRefOid -q '.[] | [.headRefName, .headRefOid] | @tsv' 2> "$PRDIR/err.open.$i"); then
      gh_failed "$r" "$PRDIR/err.open.$i"
    elif [ "$(printf '%s\n' "$open" | grep -c .)" -ge 10000 ]; then
      printf '%s\topen PR list truncated at 10000\n' "$r" >> "$OUT/gh_errors.txt"
    else
      { { [ -z "$open" ] || printf '%s\n' "$open" | awk -v r="$r" '{print r"\t"$0}'; } && printf '%s\t\t\n' "$r"; } > "$PRDIR/open.$i"
    fi ) &
done < "$OUT/repos.txt"; wait
cat "$PRDIR"/all.* > "$OUT/prs.tsv" 2>/dev/null
: > "$OUT/openprs.tsv" || exit 1   # a partial copy could keep a repo's complete marker but lose its PRs
for f in "$PRDIR"/open.*; do
  [ -e "$f" ] || continue
  cat "$f" >> "$OUT/openprs.tsv" || { echo "writing open PR list failed" >&2; exit 1; }
done

stat_one() { # repo<TAB>path<TAB>branch<TAB>locked -> adds on_ref (another branch holding HEAD, or -) and born_d
  IFS=$'\t' read -r r p b l nest < <(printf '%s\n' "$1")
  if [ ! -d "$p" ]; then return; fi
  ts=$(git -C "$p" log -1 --no-show-signature --format=%ct 2>/dev/null)
  case $ts in ''|*[!0-9]*) age=0 ;; *) age=$(( ($(date +%s) - ts) / 86400 )) ;; esac   # unreadable date counts as new
  st=$(git -C "$p" status --porcelain --untracked-files=normal 2>/dev/null) || { printf '%s\t%s\t%s\t0\t-1\t0\t?\t0\t%s\t-\t0\n' "$r" "$p" "$b" "$l"; return; }
  if [ "$b" = - ] && [ -z "$(git -C "$p" for-each-ref --contains HEAD --count=1 refs/heads refs/remotes refs/tags 2>/dev/null)" ]; then
    printf '%s\t%s\t%s\t0\t-1\t0\t?\t0\t%s\t-\t0\n' "$r" "$p" "$b" "$l"; return; fi
  if mid_operation "$p"; then
    printf '%s\t%s\t%s\t%s\t-1\t0\t?\t0\t%s\tmid-operation\t0\n' "$r" "$p" "$b" "$age" "$l"; return; fi
  if [ "$nest" = yes ]; then   # apply refuses a worktree that contains another
    printf '%s\t%s\t%s\t%s\t-1\t0\t?\t0\t%s\tnested-worktree\t0\n' "$r" "$p" "$b" "$age" "$l"; return; fi
  if has_submodules "$p"; then
    printf '%s\t%s\t%s\t%s\t-1\t0\t?\t0\t%s\tsubmodules\t0\n' "$r" "$p" "$b" "$age" "$l"; return; fi
  if [ -z "$st" ]; then dirty=0; untr=0; else dirty=$(printf '%s\n' "$st" | grep -vc "^??"); untr=$(printf '%s\n' "$st" | grep -c "^??"); fi
  local_only=$(git -C "$p" rev-list --count HEAD --not --remotes 2>/dev/null || echo "?")
  sz=0
  # Full refnames: `:short` turns refs/remotes/origin/HEAD into a bare `origin`.
  on=$(git -C "$p" for-each-ref --contains HEAD --format='%(refname)' refs/heads refs/remotes 2>/dev/null \
    | awk -v b="$b" '/^refs\/remotes\/.*\/HEAD$/ || $0=="refs/heads/"b {next}
        { n=$0; if (sub(/^refs\/remotes\//,"",n)) { if (substr(n,index(n,"/")+1)==b) next } else sub(/^refs\/heads\//,"",n); print n; exit }')
  # GNU `stat -f` means filesystem info and pollutes stdout, so pick by OS; unknown birth counts as new.
  if [ "$(uname)" = Darwin ]; then born=$(/usr/bin/stat -f %B "$p" 2>/dev/null) || born=0
  else born=$(stat -c %W "$p" 2>/dev/null) || born=0; fi
  case $born in ''|*[!0-9]*) born=0 ;; esac
  if [ "$born" -gt 0 ]; then born=$(( ($(date +%s) - born) / 86400 )); else born=0; fi
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$r" "$p" "$b" "$age" "$dirty" "$untr" "$local_only" "$sz" "$l" "${on:--}" "$born"
}
export -f stat_one has_submodules mid_operation
while read -r r; do
  # Rows are direct children of <repo>/.claude/worktrees only; other .claude worktrees are noted, not offered.
  git -C "$r" worktree list --porcelain | awk -v r="$r" -v om="$OUT/omitted.txt" '
    /^worktree /{p[++n]=substr($0,10); b[n]="-"; l[n]="no"} /^branch /{b[n]=substr($0,19)} /^locked/{l[n]="yes"}
    END{ d=r"/.claude/worktrees/"
      for (i=2;i<=n;i++) { q=p[i]; if (q !~ /\/\.claude\/worktrees\//) continue
        if (index(q,d)!=1 || index(substr(q,length(d)+1),"/")) { print q >> om; continue }
        nest="no"; for (j=2;j<=n;j++) if (index(p[j], q"/")==1) nest="yes"
        print r"\t"q"\t"b[i]"\t"l[i]"\t"nest } }'
done < "$OUT/repos.txt" | tr '\n' '\0' | xargs -0 -n1 -P 16 bash -c 'stat_one "$1"' _ > "$OUT/wt_raw.tsv"

# covers <worktree> <sha>: HEAD is the PR head or behind it; false when the sha is not present locally.
covers() { git -C "$1" merge-base --is-ancestor HEAD "$2" 2>/dev/null; }

# unfetched <worktree> <sha>: the commit is not here, so whether it holds HEAD is unknown.
unfetched() { ! git -C "$1" cat-file -e "$2^{commit}" 2>/dev/null; }

# PR states that apply to each worktree (path, state): a merged/closed PR of a reused branch name counts only if it covers HEAD.
awk -F'\t' -v OFS='\t' '
  FILENAME==ARGV[1] {h[$1"\t"$2]=h[$1"\t"$2] $3" "($4==""?"-":$4)" "; next}
  ($1"\t"$3) in h {n=split(h[$1"\t"$3],a," "); for (i=1;i<n;i+=2) print a[i], a[i+1], $2}' "$OUT/prs.tsv" "$OUT/wt_raw.tsv" \
  | while IFS=$'\t' read -r s oid p; do
      [ "$s" = OPEN ] || covers "$p" "$oid" || { [ "$s" = MERGED ] && unfetched "$p" "$oid" && printf '%s\n' "$p"; continue; }
      printf '%s\t%s\n' "$p" "$s"
    done > "$OUT/wt_found.tsv"
# Rows with a tab are PR states; bare paths are merged PRs whose head is not fetched.
awk -F'\t' 'NF==2' "$OUT/wt_found.tsv" > "$OUT/wt_prs.tsv"
awk -F'\t' 'NF==1' "$OUT/wt_found.tsv" > "$OUT/unfetched.txt"

# Classify. A: PR merged/closed with HEAD in it, or no PR and HEAD already on another branch (finished subagent work) and the worktree is a day old;
# no tracked edits either way. B: no PR, no tracked edits, older than MINAGE and the worktree a day old. KEEP otherwise.
# verify() later moves noPR candidates with no commits of their own (never moved, or on a base branch) to U (unstarted).
# In use (process cwd inside, lock, any stack or container), failed git status (-1), or unreachable detached HEAD (-1) always KEEP. Trailing * = has untracked files that removal deletes.
awk -F'\t' -v OFS='\t' -v min="$MINAGE" '
  FILENAME==ARGV[1] {if (!($1 in pr) || $2=="OPEN" || ($2=="MERGED" && pr[$1]=="CLOSED")) pr[$1]=$2; next}
  FILENAME==ARGV[2] {busy[$1]=1; next}
  { s=pr[$2]; if (s=="") s="noPR"
    t="KEEP"
    if ($9=="yes" || ($2 in busy) || $5!=0) t="KEEP"
    else if (s=="MERGED" || s=="CLOSED") t="A"
    else if (s=="noPR" && $10!="-" && $11>=1) {t="A"; s="on:"$10}
    else if (s=="noPR" && $4>=min && $11>=1) t="B"   # born 0 also means unknown
    if (t!="KEEP" && $6>0) t=t"*"
    print t, s, $0 }' "$OUT/wt_prs.tsv" "$OUT/inuse.txt" "$OUT/wt_raw.tsv" \
  > "$OUT/classified.tsv"

# base_branches <repo>: the common base branch names plus whatever each remote's HEAD points to, one per line.
base_branches() {
  local heads
  heads=$(git -C "$1" for-each-ref --format='%(symref)' 'refs/remotes/*/HEAD' 2>/dev/null) || return 1
  printf 'main\nmaster\ndevelop\n'; printf '%s\n' "$heads" | sed 's#^refs/remotes/[^/]*/##'
}

# on_base <repo> <worktree>: HEAD is already on a base branch, i.e. the worktree shows no commits of its own.
on_base() {
  local refs bases n
  bases=$(base_branches "$1") || return 1
  refs=$(git -C "$2" for-each-ref --contains HEAD --format='%(refname)' refs/heads refs/remotes 2>/dev/null \
    | sed -e '/^refs\/remotes\/.*\/HEAD$/d' -e 's#^refs/heads/##' -e 's#^refs/remotes/[^/]*/##') || return 1
  while IFS= read -r n; do
    [ -n "$n" ] && has_line "$bases" "$n" && return 0
  done < <(printf '%s\n' "$refs")
  return 1
}

# never_moved <worktree> <branch or ->: its branch (HEAD if detached) has only ever pointed at the current commit, so
# nothing was committed here, whatever it was cut from. An expired or missing reflog counts as never moved.
never_moved() {
  local ref=HEAD head log
  [ "$2" = - ] || ref=refs/heads/$2
  head=$(git -C "$1" rev-parse HEAD 2>/dev/null) || return 1
  log=$(git -C "$1" log -g --no-show-signature --format=%H "$ref" -- 2>/dev/null) || return 1
  [ -z "$(printf '%s\n' "$log" | grep -vx -e "$head" -e '')" ]
}

# open_pr <repo> <worktree> <branch>: 0 an open PR covers it (by its branch, upstream, a ref at HEAD, or head sha),
# 1 none, 2 cannot tell. Covers pushes such as HEAD:other-name. Refs merely containing HEAD never name it, or every PR
# branch cut from main would cover the worktrees behind it; base branches are never inferred as its name either.
open_pr() {
  local r=$1 p=$2 b=$3 head up refs names bases
  bases=$(base_branches "$r") || return 2
  head=$(git -C "$p" rev-parse HEAD 2>/dev/null) || return 2
  up=$(git -C "$r" config "branch.$b.merge" 2>/dev/null)
  refs=$(git -C "$p" for-each-ref --points-at HEAD --format='%(refname)' refs/heads refs/remotes 2>/dev/null) || return 2
  names=$(printf '%s\n' "${up#refs/heads/}"; printf '%s\n' "$refs" | sed -e 's#^refs/heads/##' -e 's#^refs/remotes/[^/]*/##')
  NAMES=$names BASES=$bases B=$b awk -F'\t' -v r="$r" -v h="$head" '
    BEGIN{n=split(ENVIRON["BASES"],a,"\n"); for(i=1;i<=n;i++) base[a[i]]=1
      n=split(ENVIRON["NAMES"],a,"\n"); for(i=1;i<=n;i++) if (a[i]!="" && a[i]!="-" && a[i]!="HEAD" && !(a[i] in base)) want[a[i]]=1
      if (ENVIRON["B"]!="-") want[ENVIRON["B"]]=1}
    $1==r && $2=="" {ok=1} $1==r && $2!="" && (($2 in want) || $3==h) {hit=1}
    END{exit hit?0:ok?1:2}' "$OUT/openprs.tsv"
}

# Bulk PR lists truncate on busy repos: confirm each no-PR candidate (B, on:<ref>) by exact head branch, and size only candidates.
verify() {
  [ -n "$1" ] || return 0   # GNU xargs runs once on empty input
  IFS=$'\t' read -r t s r p b rest < <(printf '%s\n' "$1")
  IFS=$'\t' read -ra f < <(printf '%s\n' "$1")
  local unf=0; grep -qxF -e "$p" "$OUT/unfetched.txt" && unf=1
  if [ "$t" != KEEP ]; then
    open_pr "$r" "$p" "$b"
    case $? in 0) t=KEEP; s=OPEN ;; 1) ;; *) t=KEEP; s=ERR ;; esac
  fi
  if [[ $t != KEEP && ( $t == B* || $s == on:* ) ]] && ! no_remote "$r"; then
    prs=$(cd "$r" && gh pr list --head "$b" --state all --json state,isCrossRepository,headRefOid \
      -q '.[] | select(.state=="OPEN" or (.isCrossRepository|not)) | [.state, .headRefOid] | @tsv' 2> "$OUT/gh_err.$$") \
      || { gh_failed "$r" "$OUT/gh_err.$$"; prs=ERR; }
    rm -f "$OUT/gh_err.$$"
    st=""
    while IFS=$'\t' read -r state oid; do
      case $state in
        '') ;;
        OPEN) st=OPEN; break ;;
        MERGED|CLOSED) if covers "$p" "$oid"; then [ "$st" = MERGED ] || st=$state
          elif [ "$state" = MERGED ] && unfetched "$p" "$oid"; then unf=1; fi ;;
        *) st=ERR; break ;;
      esac
    done < <(printf '%s\n' "$prs")
    case $st in MERGED|CLOSED) t=A${t#[AB]}; s=$st;; '') ;; *) t=KEEP; s=$st;; esac
  fi
  # noPR here means tier B, e.g. a checkout of a base branch itself.
  [[ $t != KEEP && ( $s == on:* || $s == noPR ) ]] && { never_moved "$p" "$b" || on_base "$r" "$p"; } && { t=U${t#[AB]}; s=unstarted; }
  [ "$s" = noPR ] && [ $unf = 1 ] && s=pr-head-unfetched
  [ "$t" != KEEP ] && sz=$(du -sm "$p" 2>/dev/null | cut -f1) || sz=0
  f[0]=$t; f[1]=$s; f[9]=$sz
  (IFS=$'\t'; echo "${f[*]}")
}
export OUT; export -f verify open_pr covers base_branches on_base has_line gh_failed never_moved no_remote unfetched
tr '\n' '\0' < "$OUT/classified.tsv" | xargs -0 -n1 -P 16 bash -c 'verify "$1"' _ \
  | sort -t$'\t' -k1,1 -k10,10nr > "$OUT/worktrees.tsv"
echo "cols: tier pr repo path branch age_d tracked_dirty untracked local_only_commits MB(candidates only) locked on_ref born_d"
awk -F'\t' '{n[$1]++; s[$1]+=$10} END{for (t in n) printf "tier %-5s %4d worktrees %8.1f GB\n", t, n[t], s[t]/1024}' "$OUT/worktrees.tsv" | sort

# Regenerable dirs (gitignored deps and caches) in every worktree not in use, removal candidates included.
deps_one() {
  p=$1; [ -n "$p" ] || return 0
  deps_expr
  find "$p" -mindepth 1 -maxdepth 4 \( -name .git -o -name .claude \) -prune -o -type d \( "${DEPS_EXPR[@]}" \) -prune -print 2>/dev/null \
    | while read -r d; do
        [ -L "$d" ] && continue; git -C "$p" check-ignore -q "${d#"$p"/}/" 2>/dev/null || continue
        printf '%s\t%s\t%s\n' "$p" "$d" "$(du -sm "$d" 2>/dev/null | cut -f1)"
      done
}
export -f deps_one deps_expr
cut -f4 "$OUT/worktrees.tsv" | grep -vxFf "$OUT/inuse.txt" | tr '\n' '\0' | xargs -0 -n1 -P 16 bash -c 'deps_one "$1"' _ > "$OUT/deps.tsv"
awk -F'\t' '{s+=$3} END{printf "deps in idle worktrees: %d dirs %.1f GB -> %s/deps.tsv (worktree, dir, MB)\n", NR, s/1024, "'"$OUT"'"}' "$OUT/deps.tsv"
[ -s "$OUT/gh_errors.txt" ] && { echo "PR lookup failed (affected candidates are KEEP ERR):"; awk -F'\t' '!seen[$1]++{print "  "$1": "$2}' "$OUT/gh_errors.txt"; }
# Claude Code and others record a pid in the lock reason; a dead one is reported, never unlocked here.
command -v ps >/dev/null 2>&1 && while IFS= read -r r; do
  git -C "$r" worktree list --porcelain 2>/dev/null \
    | awk -v d="$r/.claude/worktrees/" '/^worktree /{w=substr($0,10)} /^locked / && index(w,d)==1 && match($0,/pid[ :=]*[0-9]+/){
        n=substr($0,RSTART,RLENGTH); gsub(/[^0-9]/,"",n); print n"\t"w}' \
    | while IFS=$'\t' read -r pid w; do
        ps -p "$pid" >/dev/null 2>&1 || printf 'stale lock (pid %s gone): %s -- `git -C "%s" worktree unlock "%s"` to make it eligible\n' "$pid" "$w" "$r" "$w"
      done
done < "$OUT/repos.txt"
[ -s "$OUT/omitted.txt" ] && { echo "not offered (only direct children of a main checkout's .claude/worktrees are prunable):"; sort -u "$OUT/omitted.txt" | sed 's/^/  /'; }
echo "out: $OUT"
