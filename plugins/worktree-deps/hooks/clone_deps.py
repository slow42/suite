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
from pathlib import Path

ALLOW_CI = "WORKTREE_DEPS_ALLOW_CI"
NPM_LOCKS = ("package-lock.json", "npm-shrinkwrap.json")
PY_SPEC = re.compile(
    r"(^|/)(requirements[^/]*\.(txt|in)|constraints[^/]*\.txt|pyproject\.toml|setup\.py|setup\.cfg|uv\.lock|poetry\.lock|Pipfile\.lock|pdm\.lock|\.python-version)$"
    r"|(^|/)requirements/[^/]+\.(txt|in)$"
)
VENV_NAMES = (".venv", "venv")
DEP_DIRS = {"node_modules", ".venv", "venv"}
STATE = "worktree-deps-clones"  # in the worktree's git dir, out of reach of tracked content
ENV_ASSIGN = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")
QUIET_CI_FLAGS = {"--no-audit", "--no-fund", "--silent", "--quiet", "-s", "-q", "--prefer-offline", "--no-progress"}
NODE_VERSION_FILES = (".nvmrc", ".node-version")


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

def steps(cmd: str, cwd: Path) -> list[tuple[str, Path, dict]] | None:
    """Split a shell command into (kind, dir, env) steps, following `cd`. kind is npm-ci, npm-ci-args, npm-install,
    pip, venv, cd or other. None when the command can't be tokenised, in which case the hook does nothing."""
    # Newlines separate commands (inside quotes the ';' stays literal text); redirections are not arguments.
    cmd = cmd.replace("\\\n", " ").replace("\n", " ; ")
    cmd = re.sub(r"\d*>&\d*-?|&>>?\s*[^\s;&|()]+|\d*(?:>>?|<)\s*[^\s;&|()]+", " ", cmd)
    try:
        lex = shlex.shlex(cmd, posix=True, punctuation_chars=";&|()")
        lex.whitespace_split = True
        tokens = list(lex)
    except ValueError:
        return None
    out, cur, here = [], [], cwd
    for tok in tokens + [";"]:
        if tok and set(tok) <= set(";&|()"):
            if cur:
                kind, here, env = classify(cur, here)
                out.append((kind, here, env))
            cur = []
        else:
            cur.append(tok)
    return out


def classify(argv: list[str], here: Path) -> tuple[str, Path, dict]:
    env = {}
    while argv and ENV_ASSIGN.match(argv[0]):
        k, v = argv[0].split("=", 1)
        env[k], argv = v, argv[1:]
    if not argv:
        return "other", here, env
    prog, rest = Path(argv[0]).name, argv[1:]
    if prog == "cd":
        p = Path(os.path.expanduser(rest[0])) if rest else Path.home()
        return "cd", (p if p.is_absolute() else here / p), env
    if prog == "npm" and rest:
        sub = next((a for a in rest if not a.startswith("-")), "")
        if sub in ("ci", "clean-install"):
            extra = [a for a in rest if a not in (sub,) and a not in QUIET_CI_FLAGS and not a.startswith("--loglevel")]
            return ("npm-ci" if not extra else "npm-ci-args"), here, env
        if sub in ("install", "i", "add"):
            return "npm-install", here, env
    if prog in ("pip", "pip3") and "install" in rest:
        return "pip", here, env
    if prog == "virtualenv":
        return "venv", here, env
    if prog == "uv" and rest:
        if rest[0] == "venv":
            return "venv", here, env
        if rest[0] in ("sync",) or rest[:2] == ["pip", "install"]:
            return "pip", here, env
    if re.fullmatch(r"python3?(\.\d+)?", prog) and "-m" in rest:
        mod = rest[rest.index("-m") + 1:rest.index("-m") + 2]
        if mod == ["venv"]:
            return "venv", here, env
        if mod == ["pip"] and "install" in rest:
            return "pip", here, env
    return "other", here, env


# ---- worktrees and donors --------------------------------------------------------------------------------------------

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
    listing = git(["worktree", "list", "--porcelain", "-z"], root) or ""
    registered = {Path(x[9:]).resolve() for x in listing.split("\0") if x.startswith("worktree ")}
    return (top_p, root) if top_p in registered else None


def donors(root: Path, new: Path) -> list[tuple[Path, list[str]]]:
    """Main checkout first, then registered sibling worktrees newest first, with their tracked files; never one that
    commits dependency dirs."""
    listing = git(["worktree", "list", "--porcelain", "-z"], root) or ""
    paths = [Path(x[9:]) for x in listing.split("\0") if x.startswith("worktree ")]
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
    """Newest mtime of the spec files, plus their patches/ and requirements/ dirs, where deleting a file (a removed
    patch) bumps the dir. Other dirs change mtime for unrelated reasons, so they are left out."""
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
    probe = next((p for p in src_dir.rglob("*") if p.is_file() and not p.is_symlink()), None) if src_dir.is_dir() else None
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
    if not cow_supported(src, dst.parent):
        return False
    stage = Path(tempfile.mkdtemp(dir=dst.parent, prefix=".wtdeps-"))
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
    relevant = [f for f in files if "node_modules/" not in f and (f.rsplit("/", 1)[-1] in names or "/patches/" in "/" + f)]
    locks = [f for f in relevant if f.rsplit("/", 1)[-1] in NPM_LOCKS]
    lock_dirs = {_dir(f) for f in locks}
    for lock in locks:
        lock_dir = _dir(lock)
        pre = f"{lock_dir}/" if lock_dir else ""
        nested = [f"{d}/" for d in lock_dirs if d != lock_dir and d.startswith(pre)]
        spec = sorted(f for f in relevant if f.startswith(pre) and not any(f.startswith(n) for n in nested)
                      and (f == lock or f.rsplit("/", 1)[-1] not in NPM_LOCKS))
        # .nvmrc / .node-version in an ancestor directory also decide which Node the install was built for.
        spec += sorted(f for f in relevant if f.rsplit("/", 1)[-1] in NODE_VERSION_FILES and f not in spec
                       and (not _dir(f) or pre.startswith(_dir(f) + "/")))
        spec.sort()
        targets = sorted({f"{_dir(f)}/node_modules" if _dir(f) else "node_modules"
                          for f in spec if f.rsplit("/", 1)[-1] == "package.json"})
        yield lock, lock_dir, spec, targets


def npm_spec_of(files: list[str], lock: str) -> list[str]:
    return next((g[2] for g in npm_groups(files) if g[0] == lock), [])


def clone_npm(new: Path, root: Path, files: list[str], pool) -> list[tuple[str, int]]:
    cloned = []
    for lock, lock_dir, spec, targets in npm_groups(files):
        missing = [t for t in targets if not os.path.lexists(new / t)]
        if not missing:
            continue
        for d, d_files in pool():
            base = d / lock_dir if lock_dir else d
            # Cheap lockfile check first; then the donor's own spec set must be exactly ours (an extra patch there
            # means a differently patched install).
            if not same_bytes(d, new, [lock]) or sorted(npm_spec_of(d_files, lock)) != spec or not same_bytes(d, new, spec):
                continue
            hidden = base / "node_modules" / ".package-lock.json"
            # The install must postdate every spec file (a pull without reinstall, a removed patch) and match the lockfile.
            try:
                if hidden.stat().st_mtime < newest_mtime(d, spec) or not npm_tree_current(base, Path(lock).name):
                    continue
            except OSError:
                continue
            try:
                before = (hidden.read_bytes(), hidden.stat().st_mtime)
            except OSError:
                continue

            def unchanged(tmp: Path, d=d, t_rel=None) -> bool:
                # Recheck the donor after the copy: a concurrent install there would leave a mixed tree.
                try:
                    return (hidden.read_bytes(), hidden.stat().st_mtime) == before
                except OSError:
                    return False
            got = [t for t in missing if (d / t).is_dir() and clone_into(d / t, new / t, d, new, finish=unchanged)]
            if got:
                cloned += [(t, (new / t).stat().st_ino) for t in got]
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


def rewrite_venv(venv: Path, olds: set[str], final: Path) -> bool:
    """In the staged clone at venv, point scripts, .pth files and editable-install redirectors at final (the venv's
    real destination). False if any old path remains or a python shebang points outside final."""
    new_b, mask = str(final.parent).encode(), b"\0WTDEPS\0"
    alts = b"|".join(re.escape(o.encode()) for o in sorted(olds, key=len, reverse=True))
    pat = re.compile(rb"(?:" + alts + rb")(?=[/'\"\s]|$)", re.M)
    new_pat = re.compile(re.escape(new_b) + rb"(?=[/'\"\s]|$)", re.M)
    files = [venv / "pyvenv.cfg", *(venv / "bin").iterdir()]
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
        first = data.split(b"\n", 1)[0]
        if f.parent.name == "bin" and first.startswith(b"#!/") and b"python" in first and not first.startswith(b"#!" + str(final).encode() + b"/"):
            return False
    return True


def clone_venv(new: Path, files: list[str], pool) -> bool:
    spec = sorted(f for f in files if PY_SPEC.search(f) and "node_modules/" not in f)
    if not spec or any(os.path.lexists(new / n) for n in VENV_NAMES):
        return False
    for d, d_files in pool():
        venv = next((d / n for n in VENV_NAMES if (d / n / "pyvenv.cfg").is_file() and not (d / n).is_symlink()), None)
        if venv is None or sorted(f for f in d_files if PY_SPEC.search(f) and "node_modules/" not in f) != spec \
                or not same_bytes(d, new, spec):
            continue
        sites = list(venv.glob("lib/python*/site-packages"))
        # Spec files edited after the last install mean the venv is stale. (Pins can't be checked: monorepos keep
        # requirement files for other images whose pins conflict with the dev venv.)
        if not sites or max(sp.stat().st_mtime for sp in sites) < newest_mtime(d, spec):
            continue
        olds = {str(d), str(d.resolve())}
        prefix = venv_prefix(venv)
        if prefix:
            olds |= {str(prefix.parent), str(prefix.parent.resolve())}
        dst = new / venv.name
        if clone_into(venv, dst, d, new, finish=lambda tmp: rewrite_venv(tmp, olds, dst)):
            log(f"cloned {venv.name} from {d}")
            return True
        log(f"skipped {venv.name} from {d}: clone or path rewrite failed")
        return False
    return False


# ---- state and main --------------------------------------------------------------------------------------------------

def state_file(new: Path) -> Path | None:
    gd = git(["rev-parse", "--absolute-git-dir"], new)
    return Path(gd.strip()) / STATE if gd else None


def recorded(new: Path) -> dict[str, int]:
    """Clones this hook made, as {target: inode}. A reinstall replaces the dir, so its inode no longer matches."""
    sf = state_file(new)
    out = {}
    if sf and sf.is_file() and not sf.is_symlink():
        for line in sf.read_text().splitlines():
            t, _, ino = line.partition("\t")
            if ino.isdigit():
                out[t] = int(ino)
    return out


def record_clones(new: Path, made: list[tuple[str, int]]) -> None:
    sf = state_file(new)
    if sf and made:
        merged = {**recorded(new), **dict(made)}
        fd, tmp = tempfile.mkstemp(dir=sf.parent, prefix=".wtdeps-")
        with os.fdopen(fd, "w") as out:
            out.write("".join(f"{t}\t{i}\n" for t, i in sorted(merged.items())))
        os.replace(tmp, sf)


def npm_ci_pointless(new: Path, d: Path) -> bool:
    """True when d's own node_modules is a clone this hook made and still matches d's own lockfile."""
    rel = d.resolve().relative_to(new)
    lock = next((n for n in NPM_LOCKS if (d / n).is_file()), None)
    target = str(rel / "node_modules") if str(rel) != "." else "node_modules"
    nm = d / "node_modules"
    try:
        same_dir = nm.is_dir() and not nm.is_symlink() and recorded(new).get(target) == nm.stat().st_ino
    except OSError:
        return False
    return bool(lock) and same_dir and npm_tree_current(d, lock)


def deny(reason: str) -> None:
    print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "deny",
                                             "permissionDecisionReason": reason}}))


def main() -> int:
    data = json.load(sys.stdin)
    cmd = (data.get("tool_input") or {}).get("command") or ""
    if not re.search(r"\b(npm|pip3?|uv|virtualenv|python3?(\.\d+)?)\b", cmd):
        return 0
    plan = steps(cmd, Path(data.get("cwd") or os.getcwd()))
    if not plan:
        return 0
    installs = [(k, d) for k, d, _ in plan if k in ("npm-ci", "npm-install", "pip", "venv")]
    seen = {}
    for kind, d in installs:
        wt = worktree_of(d)
        if wt:
            seen.setdefault(wt, set()).add(kind)
    for (new, root), kinds in seen.items():
        cache = []
        pool = lambda: cache or cache.extend(donors(root, new)) or cache
        files = tracked(new)
        if kinds & {"npm-ci", "npm-install"}:
            record_clones(new, clone_npm(new, root, files, pool))
        if kinds & {"pip"} and "venv" not in kinds:  # a command that creates the venv itself must get an empty slot
            clone_venv(new, files, pool)
    # Deny only a bare `[cd X &&] npm ci` whose own node_modules is a verified clone; anything else runs as written.
    if all(k in ("cd", "npm-ci") for k, _, _ in plan) and [k for k, _, _ in plan].count("npm-ci") == 1:
        kind, d, env = next(s for s in plan if s[0] == "npm-ci")
        wt = worktree_of(d)
        if wt and env.get(ALLOW_CI) != "1" and npm_ci_pointless(wt[0], d):
            deny(f"{d / 'node_modules'} is a copy-on-write clone of a checkout with identical package files and a current "
                 f"install, so it is ready to use. `npm ci` would delete it and reinstall several GB. Run `npm install` "
                 f"for an incremental update. If the project generates code into node_modules (e.g. `prisma generate`) or "
                 f"has native modules, rerun those steps. Run `{ALLOW_CI}=1 npm ci` to force a clean install.")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as e:  # never block a command because the optimisation failed
        log(f"skipped: {e}")
        sys.exit(0)
