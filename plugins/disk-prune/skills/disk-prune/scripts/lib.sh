# Sourced by the apply scripts. Trash dirs are per run, inside a verified physical <repo>/.claude/worktrees, and only
# the exact dirs this run created are ever deleted.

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
  git -C "$r" worktree list --porcelain 2>/dev/null | grep -qxF "worktree $w" && echo "$w"
}

# new_trash <repo>: create and print a fresh trash dir, refusing symlinked or relocated .claude/worktrees.
new_trash() {
  local r=$1 d phys
  for d in "$r/.claude" "$r/.claude/worktrees"; do [ -d "$d" ] && [ ! -L "$d" ] || return 1; done
  phys=$(cd "$r/.claude/worktrees" && pwd -P) && [ "$phys" = "$(cd "$r" && pwd -P)/.claude/worktrees" ] || return 1
  mktemp -d "$r/.claude/worktrees/.trash-XXXXXX"
}

# bg_delete <dir>...: delete in a detached job so callers return at once.
bg_delete() {
  local a=() x; for x in "$@"; do [ -n "$x" ] && a+=("$x"); done
  [ ${#a[@]} -gt 0 ] && { nohup rm -rf -- "${a[@]}" >/dev/null 2>&1 & }
  return 0
}

# busy_now <repo> <worktree>: fresh check right before a destructive step. Succeeds (busy) when the worktree or one
# nested in it is locked, contains another registered worktree, or holds a process cwd, or when a check cannot run.
busy_now() {
  local r=$1 w=$2 wl cwds
  wl=$(git -C "$r" worktree list --porcelain 2>/dev/null) || return 0
  awk -v w="$w" '/^worktree /{p=substr($0,10)} (p==w || index(p, w"/")==1) && /^locked/{x=1}
    /^worktree / && index(p, w"/")==1 {x=1} END{exit !x}' <<< "$wl" && return 0
  cwds=$(lsof -d cwd -Fn 2>/dev/null) || return 0
  sed -n 's/^n//p' <<< "$cwds" | awk -v w="$w" '$0==w || index($0, w"/")==1 {x=1} END{exit !x}'
}
