---
name: disk-prune
description: Reclaim disk by pruning Docker stacks, images, volumes and build cache, stale `.claude/worktrees`, and the deps (node_modules, .venv, caches) of idle worktrees, with a histogram of free space while it deletes. Use when the disk is full or low, or the user asks to prune Docker, clean up old worktrees, or strip worktree deps.
---

# Disk prune

Survey read-only, let the user pick, then delete in parallel while charting free space. Scripts sit in `scripts/` beside this file; run each with `bash`. Pick a scratch dir `$D` for outputs.

## 1. Survey (~1 min)

If free space is ~0 the survey cannot write its files, so first free some with steps that need no temp files, after the user agrees: delete leftover trash (`ls -d <repo>/.claude/worktrees/.trash-* | bash scripts/prune-trash.sh`), then `bash scripts/prune-docker.sh --build-cache --images`. Then survey as usual.

Run `bash scripts/survey.sh $D` with a 600000 ms tool timeout or in the background (it can outlast a default timeout), then `bash scripts/disk-chart.sh plan $D` and show its histogram. Worktrees are found under `$REPOS_ROOT` (default `~/repos`); rows land in `$D/worktrees.tsv`, stopped stacks in `$D/stopped.tsv`, their volumes (labelled or mounted, anonymous included) and sizes in `$D/stack_volumes.tsv` (project, status, volume, size; `-` none, `?` unknown).

Tiers (branches are always kept, so committed work survives every tier):
- **A**: no tracked edits, and either the PR is merged or closed and HEAD is its head commit or behind it (a reused branch name with newer commits counts as no PR), or there is no PR and HEAD is already on another branch (`pr` column `on:<ref>`, typically a finished subagent worktree) and the worktree is a day old.
- **U** (`pr` column `unstarted`): nothing was committed here: the branch never moved since it was created (also from a non-base parent), or HEAD is already on a base branch (main, master, develop or a remote's default) or checked out on one. It may have just been set up, or hold only ignored local files (`.env`, sqlite) that removal destroys.
- **B**: no PR, no tracked edits, last commit ≥7 days (`MIN_AGE_DAYS`) and the worktree is a day old (unknown creation time, `born_d` 0, is never B). `local_only_commits` > 0 means work lives only in the branch: say so. `pr-head-unfetched` means a merged PR of this branch has a head commit not present locally, so it cannot count as A; `git fetch` and re-survey to check.
- **`*` suffix**: has untracked files that removal deletes. List them with `git -C <path> status --porcelain --untracked-files=normal`.
- **KEEP**: open PR, tracked edits, recent, in use, detached HEAD no ref contains, a nested worktree inside, initialized submodules (their commits would be lost), a bisect, rebase, merge, cherry-pick or revert in progress, or a git/gh call failed. Never offer these.
- **In use** (`$D/inuse.txt`, from `scripts/inuse.sh`): a process has its cwd inside, git has it locked, any compose stack's config or any container's bind mount (running or stopped) is inside it, or a non-deps file changed in the last `RECENT_MIN` minutes (default 360). Every apply script re-checks this. To remove a worktree held by a stack, remove that stack first, then re-run the survey. Removing containers lifts this protection even when volumes are kept, so warn that data bind-mounted inside the worktree becomes deletable. With Docker not running these references are invisible: start it first if stacks must be protected. The summary lists locks whose recorded pid is gone as `stale lock`; they stay KEEP until the user runs the printed unlock command.

Only direct children of a main checkout's `.claude/worktrees` are listed; nested or slash-named ones are printed as "not offered" for the user to handle by hand.

Leftover trash: `$D/trash.tsv` (path, MB) lists `.trash-*` dirs an earlier background delete did not finish (killed, or root-owned files from bind mounts), with errors from `${XDG_STATE_HOME:-~/.local/state}/disk-prune/trash.log`.

Deps: `$D/deps.tsv` lists gitignored `node_modules`, `.venv`, `venv`, `.mypy_cache`, `.pytest_cache`, `.ruff_cache`, `.next` and `.turbo` dirs in every idle worktree, KEEP rows included (worktree, dir, MB). Stripping them keeps code, commits and untracked files; the user reinstalls deps before working there again. Deps are usually most of a worktree's size.

Every removal, in every tier, also deletes the worktree's ignored files (`.env.local`, sqlite databases, bind-mounted data dirs, `node_modules`), which git cannot restore: say so when offering tiers.

## 2. Ask

Ask with the ask-user tool if the agent has one, else numbered lists. That tool takes at most 4 options per question and 4 questions per call, so send these three multi-select questions together, leaving out options with nothing to delete (if a question is left with one option, add "none"):

1. **Docker**: unused images, unused volumes, build cache, anonymous volumes.
2. **Worktrees**: tier A, tier B, include `*` rows.
3. **Other**: tier U (`unstarted`, never part of tier A: list their paths and say they may hold only ignored local files), strip deps in idle worktrees, delete leftover trash (`$D/trash.tsv` non-empty).

Show GB per option from the plan chart. Unused volumes means the orphaned volumes in `$D/unused_volumes.tsv` (name, compose project or `-`, size; listed stacks' volumes are excluded). The option covers only rows with project `-`: show that list in it. Anonymous volumes (`$D/anon_volumes.tsv`, same columns) are never part of it: they are a separate option showing count and total size, and may hold a removed stack's database.

Ask about project-labelled unused volumes separately, per project, naming volumes and sizes: they are usually a removed stack's databases.

Then ask about each stopped stack separately (one question each, up to 4 per call), naming its volumes and sizes from `$D/stack_volumes.tsv`, with three choices: leave it; remove containers but keep volumes; remove containers **and permanently delete its volumes** (databases included, plus anonymous volumes). Say in each question that if unused images is also picked, this stack's images are deleted too (its containers are removed first). Never infer volume deletion from a general yes; if a stack's volumes are `?`, do not offer deletion. Kept volumes show up as orphaned in the next survey (anonymous ones under anonymous volumes). A listed volume declared `external` survives `down -v`.

## 3. Apply, charting free space

1. Start `bash scripts/disk-chart.sh record $D/free.log` in the background.
2. Docker, if any Docker option or stack removal was chosen. If any volumes were approved, write their names, one per line, to `$D/approved_volumes.txt` (only if the unused-volumes option was chosen, all unlabelled ones: `awk -F'\t' '$2=="-"{print $1}' $D/unused_volumes.tsv`; for each project whose volumes were approved: `awk -F'\t' '$2=="<project>"{print $1}' $D/unused_volumes.tsv`; and, only if anonymous volumes were chosen, `cut -f1 $D/anon_volumes.tsv`). Run in the background (image prune alone can exceed 10 min on Docker Desktop): `bash scripts/prune-docker.sh [--images] [--volumes $D/approved_volumes.txt] [--build-cache] [--with-volumes <project>]… [<project>…]`, flags for the chosen options only: `--with-volumes` only for stacks whose volume deletion the user chose, bare names for keep-volumes. It re-checks each stack and skips any that came back up.
3. Worktrees, if any tier was chosen, as two calls run one after the other (never concurrently) because `--untracked-ok` applies to every path it is given. Clean rows: `awk -F'\t' '<tier filter> && $1!~/\*$/ {print $4}' $D/worktrees.tsv | bash scripts/prune-worktrees.sh`. Then, only if `*` rows were chosen: `awk -F'\t' '<tier filter> && $1~/\*$/ {print $4}' $D/worktrees.tsv | bash scripts/prune-worktrees.sh --untracked-ok`. `<tier filter>` matches only the chosen tiers, parenthesized: for A and U, `($1~/^A/||$1~/^U/)`. Each returns in seconds: dirs are renamed into a gitignored trash and deleted by a detached job. It re-checks use and edits and prints every SKIP.
   Run steps 3 and 4 in the background or with a long tool timeout (e.g. 600000 ms): each item's delete starts as soon as it is moved, so a killed run keeps what it did and can be re-run.

4. Deps, if chosen, after step 3: `cut -f2 $D/deps.tsv | bash scripts/strip-deps.sh`. Same trash mechanism; dirs of worktrees removed in step 3 are ignored.

5. Leftover trash, if chosen: `cut -f1 $D/trash.tsv | bash scripts/prune-trash.sh`. It runs in the foreground and prints what it could not delete; for permission errors give the user the `sudo rm -rf` command rather than running it.

## 4. Report

Once Docker finishes and free space stops rising, `touch $D/free.log.stop`, run `bash scripts/disk-chart.sh report $D/free.log`, and show the histogram with every SKIP and why. Docker Desktop returns freed space to macOS gradually, so the chart can trail Docker's "reclaimed" totals; `report` works mid-run too.

Then, once no background delete is still running (`pgrep -fl '[.]trash-'` prints nothing), run `bash scripts/trash-report.sh $D`. Show every leftover `.trash-*` dir and delete error it prints, and do not count their space as freed.
