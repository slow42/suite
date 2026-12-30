#!/usr/bin/env python3
"""WorktreeCreate hook: create the worktree the way Claude Code does by default, then give it copy-on-write clones of
dependency dirs (node_modules, .venv) from a checkout of the same repo whose lockfiles are identical, so a new
worktree costs almost no disk instead of a fresh multi-GB install. Cloning is best-effort and never fails creation."""
from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

JS_LOCKS = ("package-lock.json", "npm-shrinkwrap.json", "pnpm-lock.yaml", "yarn.lock", "bun.lock", "bun.lockb")
PY_DEP_FILES = re.compile(
    r"(^|/)(requirements[^/]*\.txt|pyproject\.toml|setup\.py|setup\.cfg|uv\.lock|poetry\.lock|Pipfile\.lock|pdm\.lock|\.python-version)$"
)
VENV_NAMES = (".venv", "venv")
NAME_SEGMENT = re.compile(r"^[A-Za-z0-9._+-]+$")


def log(msg: str) -> None:
    print(f"worktree-create: {msg}", file=sys.stderr)


def git(*args: str, cwd: Path | str, check: bool = True, timeout: int = 120) -> str:
    r = subprocess.run(["git", *args], cwd=cwd, capture_output=True, text=True, timeout=timeout)
    if check and r.returncode != 0:
        raise RuntimeError(f"git {' '.join(args)}: {r.stderr.strip()}")
    return r.stdout.strip() if r.returncode == 0 else ""


def base_ref_setting(root: Path) -> str:
    # Project settings override user settings, as in Claude Code.
    for f in (root / ".claude/settings.local.json", root / ".claude/settings.json", Path.home() / ".claude/settings.json"):
        try:
            v = json.loads(f.read_text()).get("worktree", {}).get("baseRef")
        except (OSError, ValueError, AttributeError):
            continue
        if v in ("fresh", "head"):
            return v
    return "fresh"


def resolve_base(root: Path, cwd: str) -> str:
    if base_ref_setting(root) == "head":
        return git("rev-parse", "HEAD", cwd=cwd)
    default = git("symbolic-ref", "--short", "refs/remotes/origin/HEAD", cwd=root, check=False)
    candidates = [default] if default else ["origin/main", "origin/master"]
    for ref in candidates:
        branch = ref.split("/", 1)[1] if ref.startswith("origin/") else ""
        if branch and not branch.startswith("-") and git("rev-parse", "--verify", "--quiet", ref, cwd=root, check=False):
            git("fetch", "--quiet", "origin", "--", f"refs/heads/{branch}:refs/remotes/origin/{branch}", cwd=root, check=False, timeout=60)
            return ref
    return git("rev-parse", "HEAD", cwd=cwd)


def copy_worktreeinclude(root: Path, dest: Path) -> None:
    # Default creation copies gitignored files matching .worktreeinclude; a WorktreeCreate hook must do it itself.
    inc = root / ".worktreeinclude"
    if not inc.is_file():
        return
    matching = git("ls-files", "--others", "--ignored", f"--exclude-from={inc}", cwd=root, check=False).splitlines()
    ignored = set(git("ls-files", "--others", "--ignored", "--exclude-standard", cwd=root, check=False).splitlines())
    real_dest = dest.resolve()
    for rel in (p for p in matching if p in ignored):
        target = dest / rel
        if os.path.lexists(target) or (root / rel).is_symlink():
            continue
        target.parent.mkdir(parents=True, exist_ok=True)
        if real_dest in target.parent.resolve().parents or target.parent.resolve() == real_dest:
            clone(root / rel, target)


def clone(src: Path, dst: Path) -> bool:
    # APFS clonefile on macOS, reflink on Linux; both share blocks until a file changes. Never fall back to a full copy.
    # Callers pass a dst that does not exist yet, so failure cleanup removes only what this call created.
    if os.path.lexists(dst):
        return False
    cmd = ["cp", "-c", "-R", str(src), str(dst)] if sys.platform == "darwin" else ["cp", "-R", "--reflink=always", str(src), str(dst)]
    ok = subprocess.run(cmd, capture_output=True).returncode == 0
    if not ok:
        shutil.rmtree(dst, ignore_errors=True) if dst.is_dir() else dst.unlink(missing_ok=True)
    return ok


def blobs(checkout: Path, match) -> tuple:
    """Index blob ids of tracked files whose path satisfies match: equal tuples mean identical dependency specs."""
    out = git("ls-files", "-s", cwd=checkout, check=False)
    return tuple(sorted((ln.split("\t", 1)[1], ln.split()[1]) for ln in out.splitlines() if match(ln.split("\t", 1)[1])))


def donors(root: Path, new: Path) -> list[Path]:
    """The main checkout, then sibling worktrees newest first. Siblings must be registered, not symlinks, and free of
    tracked edits, so a half-finished dependency change in another worktree is never propagated."""
    wt_dir = root / ".claude/worktrees"
    registered = {ln[9:] for ln in git("worktree", "list", "--porcelain", cwd=root, check=False).splitlines() if ln.startswith("worktree ")}
    sibs = [p for p in wt_dir.iterdir() if str(p) in registered and p != new and not p.is_symlink()] if wt_dir.is_dir() else []
    clean = [p for p in sibs if git("status", "--porcelain", "--untracked-files=no", cwd=p, check=False) == ""
             and subprocess.run(["git", "diff", "--quiet", "HEAD"], cwd=p, capture_output=True).returncode == 0]
    return [root] + sorted(clean, key=lambda p: p.stat().st_mtime, reverse=True)


def js_spec_matcher(lock_dir: str):
    """Lockfile, every package.json, .npmrc and patches/ under the lockfile dir: all must match for a donor to qualify."""
    prefix = f"{lock_dir}/" if lock_dir else ""

    def match(p: str) -> bool:
        if not p.startswith(prefix) or "node_modules/" in p:
            return False
        name = Path(p).name
        return name in JS_LOCKS or name in ("package.json", ".npmrc", ".yarnrc.yml", "pnpm-workspace.yaml") or "/patches/" in f"/{p[len(prefix):]}"
    return match


def node_module_dirs(checkout: Path, lock_dir: str) -> list[str]:
    # node_modules at the lockfile dir and in workspace packages below it (npm/yarn workspaces), not nested ones.
    base = checkout / lock_dir if lock_dir else checkout
    found = []
    for dirpath, dirnames, _ in os.walk(base):
        depth = len(Path(dirpath).relative_to(base).parts)
        if "node_modules" in dirnames:
            found.append(str((Path(dirpath) / "node_modules").relative_to(checkout)))
        dirnames[:] = [] if depth >= 3 else [d for d in dirnames if d not in ("node_modules", ".git") and not d.startswith(".")]
    return found


def rewrite_venv_paths(venv: Path, old: Path, new: Path) -> None:
    # Scripts, .pth files and editable-install finders embed the donor checkout's absolute path.
    pat = re.compile(re.escape(str(old).encode()) + rb"(?=[/'\"\s]|$)", re.M)
    real = venv.resolve()
    files = [venv / "pyvenv.cfg", *(venv / "bin").iterdir()]
    for sp in venv.glob("lib/python*/site-packages"):
        files += [*sp.glob("*.pth"), *sp.glob("__editable__*.py"), *sp.glob("*.egg-link"), *sp.glob("*.dist-info/direct_url.json")]
    for f in files:
        if f.is_symlink() or not f.is_file() or real not in f.resolve().parents:
            continue
        data = f.read_bytes()
        if b"\0" not in data[:1024] and pat.search(data):
            tmp = f.with_name(f".{f.name}.wtdeps")
            tmp.write_bytes(pat.sub(str(new).encode(), data))
            shutil.copymode(f, tmp)
            os.replace(tmp, f)


def clone_deps(root: Path, new: Path) -> None:
    pool = donors(root, new)
    # JS: one group per lockfile dir.
    for lock in blobs(new, lambda p: Path(p).name in JS_LOCKS):
        parent = str(Path(lock[0]).parent)
        lock_dir = "" if parent == "." else parent
        in_scope = js_spec_matcher(lock_dir)
        spec = blobs(new, in_scope)
        for d in pool:
            if blobs(d, in_scope) != spec:
                continue
            dirs = [x for x in node_module_dirs(d, lock_dir) if not (d / x).is_symlink()]
            if not dirs:
                continue
            done = [x for x in dirs if not (new / x).exists() and clone(d / x, new / x)]
            log(f"cloned {len(done)} node_modules dir(s) for {lock[0]} from {d}")
            break
    # Python: the whole set of dependency spec files must match.
    spec = blobs(new, lambda p: bool(PY_DEP_FILES.search(p)) and "node_modules/" not in p)
    if not spec:
        return
    for d in pool:
        venv = next((d / n for n in VENV_NAMES if (d / n / "pyvenv.cfg").is_file() and not (d / n).is_symlink()), None)
        if venv is None or blobs(d, lambda p: bool(PY_DEP_FILES.search(p)) and "node_modules/" not in p) != spec:
            continue
        dst = new / venv.name
        if not dst.exists() and clone(venv, dst):
            rewrite_venv_paths(dst, d, new)
            log(f"cloned {venv.name} from {d}")
        break


def main() -> int:
    data = json.load(sys.stdin)
    raw, cwd = data["name"], data.get("cwd") or os.getcwd()
    segments = raw.split("/")
    if len(raw) > 64 or not all(NAME_SEGMENT.match(x) and x not in (".", "..") for x in segments):
        log(f"refusing worktree name {raw!r}")
        return 1
    name = "+".join(segments)  # nested names are flattened, as Claude Code does
    try:
        common = Path(git("rev-parse", "--path-format=absolute", "--git-common-dir", cwd=cwd))
        if common.name != ".git":
            raise RuntimeError(f"bare or unusual repo layout at {common}")
        root = common.parent
        wt_dir = root / ".claude/worktrees"
        for d in (root / ".claude", wt_dir):
            if d.is_symlink():
                raise RuntimeError(f"refusing symlinked {d}")
        wt_dir.mkdir(parents=True, exist_ok=True)
        if wt_dir.resolve() != root.resolve() / ".claude/worktrees":
            raise RuntimeError(f"{wt_dir} resolves outside the repo")
        path = wt_dir / name
        if path.parent != wt_dir or path.is_symlink():
            raise RuntimeError(f"bad worktree path {path}")
        if f"worktree {path}\n" in git("worktree", "list", "--porcelain", cwd=root) + "\n":
            print(path)
            return 0
        branch = f"worktree-{name}"
        if git("rev-parse", "--verify", "--quiet", f"refs/heads/{branch}", cwd=root, check=False):
            git("worktree", "add", str(path), branch, cwd=root)
        else:
            git("worktree", "add", "--no-track", "-b", branch, str(path), resolve_base(root, cwd), cwd=root)
    except (RuntimeError, OSError, subprocess.TimeoutExpired) as e:
        log(str(e))
        return 1
    try:
        copy_worktreeinclude(root, path)
        clone_deps(root, path)
    except Exception as e:  # deps are an optimisation; the worktree is already usable
        log(f"dependency cloning skipped: {e}")
    print(path)
    return 0


if __name__ == "__main__":
    sys.exit(main())
