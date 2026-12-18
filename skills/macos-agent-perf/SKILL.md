---
name: macos-agent-perf
description: Audit, recover, and harden macOS performance for parallel agentic development with before/after scorecards. Use when a Mac feels slow, drains battery or swaps, fills disk with Docker, caches, or git worktrees, or needs concurrency and cleanup guardrails for parallel agents.
---

# macOS Agentic Performance Optimization

Phased workflow for recovering a bogged-down Mac and keeping it fast under parallel coding agents, containers, and unified-memory workloads (3D/Blender, local LLMs). Follow phases in order; skip only the branches absent in the **baseline**.

## Operating rules

- **Measure before, verify live after.** Capture a **baseline** with [baseline.sh](scripts/baseline.sh) before mutating anything and re-run identical checks after each phase. Separate measured deltas from estimates and untouched hardware ceilings.
- **Bleed before bloat, stop before delete.** Halt active CPU, disk-write, swap, and battery **bleed** non-destructively before reclaiming cold disk or removing files.
- **Stage the rollback log outside `/tmp`.** macOS clears `/tmp` on reboot. Save every snapshot, backup, container restart policy, and removal log under `~/.cache/macos-agent-perf/<YYYYMMDD-HHMMSS>/` (or an explicit persistent scratch directory).
- **Hold a gate before destructive or stateful changes.** Present exact counts, byte sizes, and preserved exclusions before deleting images, volumes, worktrees, simulator runtimes, installers, or disabling MCPs/plugins.
- **Preserve user state and tracked repo files.** Keep dirty/unmerged git worktrees, live databases, and tracked Compose files intact; place personal caps in local overrides excluded via `.git/info/exclude`.
- **Redact before reporting.** Replace tokens, emails, env secrets, and private repo contents with `<REDACTED>`.

## Phase 0: Baseline and triage (read-only)

1. Create the persistent **rollback log** directory.
2. Run [baseline.sh](scripts/baseline.sh) (`bash scripts/baseline.sh [active_repo_paths ...]`) and tee output to the rollback directory. Add `--caches` on a second pass when disk I/O is calm (`< 20 MB/s`) to avoid thrashing a bleeding SSD with huge directory walks.
3. Inspect active **bleed** first:
   - **Battery:** If draining hard at low charge, tell the user to plug in immediately before running anything heavy.
   - **Write amplification:** If `disk0` exceeds `20 MB/s` while idle, re-stat the container VM disk (`du -sh`) 2–5 minutes later to quantify growth rate (GB/min).
   - **Runaway processes & daemons:** Flag leaking daemons (`fseventsd`, `mds_stores`, `kernel_task`, `backupd`), crash-looping containers, orphaned test/DB/browser-MCP trees (check `ppid` and `etime`), and high swap or low memory-pressure free %.
   - **Emulation check (Apple Silicon):** Check container image architectures even when host Rosetta (`oahd`) is idle — a Linux VM can silently emulate `linux/amd64` images.
   - **Background OS work:** Separate transient macOS update downloads (`softwareupdated`, `mobileassetd`), Time Machine, or fresh-upgrade Spotlight/Photos indexing from persistent bloat.
4. Inspect overlapping heavy MCPs across active agent configs (paths in [agent-guardrails.md](references/agent-guardrails.md)) and review the NVMe SMART section from the baseline (`smartctl` runs automatically without `sudo` when installed).
5. Present a **ranked bottleneck table** (active **bleed** first, then cold bloat) with live evidence, estimated impact, and whether each item requires a reboot or a **gate**. Stop and wait for approval to proceed (unless the user already authorized Phase 1 up front).

**Done when:** The baseline is saved on disk, every active bleed and major disk/latency hog is ranked with live evidence, any low-battery hazard is flagged, and the user has approved the next phase.

## Phase 1: Stop the bleed (non-destructive)

Execute zero deletions in this phase.

1. **Capture volatile daemon evidence first.** When a system daemon (`fseventsd`, `mds_stores`) holds high memory or CPU, read [daemons-and-spotlight.md](references/daemons-and-spotlight.md) and capture samples *before* stopping workloads or rebooting — rebooting destroys the evidence.
2. **Halt runaway containers.** Read [docker-and-volumes.md](references/docker-and-volumes.md) if containers are running or crashing. Record every running container (name, ID, image, platform, `RestartPolicy`) plus stopped containers carrying `always` or `unless-stopped` to the **rollback log**. Switch unwanted auto-starters to `--restart=no`, gracefully stop them, and quit the container runtime cleanly so it can trim the VM disk.
3. **Stop verified orphans.** Inspect parent chains and elapsed time before signaling. Verify zero active queries (e.g., `pg_stat_activity`) before stopping ephemeral test databases with `pg_ctl -m fast stop`. Confirm a parent app is closed before signaling stray crashpad or bridge helpers. Use `SIGINT`/`SIGTERM` (never `kill -9` on databases or VM disks unless hung past grace).
4. **Re-measure** CPU idle, load, `disk0` I/O, power draw, and VM disk size, then report the Phase 1 before → after delta.
5. **Reboot checkpoint.** When a system daemon retains a large in-memory footprint/RSS or swap stays pinned after stopping workloads, ask the user to save open work (noting `/tmp` clears on reboot, including ephemeral test DB directories), reboot, wait 5–10 minutes idle with containers closed, and reply. Re-run [baseline.sh](scripts/baseline.sh) once back.

**Done when:** Active CPU, disk-write, and battery bleed are verified flat, the rollback log records every stopped service and original restart policy, zero files were deleted, and any required reboot has been re-baselined.

## Phase 2: Reclaim and leash (safe, reversible)

Load only the references matching bottlenecks found in Phase 0. Back up every edited dotfile or runtime config to the **rollback log** first. Run branches with disjoint targets in parallel when the harness supports subagents; verify each branch live on completion.

- **Containers, VM tuning, emulated images, or runaway logs** → [docker-and-volumes.md](references/docker-and-volumes.md) (safe build-cache/dangling-image prune, log **leash** with TTL + rotation + memory caps, `linux/arm64` migration, runtime settings). Return the container runtime to its desired idle state afterward.
- **Slow shell startup, accidental `~/node_modules`, package caches, or slow `git status`** → [shell-and-caches.md](references/shell-and-caches.md). Re-check `fseventsd` RSS after pruning large caches.
- **Spotlight exclusions** → [daemons-and-spotlight.md](references/daemons-and-spotlight.md).
- **Linked git worktrees** → [worktrees-and-git.md](references/worktrees-and-git.md) (inventory and classify only; remove nothing yet).
- **Cold-disk candidates** → Inventory old simulator runtimes (`xcrun simctl runtime list`), old installers (`.dmg`/`.pkg` in `~/Downloads`), and stale local model files without deleting them.

**Done when:** Every applied branch passes its live verification (row-count + HTTP parity across restart for any pruned database, direct tool resolution for shell edits, flat `fseventsd` RSS after cache prunes), backups are saved, and Phase 3 candidates are queued with exact counts and sizes.

## Phase 3: Gated deep sweep and guardrails

Present every candidate as a numbered, opt-in list showing exact count, size, and what stays preserved. Wait for the user's **gate** and execute only approved items.

- **Container deep sweep** (old tagged images, anonymous dangling volumes, verified test-only volumes, sparse core dumps, unused foreign-arch sub-manifests) → [docker-and-volumes.md](references/docker-and-volumes.md).
- **Clean, merged git worktrees** (strictly `clean+merged`; keep all `dirty`, `clean+unmerged`, primary checkouts, and branches) → [worktrees-and-git.md](references/worktrees-and-git.md).
- **Simulator runtimes, old installers, and stale local weights** — delete only approved older items; preserve the newest runtime per platform, recent installers, and active model directories.
- **Overlapping MCPs & parallel-agent guardrails** (deduplicate overlapping browser/heavy MCPs; install [agent-run](scripts/agent-run), tune core-aware AC/battery defaults, verify with an isolated smoke test, and add the one-line rule to every active agent harness) → [agent-guardrails.md](references/agent-guardrails.md).

**Done when:** Every approved removal is logged (timestamp, path/ID, pre-check), preserved exclusions are verified intact, `agent-run --status` passes (if installed), and no runaway process remains.

## Phase 4: Final scorecard and plain-terms report

Re-run [baseline.sh](scripts/baseline.sh) (`bash scripts/baseline.sh [active_repo_paths ...]`). If `fseventsd` is briefly high on CPU right after deleting millions of files, confirm its **RSS stays flat** and note the transient flush instead of mistaking it for a leak.

Deliver four sections:

1. **Start → Now scorecard** (omit rows that were never applicable; every value must come from a live command in this session):

| Metric | Start | Now | Change |
|---|---:|---:|---:|
| SSD free (`/System/Volumes/Data`) | | | |
| SSD files (inodes `iused`) | | | |
| Container VM disk (actual `du`) | | | |
| Images / volumes | | | |
| Linked git worktrees | | | |
| Top leaking daemon RSS (and footprint if captured) | | | |
| Swap / memory pressure free % | | | |
| CPU idle / load avg (1m) | | | |
| Idle disk I/O (`disk0`) | | | |
| Interactive shell startup (median) | | | |
| `git status` median (active repos) | | | |
| Battery / power & NVMe SMART wear | | | |

2. **Plain-terms impact** — map the deltas directly to the user's workload (terminals & Git, parallel subagents, local test suites, containers, unified-memory apps like 3D/Blender or local LLMs, battery/fans/disk).
3. **Honest ceiling and caveats** — distinguish measured gains from estimates (e.g., an unbenchmarked full test suite), state what remains bound by the healthy hardware ceiling (cloud API token speed, single uncontested GPU render or build), and list preserved ambiguous items plus one-time manual actions (such as Spotlight Search Privacy UI or checking daemon versions after an upcoming macOS upgrade).
4. **On-demand commands and rollback pointer** — exact start/stop commands for any leashed stack and the path to the persistent **rollback log** directory.

**Done when:** Every number in the scorecard traces to live session output, measured and estimated gains are separated, and the user has exact rollback and manual follow-up instructions.
