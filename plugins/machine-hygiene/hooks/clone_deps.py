#!/usr/bin/env python3
"""PreToolUse(Bash) hook: when a command is about to install dependencies inside a .claude/worktrees/* checkout that
lacks them, first give it copy-on-write clones of node_modules / .venv from a checkout whose dependency files are
byte-identical and whose installed tree is current, so the install becomes an incremental no-op instead of several GB.
Worktree creation and removal stay Claude Code's own. Every failure path exits 0 and lets the command run unchanged."""
from __future__ import annotations

import ctypes
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.parse
from pathlib import Path

NPM_LOCKS = ("package-lock.json", "npm-shrinkwrap.json")
PY_SPEC = re.compile(
    r"(^|/)([^/]*requirements[^/]*\.(txt|in)|[^/]*constraints[^/]*\.txt|pyproject\.toml|setup\.py|setup\.cfg|uv\.lock|poetry\.lock|Pipfile\.lock|pdm\.lock|\.python-version)$"
    r"|(^|/)[^/]*requirements[^/]*\.lock$|(^|/)requirements/.+\.(txt|in)$"
)
VENV_NAMES = (".venv", "venv")
DEP_DIRS = {"node_modules", ".venv", "venv"}
ENV_ASSIGN = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")
NODE_VERSION_FILES = (".nvmrc", ".node-version")
NL = "\x01"  # stands in for an unquoted newline while tokenising
NOT_PROJECT = {"-g", "--global", "--user", "--target", "-t", "--prefix", "--root", "--system"}
WRAPPERS = {"time", "env", "command", "exec", "nice", "nohup", "if", "then", "else", "elif", "do", "while", "until", "!"}
UV_VALUE_OPTS = {"--directory", "--project", "--python", "-p", "--config-file", "--cache-dir"}
STALE_STAGE = 600  # seconds before a leftover .wtdeps-* stage (from a killed hook) is removed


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


def tracks_deps(files: list[str]) -> bool:
    # A checkout that commits dependency dirs could ship arbitrary code through a clone; match case-insensitively for APFS.
    return any(DEP_DIRS & {c.casefold() for c in f.split("/")} for f in files)


# ---- command parsing -------------------------------------------------------------------------------------------------

def strip_comments(cmd: str) -> str:
    """Drop unquoted `# …` comments, tracking quotes, so an apostrophe in a comment ("# don't") can't pair with another."""
    out, i, quote = [], 0, None
    while i < len(cmd):
        c = cmd[i]
        if quote:
            if c == "\\" and quote == '"' and i + 1 < len(cmd):
                out.append(cmd[i:i + 2])
                i += 2
                continue
            quote = None if c == quote else quote
        elif c == "\\" and i + 1 < len(cmd):
            out.append(cmd[i:i + 2])
            i += 2
            continue
        elif c in "'\"":
            quote = c
        elif c == "#" and (i == 0 or cmd[i - 1] in " \t\n;&|("):
            j = cmd.find("\n", i)
            i = len(cmd) if j < 0 else j
            continue
        out.append(c)
        i += 1
    return "".join(out)


def steps(cmd: str, cwd: Path) -> list[tuple[str, Path]] | None:
    """Split a shell command into (kind, dir) steps, following `cd` and restoring the dir after a `( … )` subshell.
    kind is npm-ci, npm-install, pip, venv, cd or other. None when it can't be tokenised (the hook then does nothing)."""
    def tokenise(text: str) -> list[str]:
        lex = shlex.shlex(text.replace("\\\n", " ").replace("\n", f" {NL} "), posix=True, punctuation_chars=";&|()<>")
        lex.whitespace_split, lex.commenters = True, ""
        return list(lex)
    try:
        tokens = tokenise(strip_comments(cmd))
    except ValueError:
        return None
    out, cur, here, stack, comment, skip = [], [], cwd, [], False, False
    for tok in tokens + [NL]:
        if tok == NL:
            comment = False
        if comment:
            continue
        if skip:
            skip = False
            continue
        if tok.startswith("#") and not cur:
            comment = True
            continue
        if "<<" in tok and set(tok) <= set("<>&-"):
            return None  # heredoc bodies aren't commands; don't guess
        if tok and set(tok) <= set("<>&") and ("<" in tok or ">" in tok):
            # Redirection: drop an fd number before it and the target after it (2>&1, &> log, > /dev/null).
            if cur and cur[-1].isdigit():
                cur.pop()
            skip = True
            continue
        if tok == NL or (tok and set(tok) <= set(";&|()")):
            if cur:
                kind, d = classify(cur, here)
                out.append((kind, d))
                here = d if kind == "cd" else here
            cur = []
            for ch in tok:  # shlex joins adjacent punctuation, e.g. ");" or "&&("
                if ch == "(":
                    stack.append(here)
                elif ch == ")" and stack:
                    here = stack.pop()
        elif tok.startswith("#"):
            comment = True
            if cur:
                kind, d = classify(cur, here)
                out.append((kind, d))
                here = d if kind == "cd" else here
            cur = []
        else:
            cur.append(tok)
    return out


def classify(argv: list[str], here: Path) -> tuple[str, Path]:
    while argv and (ENV_ASSIGN.match(argv[0]) or argv[0] in WRAPPERS):
        argv = argv[1:]
    if not argv:
        return "other", here
    prog, rest = Path(argv[0]).name, argv[1:]
    if prog == "cd":
        p = Path(os.path.expanduser(rest[0])) if rest else Path.home()
        return "cd", (p if p.is_absolute() else here / p)
    if argv[0] in ("source", ".") and rest and Path(rest[0]).name == "activate":
        return "activate", here
    if prog == "rm" and any(Path(a).name in DEP_DIRS for a in rest):
        return "rm-deps", here  # the command clears deps itself: a clone would be deleted at once
    keys = {a.split("=", 1)[0] for a in rest}
    if keys & NOT_PROJECT or "--location=global" in rest or ["--location", "global"] in [rest[i:i + 2] for i in range(len(rest))]:
        return "other", here  # global, user or elsewhere-targeted installs don't use the project's deps
    if prog == "npm" and "-C" in rest:
        return "other", here  # -C is --prefix: installs elsewhere
    creates_venv = prog == "virtualenv" or "venv" in rest[:3] or "virtualenv" in rest[:3]
    if "/" in argv[0] and os.path.isabs(argv[0]) and not re.search(r"/\.?venv/bin/", argv[0]) and not creates_venv:
        return "other", here  # an absolute installer outside a project venv (/tmp/tools/bin/pip)
    if prog == "npm":
        # The first word that isn't an option or an option's value (npm -w web install).
        sub = next((a for i, a in enumerate(rest) if not a.startswith("-")
                    and not (i and rest[i - 1] in ("-w", "--workspace", "-C", "--prefix"))), "")
        if sub in ("ci", "clean-install"):
            return "npm-ci", here
        if sub in ("install", "i", "add"):
            return "npm-install", here
    # A bare pip/python resolves from PATH and only uses the project venv once one is activated.
    bare = "pip" if "/" in argv[0] else "pip-bare"
    m = re.match(r"(.*?)/?\.?venv/bin/[^/]+$", argv[0])
    if m and not os.path.isabs(argv[0]):
        here = here / m.group(1) if m.group(1) else here  # backend/.venv/bin/pip installs into backend/.venv
    if re.fullmatch(r"pip3?(\.\d+)?", prog) and "install" in rest:
        return bare, here
    if prog == "virtualenv":
        return "venv", here
    if prog == "uv":
        args, i = [], 0
        while i < len(rest):  # drop global options so `uv -q venv` and `uv --directory x sync` are recognised
            if rest[i] in UV_VALUE_OPTS:
                if rest[i] in ("--directory", "--project") and i + 1 < len(rest):
                    here = here / os.path.expanduser(rest[i + 1])  # absolute values replace here
                i += 2
                continue
            if not rest[i].startswith("-"):
                args.append(rest[i])
            i += 1
        if args[:1] == ["venv"]:
            return "venv", here
        if args[:1] == ["sync"] or args[:2] == ["pip", "install"]:
            return "pip", here
    if re.fullmatch(r"python3?(\.\d+)?", prog) and "-m" in rest:
        mod = rest[rest.index("-m") + 1:rest.index("-m") + 2]
        if mod in (["venv"], ["virtualenv"]):
            return "venv", here
        if mod == ["pip"] and "install" in rest:
            return bare, here
    return "other", here


# ---- worktrees and donors --------------------------------------------------------------------------------------------

def worktree_paths(root: Path) -> list[Path]:
    # Line-based porcelain: -z needs git 2.36+.
    return [Path(x[9:]) for x in (git(["worktree", "list", "--porcelain"], root) or "").splitlines() if x.startswith("worktree ")]


def worktree_of(d: Path) -> tuple[Path, Path] | None:
    """(worktree root, main checkout root) when d is inside a registered <repo>/.claude/worktrees/<name>, else None."""
    if not d.is_dir():
        return None
    top, common = git(["rev-parse", "--show-toplevel"], d), git(["rev-parse", "--git-common-dir"], d)
    if not top or not common:
        return None
    top_p, common_p = Path(top.strip()).resolve(), (d / common.strip()).resolve()
    if common_p.name != ".git":
        return None  # submodules, bare and separate-git-dir layouts: leave alone
    root = common_p.parent
    if top_p.parent != root / ".claude" / "worktrees":
        return None
    registered = {p.resolve() for p in worktree_paths(root)}
    return (top_p, root) if top_p in registered else None


def donors(root: Path, new: Path) -> list[tuple[Path, list[str]]]:
    """Main checkout first, then registered sibling worktrees newest first, with their tracked files; never one that
    commits dependency dirs."""
    paths = worktree_paths(root)
    sibs = [p for p in paths if p.parent == root / ".claude" / "worktrees" and p.resolve() != new and p.is_dir() and not p.is_symlink()]
    out = []
    for d in [root] + sorted(sibs, key=lambda p: p.stat().st_mtime, reverse=True):
        files = tracked(d)
        if files and not tracks_deps(files):
            out.append((d, files))
    return out


def same_bytes(a: Path, b: Path, rels: list[str]) -> bool:
    try:
        return all((a / r).read_bytes() == (b / r).read_bytes() for r in rels)
    except OSError:
        return False


def newest_mtime(base: Path, rels: list[str]) -> float:
    """Newest mtime of the spec files and their patches/ and requirements/ dirs, where deleting a file bumps the dir."""
    paths = {base / r for r in rels} | {(base / r).parent for r in rels if Path(r).parent.name in ("patches", "requirements")}
    try:
        return max(p.stat().st_mtime for p in paths)
    except OSError:
        return float("inf")  # a spec file missing on disk: treat the install as stale


def inside(child: Path, parent: Path) -> bool:
    # Resolve the nearest existing ancestor so a symlinked path component cannot point the write elsewhere.
    p = child
    while not os.path.lexists(p):
        p = p.parent
    rp, pp = p.resolve(), parent.resolve()
    return rp == pp or pp in rp.parents


def cow_supported(src_dir: Path, dst_dir: Path) -> bool:
    """Clone one small file first: cp -c silently falls back to a full copy where clonefile is unsupported."""
    # Any regular file on the same volume will do; fall back to src_dir's siblings when it holds none.
    pick = lambda it: next((p for p in it if p.is_file() and not p.is_symlink()), None)
    probe = (pick(src_dir.rglob("*")) or pick(src_dir.parent.iterdir())) if src_dir.is_dir() else None
    if probe is None:
        return False
    try:
        stage = tempfile.mkdtemp(dir=dst_dir, prefix=".wtdeps-probe-")
    except OSError:
        return False
    target = Path(stage) / "probe"
    try:
        if sys.platform == "darwin":
            libc = ctypes.CDLL(None, use_errno=True)
            return libc.clonefile(str(probe).encode(), str(target).encode(), 0) == 0
        return subprocess.run(["cp", "--reflink=always", str(probe), str(target)], capture_output=True).returncode == 0
    except (OSError, AttributeError):
        return False
    finally:
        shutil.rmtree(stage, ignore_errors=True)


def clone_into(src: Path, dst: Path, src_root: Path, dst_root: Path, finish=None) -> bool:
    """Clone src to a temp name beside dst, run finish(tmp) (False discards it), then rename into place, so dst is
    never partial. APFS clonefile (macOS) or reflink (Linux) only: blocks are shared until a file changes."""
    if os.path.lexists(dst) or src.is_symlink() or not inside(src, src_root) or not inside(dst, dst_root):
        return False
    for old in dst.parent.glob(".wtdeps-*"):  # stages left by a hook that was killed mid-copy
        try:
            if old.is_dir() and not old.is_symlink() and time.time() - old.stat().st_mtime > STALE_STAGE:
                shutil.rmtree(old, ignore_errors=True)
        except OSError:
            pass
    if not cow_supported(src, dst.parent):
        return False
    stage = Path(tempfile.mkdtemp(dir=dst.parent, prefix=".wtdeps-"))
    (stage / ".gitignore").write_text("*\n")  # if the hook is killed mid-copy, git still ignores the leftover
    tmp = stage / dst.name
    try:
        if sys.platform == "darwin":
            ok = subprocess.run(["/bin/cp", "-c", "-R", str(src), str(tmp)], capture_output=True).returncode == 0
        else:
            ok = subprocess.run(["cp", "-R", "--reflink=always", str(src), str(tmp)], capture_output=True).returncode == 0
        if ok and (finish is None or finish(tmp)) and not os.path.lexists(dst):
            os.rename(tmp, dst)
            return True
        return False
    finally:
        shutil.rmtree(stage, ignore_errors=True)


# ---- npm -------------------------------------------------------------------------------------------------------------

def npm_tree_current(lock_dir: Path, lock_name: str) -> bool:
    """npm's hidden lockfile must agree with the lockfile: same versions and sources, nothing extra, only optional
    packages missing."""
    try:
        lock = json.loads((lock_dir / lock_name).read_text()).get("packages", {})
        hidden = json.loads((lock_dir / "node_modules" / ".package-lock.json").read_text()).get("packages", {})
    except (OSError, ValueError):
        return False
    for k, v in hidden.items():
        if k not in lock or any(lock[k].get(f) != v.get(f) for f in ("version", "resolved", "integrity", "link")):
            return False
    return all(k in hidden or v.get("optional") or v.get("peer") or k == "" for k, v in lock.items())


def _dir(f: str) -> str:
    return f.rsplit("/", 1)[0] if "/" in f else ""


def npm_groups(files: list[str]):
    """Per npm lockfile: (lock path, lock dir, spec files that must match byte for byte, node_modules dirs it installs).
    Subtrees with their own lockfile belong to that lockfile's group only."""
    names = ("package.json", ".npmrc", *NODE_VERSION_FILES, *NPM_LOCKS)
    # Pre-filter with plain string ops: a monorepo index has tens of thousands of paths.
    relevant = [f for f in files if "node_modules/" not in f and (f.rsplit("/", 1)[-1] in names or "patches/" in f)]
    locks = [f for f in relevant if f.rsplit("/", 1)[-1] in NPM_LOCKS]
    lock_dirs = {_dir(f) for f in locks}
    for lock in locks:
        lock_dir = _dir(lock)
        pre = f"{lock_dir}/" if lock_dir else ""
        nested = [f"{d}/" for d in lock_dirs if d != lock_dir and d.startswith(pre)]
        # patch-package keeps patches in <project>/patches/; other patches/ dirs (k8s overlays…) are unrelated.
        spec = sorted(f for f in relevant if f.startswith(pre) and not any(f.startswith(n) for n in nested)
                      and (f == lock or (f.rsplit("/", 1)[-1] in names and f.rsplit("/", 1)[-1] not in NPM_LOCKS)
                           or f.startswith(pre + "patches/")))
        # .nvmrc / .node-version in an ancestor directory also decide which Node the install was built for.
        spec += sorted(f for f in relevant if f.rsplit("/", 1)[-1] in NODE_VERSION_FILES and f not in spec
                       and (not _dir(f) or pre.startswith(_dir(f) + "/")))
        spec.sort()
        targets = sorted({f"{_dir(f)}/node_modules" if _dir(f) else "node_modules"
                          for f in spec if f.rsplit("/", 1)[-1] == "package.json"})
        yield lock, lock_dir, spec, targets


def npm_spec_of(files: list[str], lock: str) -> list[str]:
    return next((g[2] for g in npm_groups(files) if g[0] == lock), [])


def workspace_targets(base: Path, lock_name: str, lock_dir: str, files: list[str] = ()) -> list[str] | None:
    """node_modules dirs npm installs for this lockfile: the project's own plus each workspace's (the lockfile's
    non-node_modules package keys), so stray nested package.json dirs are never cloned."""
    try:
        name = lock_name if (base / lock_name).is_file() else next(n for n in NPM_LOCKS if (base / n).is_file())
        pkgs = json.loads((base / name).read_text()).get("packages", {})
    except (OSError, ValueError, StopIteration):
        return None
    pre = f"{lock_dir}/" if lock_dir else ""
    own_locks = {_dir(f) for f in files if f.rsplit("/", 1)[-1] in NPM_LOCKS}
    # file:../x dependencies appear as ../x keys: those projects aren't this lockfile's to clone.
    inside_keys = [k for k in pkgs if k and "node_modules" not in k and not k.startswith(("/", "..")) and "/../" not in f"/{k}/"]
    # A file: dependency with its own lockfile is a separate project, checked on its own.
    return sorted({f"{pre}node_modules"} | {f"{pre}{k}/node_modules" for k in inside_keys if f"{pre}{k}" not in own_locks})


def links_outside(nm: Path, donor: Path) -> bool:
    """True if a top-level (or @scope) entry is an absolute symlink into the donor checkout, which a clone would keep
    pointing at the donor's sources."""
    droot = str(donor.resolve())
    try:
        entries = [e for e in os.scandir(nm)]
        entries += [s for e in entries if e.name.startswith("@") and e.is_dir(follow_symlinks=False) for s in os.scandir(e.path)]
        for e in entries:
            if e.is_symlink():
                t = os.readlink(e.path)
                if os.path.isabs(t) and (t == droot or t.startswith(droot + "/") or os.path.realpath(t).startswith(droot + "/")):
                    return True
    except OSError:
        return True
    return False


def npm_quiet(nm: Path, hidden: Path) -> tuple | None:
    """A fingerprint of node_modules that changes while npm is installing. npm writes the hidden lockfile last, so a
    finished install leaves no top-level entry newer than it. None while an install looks in progress."""
    try:
        h = hidden.stat().st_mtime
        # Dot entries are tool caches (.vite, .cache) that change without an install.
        tops = [(e.name, e.stat(follow_symlinks=False).st_mtime) for e in os.scandir(nm) if not e.name.startswith(".")]
    except OSError:
        return None
    if any(m > h + 2 for _, m in tops):
        return None
    return h, hidden.stat().st_size, sorted(tops)


def disk_patches(base: Path) -> dict[str, bytes] | None:
    """patch-package patches actually on disk (tracked or not): name -> bytes."""
    pd = base / "patches"
    try:
        return {e.name: Path(e.path).read_bytes() for e in os.scandir(pd) if e.is_file()} if pd.is_dir() else {}
    except OSError:
        return None


def clone_npm(new: Path, rels: list[Path], files: list[str], pool) -> list[str]:
    """Clone node_modules for the npm projects the install dirs (rels, relative to new) belong to."""
    cloned, groups = [], list(npm_groups(files))
    contains = lambda ld, r: ld == "" or r == ld or r.startswith(ld + "/")
    # Only the innermost lockfile project around each install dir; other lockfiles aren't touched by it.
    pkg_dirs = {_dir(f) for f in files if f.rsplit("/", 1)[-1] == "package.json" and "node_modules/" not in f}
    wanted = set()
    for r in rels:
        rs = "" if str(r) == "." else str(r)
        lock_dir = max((g[1] for g in groups if contains(g[1], rs)), key=len, default=None)
        # The nearest package.json decides the project: a standalone one without a lockfile isn't the root's.
        near = max((p for p in pkg_dirs if contains(p, rs)), key=len, default=None)
        if lock_dir is not None and near is not None and near != lock_dir:
            ws = workspace_targets(new / lock_dir if lock_dir else new, NPM_LOCKS[0], lock_dir, files) or []
            if f"{near}/node_modules" not in ws:
                continue
        wanted.add(lock_dir)
    for lock, lock_dir, spec, _ in groups:
        if lock_dir not in wanted:
            continue
        base_new = new / lock_dir if lock_dir else new
        # Once the project's own node_modules exists, leave it to npm: later installs mustn't rescan donors.
        if os.path.lexists(base_new / "node_modules"):
            continue
        targets = workspace_targets(base_new, Path(lock).name, lock_dir, files) or []
        missing = [t for t in targets if not os.path.lexists(new / t)]
        if not missing:
            continue
        for d, d_files in pool():
            base = d / lock_dir if lock_dir else d
            # Cheap lockfile check first; then the donor's own spec set must be exactly ours (an extra patch there
            # means a differently patched install).
            if not same_bytes(d, new, [lock]) or sorted(npm_spec_of(d_files, lock)) != spec or not same_bytes(d, new, spec):
                continue
            # An applied but uncommitted patch in the donor is invisible to git: compare the patches dirs on disk.
            proj_dirs = [Path(t).parent for t in targets]  # the project and each workspace may keep patches/
            dps = [disk_patches(d / pd) for pd in proj_dirs]
            if None in dps or dps != [disk_patches(new / pd) for pd in proj_dirs]:
                continue
            if links_outside(base / "node_modules", d):
                continue
            hidden = base / "node_modules" / ".package-lock.json"
            # The install must postdate every spec file (a pull without reinstall), match the lockfile and be finished.
            try:
                if hidden.stat().st_mtime < newest_mtime(d, spec) or not npm_tree_current(base, Path(lock).name):
                    continue
            except OSError:
                continue
            before = npm_quiet(base / "node_modules", hidden)
            if before is None:
                continue
            got = [t for t in missing if (d / t).is_dir() and clone_into(
                d / t, new / t, d, new, finish=lambda _tmp: npm_quiet(base / "node_modules", hidden) == before)]
            if got:
                cloned += got
                log(f"cloned {', '.join(got)} from {d}")
                break
    return cloned


# ---- python ----------------------------------------------------------------------------------------------------------

def venv_prefix(venv: Path) -> Path | None:
    """The absolute path the venv was created at, from a literal VIRTUAL_ENV assignment in bin/activate."""
    act = venv / "bin" / "activate"
    if not act.is_file():
        return None
    for m in re.finditer(r"^\s*(?:export\s+)?VIRTUAL_ENV=(.+)$", act.read_text(errors="replace"), re.M):
        try:
            parts = shlex.split(m.group(1))
        except ValueError:
            continue
        if len(parts) == 1 and parts[0].startswith("/") and "$" not in parts[0] and "`" not in parts[0]:
            return Path(parts[0])
    return None


def rewrite_venv(venv: Path, olds: set[str], final: Path, new_root: Path, foreign: set[str]) -> bool:
    """In the staged clone at venv, point scripts, .pth files, editable-install redirectors and kernel specs at
    final (the venv's real destination), replacing the donor checkout root (olds) with new_root. False if any old path
    remains, a path points into another checkout (foreign), a python shebang points outside final, or an editable
    path is missing or empty in the new worktree."""
    new_b, mask = str(new_root).encode(), b"\0WTDEPS\0"
    alts = b"|".join(re.escape(o.encode()) for o in sorted(olds, key=len, reverse=True))
    pat = re.compile(rb"(?:" + alts + rb")(?=[/'\"\s:;,]|$)", re.M)
    new_pat = re.compile(re.escape(new_b) + rb"(?=[/'\"\s:;,]|$)", re.M)
    others = b"|".join(re.escape(o.encode()) for o in sorted(foreign, key=len, reverse=True))
    foreign_pat = re.compile(rb"(?:" + others + rb")(?=[/'\"\s:;,]|$)", re.M) if others else None
    files = [venv / "pyvenv.cfg", *(venv / "bin").iterdir(), *venv.glob("share/jupyter/kernels/*/kernel.json"),
             *(p for p in venv.glob("etc/**/*") if p.is_file() and p.stat().st_size < 1 << 20)]
    for sp in venv.glob("lib/python*/site-packages"):
        files += [*sp.glob("*.pth"), *sp.glob("*.py"), *sp.glob("*.egg-link"), *sp.glob("*.dist-info/direct_url.json")]
    real = venv.resolve()
    for f in files:
        if f.is_symlink() or not f.is_file() or real not in f.resolve().parents:
            continue
        data = f.read_bytes()
        if b"\0" in data[:1024]:
            continue
        # The new worktree usually sits under the donor checkout, so mask the new path before matching the old one.
        masked = new_pat.sub(mask, data)
        if pat.search(masked):
            fd, tmp = tempfile.mkstemp(dir=f.parent, prefix=".wtdeps-")
            with os.fdopen(fd, "wb") as out:
                out.write(pat.sub(new_b, masked).replace(mask, new_b))
                os.fchmod(out.fileno(), f.stat().st_mode & 0o7777)
            os.replace(tmp, f)
            data = f.read_bytes()
            if pat.search(new_pat.sub(mask, data)):
                return False
        if foreign_pat and foreign_pat.search(new_pat.sub(mask, data)):
            return False  # e.g. a .pth or editable install pointing into the main checkout or a third worktree
        first = data.split(b"\n", 1)[0]
        if f.parent.name == "bin" and first.startswith(b"#!/") and b"python" in first and not first.startswith(b"#!/usr/bin/env ") \
                and not first.startswith(b"#!" + str(final).encode() + b"/"):
            return False  # a script bound to another environment's interpreter
        # Editable installs and .pth entries must point at paths that exist in the new worktree (an uninitialised
        # submodule or an untracked build dir in the donor would leave imports broken while pip reports them installed).
        # .pth, editable finders and meson/scikit-build loaders alike; direct_url.json only records where a wheel came from.
        if "site-packages" in f.parts and f.name != "direct_url.json":
            for m in re.finditer(re.escape(new_b) + rb"/[^\s'\"\0]*", data):
                p = m.group().decode(errors="replace")
                if p.startswith(str(final) + "/") or p == str(final):
                    continue
                # Flat-layout finders map a module to its path minus .py; an uninitialised submodule is an empty dir.
                if os.path.isdir(p):
                    if not any(os.scandir(p)):
                        return False
                elif not os.path.exists(p) and not os.path.exists(p + ".py"):
                    return False
    return True


def donor_paths_ok(venv: Path, olds: set[str], new: Path, foreign: set[str]) -> bool:
    """Read-only precheck of the donor's site-packages, so a venv the rewrite would reject is never copied: every
    path under the donor root must exist (non-empty) in the new worktree, and none may point into another checkout."""
    real_venv = venv.resolve()
    roots = sorted(olds, key=len, reverse=True)
    under = lambda path: any(path == o or path.startswith(o + "/") for o in olds)
    for sp in venv.glob("lib/python*/site-packages"):
        # A non-editable install of a local dir (pip install ./libs/x) copied the donor's sources into site-packages;
        # the new branch may have changed them.
        for du in sp.glob("*.dist-info/direct_url.json"):
            try:
                info = json.loads(du.read_text())
            except (OSError, ValueError):
                return False
            url = info.get("url", "")
            if url.startswith("file://") and "dir_info" in info and not info["dir_info"].get("editable") and under(url[7:]):
                return False
        for f in [*sp.glob("*.pth"), *sp.glob("*.py"), *sp.glob("*.egg-link")]:
            try:
                text = f.read_text(errors="replace") if f.stat().st_size < 1 << 20 else ""
            except OSError:
                return False
            for m in re.finditer(r"/[^\s'\"\0:;,]+", text):
                path = m.group()
                if any(path == o or path.startswith(o + "/") for o in foreign - olds):
                    if not any(path == o or path.startswith(o + "/") for o in olds):
                        return False
                old = next((o for o in roots if path == o or path.startswith(o + "/")), None)
                if old is None:
                    continue
                if Path(path).resolve() == real_venv or real_venv in Path(path).resolve().parents:
                    continue
                mapped = str(new) + path[len(old):]
                if os.path.isdir(mapped):
                    if not any(os.scandir(mapped)):
                        return False
                elif not os.path.exists(mapped) and not os.path.exists(mapped + ".py"):
                    return False
    for f in (venv / "bin").iterdir():
        try:
            first = f.open("rb").readline() if f.is_file() and not f.is_symlink() else b""
        except OSError:
            continue
        if first.startswith(b"#!/") and b"python" in first and not first.startswith(b"#!/usr/bin/env "):
            target = first[2:].split()[0].decode(errors="replace")
            if not under(target) and not target.startswith(str(real_venv) + "/"):
                return False  # bound to another environment's interpreter; the rewrite would reject it after copying
    return True


def site_snapshot(venv: Path):
    sites = sorted(venv.glob("lib/python*/site-packages"))
    try:
        # Entry mtimes too: pip extracting into an existing package dir bumps that dir, not site-packages.
        return [(sp.stat().st_mtime, sorted((e.name, e.stat(follow_symlinks=False).st_mtime) for e in os.scandir(sp)))
                for sp in sites]
    except OSError:
        return None


def clone_venv(new: Path, root: Path, rel: Path, files: list[str], pool) -> bool:
    """Clone a donor's venv for an install run in new/rel: the nearest .venv/venv at rel or above it."""
    spec = sorted(f for f in files if PY_SPEC.search(f) and "node_modules/" not in f)
    levels = [rel, *rel.parents]
    if not spec or any(os.path.lexists(new / lv / n) for lv in levels for n in VENV_NAMES):
        return False
    for d, d_files in pool():
        venv = next((d / lv / n for lv in levels for n in VENV_NAMES
                     if (d / lv / n / "pyvenv.cfg").is_file() and not (d / lv / n).is_symlink()), None)
        if venv is None or sorted(f for f in d_files if PY_SPEC.search(f) and "node_modules/" not in f) != spec \
                or not same_bytes(d, new, spec):
            continue
        sites = list(venv.glob("lib/python*/site-packages"))
        # Spec files edited after the last install mean the venv is stale. (Pins can't be checked: monorepos keep
        # requirement files for other images whose pins conflict with the dev venv.)
        if not sites or max(sp.stat().st_mtime for sp in sites) < newest_mtime(d, spec):
            continue
        # An empty or aborted venv holds nothing beyond pip/setuptools.
        if not any(not re.match(r"(pip|setuptools|wheel)-", di.name) for sp in sites for di in sp.glob("*.dist-info")):
            continue
        olds = {str(d), str(d.resolve())}
        prefix, vrel = venv_prefix(venv), str(venv.relative_to(d))
        # The checkout root the venv was created under, if it was moved since (prefix minus its relative path).
        if prefix and str(prefix).endswith("/" + vrel):
            old_root = Path(str(prefix)[: -len(vrel) - 1])
            olds |= {str(old_root), str(old_root.resolve())}
        olds |= {urllib.parse.quote(o) for o in olds}  # direct_url.json percent-encodes paths (feat+x -> feat%2Bx)
        dst = new / vrel
        before = site_snapshot(venv)

        foreign = {str(x) for w in [root, *worktree_paths(root)] for x in (w, w.resolve())} - olds - {str(new)}
        if not donor_paths_ok(venv, olds, new, foreign):
            log(f"skipped {vrel} from {d}: it holds a local install, paths missing here, or links into another checkout or interpreter")
            continue

        def finish(tmp: Path) -> bool:
            # A concurrent pip/uv run in the donor would leave a half-written package in the copy.
            return before is not None and site_snapshot(venv) == before and rewrite_venv(tmp, olds, dst, new, foreign)
        if clone_into(venv, dst, d, new, finish=finish):
            log(f"cloned {venv.relative_to(d)} from {d}")
            return True
        log(f"skipped {venv.relative_to(d)} from {d}: clone, recheck or path rewrite failed")
    return False


# ---- main ----------------------------------------------------------------------------------------------------------

def main() -> int:
    data = json.load(sys.stdin)
    cmd = (data.get("tool_input") or {}).get("command") or ""
    if not re.search(r"\b(npm|pip3?|uv|virtualenv|python3?(\.\d+)?)\b", cmd):
        return 0
    plan = steps(cmd, Path(data.get("cwd") or os.getcwd()))
    if not plan:
        return 0
    seen = {}
    for kind, d in plan:
        # `npm ci` deletes node_modules first, so cloning before it would only waste time.
        if kind in ("npm-install", "npm-ci", "pip", "pip-bare", "venv", "rm-deps"):
            wt = worktree_of(d)
            if wt:
                seen.setdefault(wt, []).append((kind, d))
    for (new, root), acts in seen.items():
        cache = []
        pool = lambda: cache or cache.extend(donors(root, new)) or cache
        files = tracked(new)
        kinds = {k for k, _ in acts}
        if "activate" in {k for k, _ in plan}:  # `source .venv/bin/activate && pip install`: pip uses the venv
            acts = [("pip" if k == "pip-bare" else k, d) for k, d in acts]
            kinds = {k for k, _ in acts}
        if "npm-install" in kinds and not kinds & {"npm-ci", "rm-deps"}:
            clone_npm(new, [d.resolve().relative_to(new) for k, d in acts if k == "npm-install"], files, pool)
        if "pip" in kinds and not kinds & {"venv", "rm-deps"}:  # a command that creates the venv itself must get an empty slot
            for k, d in acts:
                if k == "pip":
                    clone_venv(new, root, d.resolve().relative_to(new), files, pool)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as e:  # never block a command because the optimisation failed
        log(f"skipped: {e}")
        sys.exit(0)
