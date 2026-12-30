#!/usr/bin/env bash
# Terminal histograms for disk-prune.
#   plan   <survey-dir>  bars of reclaimable GB per deletion option
#   record <log>         sample free GB every 5s until <log>.stop exists (max 1h); run in background
#   report <log>         bars of free GB over time, before vs after
set -uo pipefail
DISK=${DISK:-$( [ -d /System/Volumes/Data ] && echo /System/Volumes/Data || echo / )}
W=${CHART_WIDTH:-40}
free_gb() { df -k "$DISK" | awk 'NR==2{printf "%.1f", $4/1048576}'; }
total_gb() { df -k "$DISK" | awk 'NR==2{printf "%.1f", $2/1048576}'; }

# stdin: label<TAB>value. Bars span lo..max; lo defaults to 0. delta=1 adds a change-vs-first-row column.
bars() {
  awk -F'\t' -v w="$W" -v unit="$1" -v lo="${2:-0}" -v delta="${3:-0}" '
    {l[NR]=$1; v[NR]=$2+0; if (v[NR]>m) m=v[NR]; if (length($1)>lw) lw=length($1)}
    END{ r=m-lo; if (r<=0) r=1
      for (i=1;i<=NR;i++){ n=int((v[i]-lo)/r*w+0.5); b=""; for(j=0;j<n;j++) b=b"█"; for(;j<w;j++) b=b"░"
        printf "%-*s %s %7.1f %s", lw, l[i], b, v[i], unit
        if (delta) printf "  %+6.1f", v[i]-v[1]
        print "" } }'
}

case ${1:-} in
plan)
  d=$2; echo "Reclaimable by option (GB; tier * = has untracked files):"
  # Docker sizes like "1.5GB (40%)" or "?" are decimal; convert to GiB, the unit of the du-based rows.
  gb='function gb(s, u,x){sub(/ .*/,"",s); u=s; gsub(/[0-9.]/,"",u); x=s+0
    x*=(u=="TB")?1e12:(u=="GB")?1e9:(u=="MB")?1e6:(u=="kB"||u=="KB")?1e3:1; return x/1073741824}'
  {
    # Volumes are charted from the survey's list: Docker's total includes ones the unused-volumes option never deletes.
    [ -s "$d/dockerdf.json" ] && jq -r 'select(.Type != "Containers" and .Type != "Local Volumes") | [.Type, .Reclaimable] | @tsv' "$d/dockerdf.json" \
      | awk -F'\t' "$gb"'{g=gb($2); if (g>=0.05) printf "docker %s\t%.2f\n", tolower($1), g}'
    [ -s "$d/unused_volumes.tsv" ] && awk -F'\t' "$gb"'
      $2=="-"{a+=gb($3); next} {b+=gb($3)}
      END{if (a>=0.05) printf "docker unused volumes\t%.2f\n", a; if (b>=0.05) printf "project-labelled volumes\t%.2f\n", b}' "$d/unused_volumes.tsv"
    [ -s "$d/anon_volumes.tsv" ] && awk -F'\t' "$gb"'{a+=gb($3)} END{if (a>=0.05) printf "docker anonymous volumes\t%.2f\n", a}' "$d/anon_volumes.tsv"
    [ -s "$d/stack_volumes.tsv" ] && awk -F'\t' "$gb"'{s[$1]+=gb($4)}
      END{for (p in s) if (s[p]>=0.05) printf "stack %s volumes\t%.2f\n", p, s[p]}' "$d/stack_volumes.tsv" | sort
    awk -F'\t' '$1!="KEEP"{s[$1]+=$10} END{for (t in s) if (s[t]>=51) printf "worktrees tier %s\t%.2f\n", t, s[t]/1024}' "$d/worktrees.tsv" | sort
    [ -s "$d/deps.tsv" ] && awk -F'\t' '{s+=$3} END{if (s>=51) printf "deps in idle worktrees\t%.2f\n", s/1024}' "$d/deps.tsv"
    [ -s "$d/trash.tsv" ] && awk -F'\t' '{s+=$2} END{if (s>=51) printf "leftover trash\t%.2f\n", s/1024}' "$d/trash.tsv"
  } | bars GB
  echo "(stack volumes are freed only by --with-volumes and are not in the unused, project-labelled or anonymous volume rows;"
  echo " deps overlap tier rows, and APFS-cloned deps share blocks, so their real gain can be lower)" ;;
record)
  log=$2; rm -f "$log.stop"; : > "$log"
  for _ in $(seq 720); do printf '%s\t%s\n' "$(date +%H:%M:%S)" "$(free_gb)" >> "$log"; [ -e "$log.stop" ] && break; sleep 5; done ;;
report)
  log=$2; [ -s "$log" ] || { echo "no samples in $log"; exit 1; }
  n=$(wc -l < "$log"); step=$(( (n + 19) / 20 ))   # at most ~20 rows
  # Axis starts below the lowest sample so multi-GB changes are visible on a large disk.
  lo=$(awk -F'\t' 'NR==1{a=b=$2} {if($2<a)a=$2; if($2>b)b=$2} END{d=b-a; if(d<1)d=1; x=a-d/3; printf "%.1f", (x<0)?0:x}' "$log")
  echo "Free space on $DISK over time (GB of $(total_gb); axis starts at $lo GB; last column = change since start):"
  awk -v s="$step" -v n="$n" '(NR-1)%s==0 || NR==n' "$log" | bars GB "$lo" 1
  awk -F'\t' 'NR==1{a=$2} {b=$2} END{printf "before %.1f GB free -> after %.1f GB free (%+.1f GB)\n", a, b, b-a}' "$log" ;;
*) sed -n '2,5p' "$0"; exit 2 ;;
esac
