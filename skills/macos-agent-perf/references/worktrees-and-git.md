# Git Worktrees Inventory and Removal

Use in Phase 2 to inventory linked worktrees (read-only) and in Phase 3 to remove *only* user-approved `clean+merged` worktrees.

## Inventory (Phase 2, read-only)

1. Collect every primary git repository under the user's discovered code roots, and check any agent worktree directories present on the host (`~/.codex/worktrees`, `~/.claude/worktrees`, `~/.cursor/worktrees`, `~/.t3/worktrees`, `~/.local/share/opencode/worktree`, `~/.windsurf/worktrees`, and in-repo `.worktrees`) to catch repos whose primary checkout lives elsewhere.
2. Run `git -C "$REPO" worktree list --porcelain`. The **first** entry is the primary checkout — always exclude it from removal.
3. Run `git -C "$REPO" worktree prune --dry-run` to spot stale registrations whose directory is already gone (pruning those missing registrations is safe).
4. Classify every remaining linked worktree into one bucket:
   - **`locked`**: has a `locked` line in porcelain output. Always preserve.
   - **`dirty`**: `git -C "$WT" status --porcelain` is non-empty (includes untracked files). Always preserve.
   - **`clean+merged`**: clean status, and `git -C "$REPO" merge-base --is-ancestor "$HEAD_SHA" "$DEFAULT_REF"` exits `0` (where `$DEFAULT_REF` is the repo's default branch — inspect `git symbolic-ref --short refs/remotes/origin/HEAD` first, falling back to `main`/`master`). **Phase 3 candidate.**
   - **`clean+unmerged`**: clean status, not an ancestor of `$DEFAULT_REF`. Always preserve — squash-merged branches appear unmerged to `is-ancestor`, so preserve them instead of guessing.
5. Check whether *preserved* worktrees carry large duplicated build artifacts (`node_modules`, `.venv`, `target/`, `.next/`, `dist/`, `.turbo/`). Note any big totals for the user — removing those artifacts is strictly optional/gated; using hardlinked/clonefile stores (`pnpm`, `uv`) or shared build caches (`sccache`, `CARGO_TARGET_DIR`) prevents future duplication.
6. Write the full inventory (repo, worktree path, branch, `HEAD` SHA, commit date, bucket) to `$LOG/worktrees-inventory.txt`, and present totals per bucket and per repo at the Phase 3 gate.

## Safe removal (Phase 3, gated)

Before removing each `clean+merged` candidate, run **both** checks:

1. **Active `cwd` snapshot (`lsof -d cwd -Fn`):** Parse every live `n<path>` entry. Skip any candidate that equals, sits inside, or contains an active process's `cwd`. **Exempt exact `/` and `$HOME`** as generic ancestors (every user process shares them); honor every more-specific ancestor or exact match.
2. **Primary-config protection:** Protect the *live primary checkout's* untracked local overrides (such as `compose.override.yaml` or `.env`). Tracked copies of the same directory inside a verified `clean+merged` linked worktree are safe to remove with that worktree.

Remove without `--force` and leave every git branch intact:

```bash
git -C "$REPO" worktree remove "$WT"
```

If Git refuses for any reason (e.g., submodules or newly written files), log it as `SKIPPED` with the reason and continue — escalate to `--force` only under a separate gate. Remove leftover empty wrapper directories only with `rmdir` (so non-empty folders stay untouched).

Append one line per worktree — both `REMOVED` and `PRESERVED`/`SKIPPED` — with timestamp, primary repo, path, branch, SHA, commit date, and bucket to `$LOG/worktrees-removed.txt`. Finish by re-running the classification and verifying the exact `dirty` and `clean+unmerged` counts match the Phase 2 inventory.
