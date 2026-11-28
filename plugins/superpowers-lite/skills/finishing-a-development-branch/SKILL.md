---
name: finishing-a-development-branch
description: Use when implementation on a branch or worktree is done and the tests should pass, and the work needs to be integrated: merged, pushed as a PR, kept, or discarded. Triggers on "I'm done", "wrap this up", "ship this branch", "clean up the worktree".
---

# Finishing a development branch

Verify tests → detect environment → present options → execute → clean up. Integration is the user's decision: present the menu and wait.

## 1. Verify

Run the project's full test suite, fresh, on the tree you're about to integrate. If anything fails, report the failures and stop; no menu until it's green. An earlier green run proves nothing about this tree.

## 2. Detect environment

Capture before changing directory (cleanup needs it):

```bash
GIT_DIR=$(cd "$(git rev-parse --git-dir)" && pwd -P)
GIT_COMMON=$(cd "$(git rev-parse --git-common-dir)" && pwd -P)
WORKTREE_PATH=$(git rev-parse --show-toplevel)
```

| State | Menu | Cleanup |
|---|---|---|
| `GIT_DIR == GIT_COMMON` (normal repo) | 3 options | none |
| `GIT_DIR != GIT_COMMON`, named branch (worktree) | 3 options | see step 5 |
| `GIT_DIR != GIT_COMMON`, detached HEAD | PR or keep only | leave in place; the host owns it |

## 3. Confirm the base branch

The base is what the work forked from. If it isn't clear from the plan, conversation, or upstream, ask: "This split from `<guess>`; correct?" Merging into the wrong base is expensive to undo.

## 4. Present options and wait

```
Implementation complete. What would you like to do?

1. Merge back to <base-branch> locally
2. Push and create a Pull Request
3. Keep the branch as-is (I'll handle it later)
```

Detached HEAD: only "push as a new branch and open a PR" and "keep as-is". Never offer discard unprompted.

**1. Merge locally.** From the main repo root: `git checkout <base> && git pull && git merge <branch>`, then run the tests on the merged result. If they fail, stop and leave the branch and worktree in place (nothing is pushed, so it's recoverable). When green: clean up the worktree (step 5), then `git branch -d <branch>`. If the repo blocks direct commits to the base branch, use option 2 instead.

**2. Push and PR.** `git push -u origin <branch>` (detached HEAD: `git push origin HEAD:refs/heads/<new-branch>`), open the PR against the base with the forge CLI following the repo's PR conventions, and report the URL. Keep the worktree: PR feedback gets fixed there.

**3. Keep.** Report the branch name and worktree path.

**Discard** only when the user explicitly asks. Show the branch, commit list, and worktree path, and require the exact word `discard`. "Yeah, get rid of it" doesn't count. Then clean up (step 5) and `git branch -D <branch>`.

## 5. Clean up the worktree

Applies to option 1 and confirmed discards only. Options 2 and 3 keep the worktree. Run from the main repo root, not from inside the worktree.

- Normal repo: nothing to do.
- Worktree created by this session or its worktree tooling (including `.claude/worktrees/`): use `ExitWorktree` with `remove` when available, else `git worktree remove "$WORKTREE_PATH"` then `git worktree prune`.
- Any other worktree: the host owns it; leave it.

If removal is refused for modified or untracked files, never `--force` on your own: those files exist nowhere else. Show `git -C "$WORKTREE_PATH" status --porcelain -uall` and ask: commit them to the branch, move them into the main repo, or delete them (unrecoverable).

## Rationalizations

| Excuse | Reality |
|---|---|
| "They obviously want it merged" | Present the menu and wait. |
| "The PR is up, so the worktree is clutter" | It stays until the work lands. |
| "That other worktree looks stale" | Clean up only worktrees you own. |
| "The merged result failing is probably flaky" | A failure stops everything; investigate with the branch intact. |
| "The base is obviously main" | Confirm. |
| "Push was rejected; force-push will fix it" | The remote moved. Investigate; force-push only if the user asks. |
