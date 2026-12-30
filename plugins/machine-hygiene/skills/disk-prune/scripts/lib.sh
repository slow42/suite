# Sourced by the other scripts. Trash dirs are per run, inside a verified physical <repo>/.claude/worktrees, and only
# the exact dirs this run created are ever deleted.

# Keeps `git status` from rewriting the index, which fails the whole command on a full disk.
export GIT_OPTIONAL_LOCKS=0

# has_line <text> <line>: exact whole-line match in pure bash, since here-strings need temp space that a full disk lacks.
has_line() { case $'\n'"$1"$'\n' in *$'\n'"$2"$'\n'*) return 0 ;; esac; return 1; }

# repo_of <path inside a worktree>: print the main checkout's root (from git, not from parsing the path).
repo_of() {
  local c; c=$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1
  [ "$(basename "$c")" = .git ] && dirname "$c"
}

# worktree_of <path>: print the registered .claude worktree root containing <path>, else fail.
worktree_of() {
  local w r; w=$(git -C "$1" rev-parse --show-toplevel 2>/dev/null) || return 1
  r=$(repo_of "$w") || return 1
  [ "$(dirname "$w")" = "$r/.claude/worktrees" ] || return 1
  local wl; wl=$(git -C "$r" worktree list --porcelain 2>/dev/null) || return 1   # captured: grep -q on a pipe SIGPIPEs git
  has_line "$wl" "worktree $w" && echo "$w"
}

# docker_state: 0 daemon up, 1 docker absent or daemon confirmed not running, 2 unknown (callers must fail closed).
docker_state() {
  command -v docker >/dev/null 2>&1 || return 1
  local out; out=$(docker version --format '{{.Server.Version}}' 2>&1) && return 0   # `docker info` can exit 0 with no daemon
  case $out in *'Cannot connect to the Docker daemon'*|*'connect: no such file or directory'*|*'connect: connection refused'*) return 1 ;; esac
  return 2
}

# Regenerable dirs: the survey offers them for stripping and the recent-edit check ignores them.
export DEPS_NAMES='node_modules .venv venv .mypy_cache .pytest_cache .ruff_cache .next .turbo'
# deps_expr: set DEPS_EXPR to find operands `-name a -o -name b ...` for them.
deps_expr() {
  local n; DEPS_EXPR=()
  for n in $DEPS_NAMES; do DEPS_EXPR+=(-o -name "$n"); done
  DEPS_EXPR=("${DEPS_EXPR[@]:1}")
}

# mid_operation <worktree>: a bisect, rebase, merge, cherry-pick or revert is in progress (its state dies with the
# worktree), or it cannot tell.
mid_operation() {
  local gd f
  gd=$(git -C "$1" rev-parse --absolute-git-dir 2>/dev/null) || return 0
  for f in BISECT_LOG rebase-merge rebase-apply MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD sequencer; do
    [ -e "$gd/$f" ] && return 0
  done
  return 1
}

# has_submodules <worktree>: true when it has initialized submodules (their commits die with the worktree) or it cannot tell.
has_submodules() {
  local gd idx path
  gd=$(git -C "$1" rev-parse --absolute-git-dir 2>/dev/null) || return 0
  [ -e "$gd/modules" ] && return 0
  idx=$(git -C "$1" -c core.quotePath=false ls-files --stage 2>/dev/null) || return 0
  idx=$(printf '%s\n' "$idx" | awk -F'\t' '/^160000 /{print $2}') || return 0
  # Reads every line before exiting so no writer is killed by SIGPIPE.
  printf '%s\n' "$idx" | { hit=1; while IFS= read -r path; do
      case $path in '') ;; '"'*) hit=0 ;; *) [ -e "$1/$path/.git" ] && hit=0 ;; esac
    done; exit $hit; }
}

# new_trash <repo>: create and print a fresh trash dir, refusing symlinked or relocated .claude/worktrees.
new_trash() {
  local r=$1 d phys
  for d in "$r/.claude" "$r/.claude/worktrees"; do [ -d "$d" ] && [ ! -L "$d" ] || return 1; done
  phys=$(cd "$r/.claude/worktrees" && pwd -P) && [ "$phys" = "$(cd "$r" && pwd -P)/.claude/worktrees" ] || return 1
  mktemp -d "$r/.claude/worktrees/.trash-XXXXXX"
}

# Delete-error log, kept in a user-owned state dir rather than the repo tree.
TRASH_LOG=${XDG_STATE_HOME:-$HOME/.local/state}/disk-prune/trash.log

# bg_delete <trash dir>...: delete in detached jobs so callers return at once; failures are appended to $TRASH_LOG.
bg_delete() {
  local x; mkdir -p "$(dirname "$TRASH_LOG")" 2>/dev/null
  for x in "$@"; do
    [ -n "$x" ] || continue
    # Own process group (set -m), so killing a timed-out apply run's group leaves the delete running.
    ( set -m; nohup sh -c 'e=$(rm -rf -- "$1" 2>&1) || { [ -L "$2" ] || printf "%s\n" "$e" >> "$2"; }' _ "$x" "$TRASH_LOG" >/dev/null 2>&1 & )
  done
  return 0
}

# cwd_paths: print every process cwd; fails if lsof fails or still escapes a path (\x..), which would never match.
# A UTF-8 locale is forced because under LC_ALL=C lsof escapes every non-ASCII byte.
cwd_paths() {
  local out loc=C.UTF-8 all
  all=$(locale -a 2>/dev/null)
  case $'\n'$all$'\n' in *$'\n'en_US.UTF-8$'\n'*|*$'\n'en_US.utf8$'\n'*) loc=en_US.UTF-8 ;; esac
  out=$(LC_ALL=$loc lsof -d cwd -Fn 2>/dev/null) || return 1
  case $out in *'\x'*)
    printf '%s\n' "$out" | grep -F '\x' | sed -n '1s/^n/escaped cwd path in lsof output: /p' >&2; return 1 ;;
  esac
  printf '%s\n' "$out" | sed -n 's/^n//p'
}

# busy_now <repo> <worktree>: fresh check right before a destructive step. Succeeds (busy) when the worktree or one
# nested in it is locked, contains another registered worktree, or holds a process cwd, or when a check cannot run.
busy_now() {
  local r=$1 w=$2 wl cwds hit
  wl=$(git -C "$r" worktree list --porcelain 2>/dev/null) || return 0
  hit=$(printf '%s\n' "$wl" | awk -v w="$w" '/^worktree /{p=substr($0,10)} (p==w || index(p, w"/")==1) && /^locked/{x=1}
    /^worktree / && index(p, w"/")==1 {x=1} END{if (x) print "busy"}') || return 0
  [ -z "$hit" ] || return 0
  cwds=$(cwd_paths) || return 0
  hit=$(printf '%s\n' "$cwds" | awk -v w="$w" '$0==w || index($0, w"/")==1 {x=1} END{if (x) print "busy"}') || return 0
  [ -n "$hit" ]
}
