---
name: disk-prune
description: Reclaim disk by pruning Docker stacks, images, volumes and build cache, and stale `.claude/worktrees`, with a histogram of free space while it deletes. Use when the disk is full or low, or the user asks to prune Docker or clean up old worktrees.
---

# Disk prune

Survey read-only, let the user pick, then delete in parallel while charting free space. Scripts sit in `scripts/` beside this file; run each with `bash`. Pick a scratch dir `$D` for outputs.

## 1. Survey (~30s)

Run `bash scripts/survey.sh $D` in the foreground, then `bash scripts/disk-chart.sh plan $D` and show its histogram. Worktrees are found under `$REPOS_ROOT` (default `~/repos`); rows land in `$D/worktrees.tsv`, stopped stacks in `$D/stopped.tsv`.

Tiers (branches are always kept, so committed work survives every tier):
- **A**: PR merged or closed, no tracked edits.
- **B**: no PR, no tracked edits, last commit ≥7 days (`MIN_AGE_DAYS`). `local_only_commits` > 0 means work lives only in the branch: say so.
- **`*` suffix**: has untracked files that removal deletes. List them with `git -C <path> status --porcelain`.
- **KEEP**: open PR, tracked edits, recent, locked by a live agent session, running stack, detached HEAD no ref contains, or a git/gh call failed. Never offer these.

Removal also deletes ignored files (`node_modules`, `.venv`, `.env`), which matters only for `*` and B rows with local config.

## 2. Ask

One multi-select question (the ask-user tool if the agent has one, else a numbered list): stopped stacks, unused images, unused volumes, build cache, tier A, tier B, include `*` rows. Show GB per option from the plan chart. Unused volumes means the orphaned named volumes in `$D/unused_volumes.txt` (chosen stacks' own volumes go with the stack): show that list in the option.

## 3. Apply, charting free space

1. Start `bash scripts/disk-chart.sh record $D/free.log` in the background.
2. Docker, in the background (image prune alone can exceed 10 min on Docker Desktop): `bash scripts/prune-docker.sh [--images] [--volumes $D/unused_volumes.txt] [--build-cache] <stopped project names…>`, flags for the chosen options only. It re-checks each stack and skips any that came back up.
3. Worktrees, concurrently: `awk -F'\t' '<tier filter> {print $4}' $D/worktrees.tsv | bash scripts/prune-worktrees.sh [--untracked-ok]`. Returns in seconds: dirs are renamed into a gitignored trash and deleted by a detached job. It re-checks locks and edits and prints every SKIP.

## 4. Report

Once Docker finishes and free space stops rising, `touch $D/free.log.stop`, run `bash scripts/disk-chart.sh report $D/free.log`, and show the histogram with every SKIP and why. Docker Desktop returns freed space to macOS gradually, so the chart can trail Docker's "reclaimed" totals; `report` works mid-run too.
