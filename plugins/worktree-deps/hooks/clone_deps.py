#!/usr/bin/env python3
"""PreToolUse(Bash) hook: when a command is about to install dependencies inside a .claude/worktrees/* checkout that
lacks them, first give it copy-on-write clones of node_modules / .venv from a checkout whose dependency files are
byte-identical and whose installed tree is current, so the install becomes an incremental no-op instead of several GB.
Worktree creation and removal stay Claude Code's own. Every failure path exits 0 and lets the command run unchanged."""
from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

INSTALL = re.compile(
    r"\b(npm\s+(ci|clean-install|install|i)\b|pip3?\s+install\b|python3?(\.\d+)?\s+-m\s+(pip\s+install|venv)\b|uv\s+(sync|pip\s+install|venv)\b)"
)
NPM_CI = re.compile(r"\bnpm\s+(ci|clean-install)\b")
ALLOW_CI = "WORKTREE_DEPS_ALLOW_CI=1"
CD = re.compile(r"(?:^|[;&|(]\s*)cd\s+(\"[^\"]+\"|'[^']+'|[^\s;&|)]+)")
NPM_LOCKS = ("package-lock.json", "npm-shrinkwrap.json")
PY_SPEC = re.compile(
    r"(^|/)(requirements[^/]*\.(txt|in)|constraints[^/]*\.txt|pyproject\.toml|setup\.py|setup\.cfg|uv\.lock|poetry\.lock|Pipfile\.lock|pdm\.lock|\.python-version)$"
    r"|(^|/)requirements/[^/]+\.(txt|in)$"
)
VENV_NAMES = (".venv", "venv")
STATE = "worktree-deps-clones"  # in the worktree's git dir, out of reach of tracked content


def log(msg: str) -> None:
    print(f"worktree-deps: {msg}", file=sys.stderr)


def git(args: list[str], cwd: Path) -> str | None:
    # Only index reads and rev-parse, which never run filters, hooks or fsmonitor from the repo's config.
    try:
        r = subprocess.run(["git", "-c", "core.fsmonitor=false", *args], cwd=cwd, capture_output=True, timeout=20)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return r.stdout.decode("utf-8", "surrogateescape") if r.returncode == 0 else None


def tracked(checkout: Path) -> list[str]:
    out = git(["ls-files", "-z"], checkout)
    return [p for p in out.split("\0") if p] if out else []


def worktree_of(d: Path) -> tuple[Path, Path] | None:
    """(worktree root, main checkout root) when d is inside a registered <repo>/.claude/worktrees/<name>, else None."""
    top, common = git(["rev-parse", "--show-toplevel"], d), git(["rev-parse", "--git-common-dir"], d)
    if not top or not common:
        return None
    top_p, common_p = Path(top.strip()), (d / common.strip()).resolve()
    if common_p.name != ".git":
        return None  # submodules, bare and separate-git-dir layouts: leave alone
    root = common_p.parent
    if top_p.resolve().parent != root / ".claude" / "worktrees":
        return None
    listing = git(["worktree", "list", "--porcelain", "-z"], root) or ""
    registered = {Path(x[9:]).resolve() for x in listing.split("\0") if x.startswith("worktree ")}
    return (top_p.resolve(), root) if top_p.resolve() in registered else None


def same_bytes(a: Path, b: Path, rels: list[str]) -> bool:
    try:
        return all((a / r).read_bytes() == (b / r).read_bytes() for r in rels)
    except OSError:
        return False


def inside(child: Path, parent: Path) -> bool:
    # Resolve the nearest existing ancestor so a symlinked path component cannot point the write elsewhere.
    p = child
    while not os.path.lexists(p):
        p = p.parent
    rp, pp = p.resolve(), parent.resolve()
    return rp == pp or pp in rp.parents


def clone(src: Path, dst: Path, src_root: Path, dst_root: Path) -> bool:
    # APFS clonefile (macOS) or reflink (Linux): blocks are shared until a file changes. Full copies are never made.
    if os.path.lexists(dst) or src.is_symlink() or not inside(src, src_root) or not inside(dst, dst_root):
        return False
    if sys.platform == "darwin":
        r = subprocess.run(["/bin/cp", "-c", "-R", str(src), str(dst)], capture_output=True)
        # cp -c silently falls back to copying on volumes without clone support: require the same device.
        ok = r.returncode == 0 and os.stat(src).st_dev == os.stat(dst.parent).st_dev
    else:
        ok = subprocess.run(["cp", "-R", "--reflink=always", str(src), str(dst)], capture_output=True).returncode == 0
    if not ok:
        shutil.rmtree(dst, ignore_errors=True)
    return ok


def donors(root: Path, new: Path) -> list[Path]:
    """Main checkout first, then registered sibling worktrees, newest first."""
    listing = git(["worktree", "list", "--porcelain", "-z"], root) or ""
    paths = [Path(x[9:]) for x in listing.split("\0") if x.startswith("worktree ")]
    sibs = [p for p in paths if p.parent == root / ".claude" / "worktrees" and p.resolve() != new and p.is_dir() and not p.is_symlink()]
    return [root] + sorted(sibs, key=lambda p: p.stat().st_mtime, reverse=True)


def npm_tree_current(lock_dir: Path, lock_name: str) -> bool:
    """npm's hidden lockfile must agree with the lockfile: same versions, nothing extra, only optional packages missing."""
    try:
        lock = json.loads((lock_dir / lock_name).read_text()).get("packages", {})
        hidden = json.loads((lock_dir / "node_modules" / ".package-lock.json").read_text()).get("packages", {})
    except (OSError, ValueError):
        return False
    for k, v in hidden.items():
        if k not in lock or any(lock[k].get(f) != v.get(f) for f in ("version", "resolved", "integrity", "link")):
            return False
    return all(k in hidden or v.get("optional") or v.get("peer") or k == "" for k, v in lock.items())


def npm_groups(files: list[str]):
    """Per npm lockfile: (lock path, lock dir, spec files that must match byte for byte, node_modules dirs it installs)."""
    for lock in [f for f in files if Path(f).name in NPM_LOCKS]:
        lock_dir = str(Path(lock).parent) if str(Path(lock).parent) != "." else ""
        pre = f"{lock_dir}/" if lock_dir else ""
        spec = sorted(f for f in files if f.startswith(pre) and "node_modules/" not in f and
                      (f == lock or Path(f).name in ("package.json", ".npmrc") or "/patches/" in f"/{f[len(pre):]}"))
        targets = sorted({str(Path(f).parent / "node_modules") if str(Path(f).parent) != "." else "node_modules"
                          for f in spec if Path(f).name == "package.json"})
        yield lock, lock_dir, spec, targets


def clone_npm(new: Path, root: Path, files: list[str]) -> list[str]:
    cloned = []
    for lock, lock_dir, spec, targets in npm_groups(files):
        missing = [t for t in targets if not os.path.lexists(new / t)]
        if not missing or not inside(new / missing[0], new):
            continue
        for d in donors(root, new):
            d_files = tracked(d)
            # A donor that commits anything under node_modules could ship arbitrary code through the clone.
            if set(d_files) & set(spec) != set(spec) or any("node_modules/" in f for f in d_files) or not same_bytes(d, new, spec):
                continue
            if not npm_tree_current(d / lock_dir if lock_dir else d, Path(lock).name):
                continue
            got = [t for t in missing if (d / t).is_dir() and clone(d / t, new / t, d, new)]
            if got:
                cloned += got
                log(f"cloned {', '.join(got)} from {d}")
            break
    return cloned


def venv_prefix(venv: Path) -> Path | None:
    m = re.search(r"^VIRTUAL_ENV=['\"]?([^'\"\n]+)", (venv / "bin" / "activate").read_text(errors="replace"), re.M) \
        if (venv / "bin" / "activate").is_file() else None
    return Path(m.group(1)) if m else None


def rewrite_venv(venv: Path, old_venv: Path, new_venv: Path) -> bool:
    """Point scripts, .pth files and editable-install redirectors at the new venv/worktree; False if any old path remains."""
    olds = {str(old_venv.parent), str(old_venv.parent.resolve())}
    pat = re.compile(b"|".join(re.escape(o.encode()) for o in sorted(olds, key=len, reverse=True)) + rb"(?=[/'\"\s]|$)", re.M)
    files = [venv / "pyvenv.cfg", *(venv / "bin").iterdir()]
    for sp in venv.glob("lib/python*/site-packages"):
        files += [*sp.glob("*.pth"), *sp.glob("*.py"), *sp.glob("*.egg-link"), *sp.glob("*.dist-info/direct_url.json")]
    new_b, mask = str(new_venv.parent).encode(), b"\0WTDEPS\0"
    new_pat = re.compile(re.escape(new_b) + rb"(?=[/'\"\s]|$)", re.M)
    real = venv.resolve()
    for f in files:
        if f.is_symlink() or not f.is_file() or real not in f.resolve().parents:
            continue
        data = f.read_bytes()
        # The new worktree usually sits under the donor checkout, so mask the new path before matching the old one.
        masked = new_pat.sub(mask, data)
        if b"\0" in data[:1024] or not pat.search(masked):
            continue
        fd, tmp = tempfile.mkstemp(dir=f.parent, prefix=".wtdeps-")
        with os.fdopen(fd, "wb") as out:
            out.write(pat.sub(new_b, masked).replace(mask, new_b))
            os.fchmod(out.fileno(), f.stat().st_mode & 0o7777)
        os.replace(tmp, f)
        if pat.search(new_pat.sub(mask, f.read_bytes())):
            return False
    return True


def clone_venv(new: Path, root: Path, files: list[str]) -> bool:
    spec = sorted(f for f in files if PY_SPEC.search(f) and "node_modules/" not in f)
    if not spec or any(os.path.lexists(new / n) for n in VENV_NAMES):
        return False
    for d in donors(root, new):
        venv = next((d / n for n in VENV_NAMES if (d / n / "pyvenv.cfg").is_file() and not (d / n).is_symlink()), None)
        if venv is None or sorted(f for f in tracked(d) if PY_SPEC.search(f) and "node_modules/" not in f) != spec \
                or not same_bytes(d, new, spec):
            continue
        sites = list(venv.glob("lib/python*/site-packages"))
        # Spec files edited after the last install mean the donor venv is stale.
        if not sites or max(sp.stat().st_mtime for sp in sites) < max((d / f).stat().st_mtime for f in spec):
            continue
        old = venv_prefix(venv) or venv
        dst = new / venv.name
        if not clone(venv, dst, d, new):
            return False
        if not rewrite_venv(dst, old, dst):
            shutil.rmtree(dst, ignore_errors=True)
            log(f"discarded {venv.name} clone from {d}: donor paths remained")
            return False
        log(f"cloned {venv.name} from {d}")
        return True
    return False


def state_file(new: Path) -> Path | None:
    gd = git(["rev-parse", "--absolute-git-dir"], new)
    return Path(gd.strip()) / STATE if gd else None


def record_clones(new: Path, targets: list[str]) -> None:
    sf = state_file(new)
    if sf and targets:
        old = sf.read_text().splitlines() if sf.is_file() and not sf.is_symlink() else []
        fd, tmp = tempfile.mkstemp(dir=sf.parent, prefix=".wtdeps-")
        with os.fdopen(fd, "w") as out:
            out.write("\n".join(sorted(set(old) | set(targets))) + "\n")
        os.replace(tmp, sf)


def verified_clones(new: Path, files: list[str]) -> list[str]:
    """Clones this hook made that still match the worktree's current lockfile: only these make `npm ci` pointless."""
    sf = state_file(new)
    made = set(sf.read_text().splitlines()) if sf and sf.is_file() and not sf.is_symlink() else set()
    return [t for lock, lock_dir, _, targets in npm_groups(files) for t in targets
            if t in made and (new / t).is_dir() and npm_tree_current(new / lock_dir if lock_dir else new, Path(lock).name)]


def target_dirs(cmd: str, cwd: Path) -> list[Path]:
    dirs = [cwd]
    for m in CD.finditer(cmd):
        p = Path(os.path.expanduser(m.group(1).strip("\"'")))
        dirs.append(p if p.is_absolute() else cwd / p)
    return [d for d in dirs if d.is_dir()]


def deny(reason: str) -> None:
    print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "deny",
                                             "permissionDecisionReason": reason}}))


def main() -> int:
    data = json.load(sys.stdin)
    cmd = (data.get("tool_input") or {}).get("command") or ""
    if not INSTALL.search(cmd):
        return 0
    seen = set()
    for d in target_dirs(cmd, Path(data.get("cwd") or os.getcwd())):
        wt = worktree_of(d)
        if not wt or wt[0] in seen:
            continue
        seen.add(wt[0])
        new, root = wt
        files = tracked(new)
        record_clones(new, clone_npm(new, root, files))
        clone_venv(new, root, files)
        if NPM_CI.search(cmd) and ALLOW_CI not in cmd and verified_clones(new, files):
            deny(f"node_modules in {new} is a copy-on-write clone of a checkout with an identical lockfile and a current "
                 f"install, so it is ready to use. `npm ci` would delete it and reinstall several GB. Run `npm install` "
                 f"for an incremental update, or prefix the command with {ALLOW_CI} to force a clean install.")
            return 0
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as e:  # never block a command because the optimisation failed
        log(f"skipped: {e}")
        sys.exit(0)
