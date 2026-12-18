---
name: macos-agent-perf
description: Audit, recover, and harden macOS performance for parallel agentic development with before/after scorecards. Use when a Mac feels slow, drains battery or swaps, fills disk with containers, caches, snapshots, or git worktrees, accumulates startup or LSP bloat, or needs concurrency and cleanup guardrails for parallel agents.
---

# macOS Agentic Performance Optimization

Phased workflow for recovering a slow Mac and keeping it fast under parallel coding agents, containers, and unified-memory workloads (3D/video, local LLMs, ML). Follow phases in order; skip branches absent from the user's stack and **baseline**.

## Operating rules

- **Measure before, verify live after.** Capture a **baseline** with [baseline.sh](scripts/baseline.sh) before changing anything and re-run identical checks after each phase. Separate measured deltas from estimates and untouched hardware ceilings.
- **Bleed before bloat, stop before delete.** Halt active CPU, disk-write, swap, and battery **bleed** non-destructively before reclaiming cold disk or removing files.
- **Stage the rollback log outside `/tmp` with `0700` permissions.** macOS clears `/tmp` on reboot, and backups may hold tokens or file paths. Create `LOG="$HOME/.cache/macos-agent-perf/$(date +%Y%m%d-%H%M%S)"` with `mkdir -m 0700 -p "$LOG"` and `umask 077` (or an explicit persistent `0700` scratch directory). Save every snapshot, backup, container restart policy, plist copy, and removal log there, and remind the user to delete `$LOG` once verified after reboot.
- **Hold a gate before every mutating phase.** Present exact counts, byte sizes, and preserved exclusions before deleting images, volumes, worktrees, snapshots, simulator runtimes, installers, home-directory Node files, truncating diagnostic DB logs, editing dotfiles/runtime configs, or disabling LaunchAgents/MCPs/plugins.
- **Preserve application data and tracked repository files.** Keep dirty/unmerged git worktrees (plus non-rebuildable gitignored files like `.env` or local SQLite DBs), live application databases, and tracked configs intact; place personal caps in local overrides excluded via `.git/info/exclude`.
- **Redact before reporting.** Replace tokens, emails, env secrets, and private repo contents with `<REDACTED>`.

## Phase 0: Baseline and triage (read-only)

1. Create the persistent **rollback log** directory.
2. **Detect the user's stack** from the environment (confirm briefly if unclear): shell, container runtime, languages/package managers, actual code roots (e.g., `~/Dev`, `~/Developer`, `~/Projects`, `~/Code`, `~/src`, `~/workspace`), editors and agent harnesses, and primary heavy workloads.
3. Run [baseline.sh](scripts/baseline.sh) (`bash scripts/baseline.sh [active_repo_paths ...]`) and save output to `"$LOG/baseline-before.txt"` (confirm `=== END ===` is the final line so `tee` or an unreadable directory cannot mask a truncated run). Add `--caches` on a second pass when `disk0` I/O is calm (`< 20 MB/s`).
4. Inspect active **bleed** first:
   - **Battery:** If draining hard at low charge, tell the user to plug in immediately before running anything heavy.
   - **Write amplification:** If live `disk0` rows (rows 2–3 of `iostat`, not row 1) exceed `20 MB/s` while idle, re-stat the container VM disk (`du -sh`) 2–5 minutes later to quantify growth rate (GB/min).
   - **Runaway processes & memory hogs:** Flag leaking system daemons (`fseventsd`, `mds_stores`, `kernel_task`, `backupd`, `WindowServer`), crash-looping containers, orphaned test/DB/LSP/headless-browser trees (check grouped RSS totals, `ppid`, and `etime`), pinned local LLM models, and high swap or low memory-pressure free %.
   - **Emulation check (Apple Silicon):** Inspect container image architectures even when host Rosetta (`oahd`) is idle — a Linux VM can silently emulate `linux/amd64` images.
   - **Cloud sync & transient OS work:** Flag code roots inside iCloud-synced folders (`bird`/`cloudd`/`fileproviderd`), and separate background macOS update downloads (`softwareupdated`, `mobileassetd`), Time Machine, or post-upgrade indexing from persistent bloat.
5. Review startup services (`LaunchAgents`, `brew services`), APFS local snapshots (purgeable space), NVMe SMART wear, and overlapping heavy MCPs across active agent configs.
6. Present a **ranked bottleneck table** (active **bleed** first, then cold bloat) with live evidence, estimated impact, and whether each item requires a reboot or a **gate**. Stop and wait for approval (unless the user already authorized Phase 1 up front).

**Done when:** The user's stack is identified, the baseline is saved, every active bleed and major disk/latency hog is ranked with live evidence, any low-battery hazard is flagged, and the user has approved the next phase.

## Phase 1: Stop the bleed (non-destructive)

Execute zero deletions in this phase.

1. **Capture volatile daemon evidence first.** When a system daemon holds sustained high memory or CPU, read [daemons-and-spotlight.md](references/daemons-and-spotlight.md) and capture samples *before* stopping workloads or rebooting — rebooting destroys the evidence.
2. **Halt runaway containers.** Read [docker-and-volumes.md](references/docker-and-volumes.md) when containers are running or crashing. Log every running container (name, ID, image, platform, `RestartPolicy`) plus stopped containers with `always`/`unless-stopped` to the **rollback log**. Switch unwanted auto-starters to `--restart=no`, stop them gracefully, and quit the runtime cleanly so sparse VM disks can trim.
3. **Stop verified orphans and idle memory hogs.** Read [startup-and-processes.md](references/startup-and-processes.md) for zombie LSPs, headless browsers, test/DB workers, and pinned local LLM models. Verify zero active queries before stopping ephemeral DBs cleanly; confirm a parent app is closed before signaling stray helpers. Use `SIGINT`/`SIGTERM` (reserve `kill -9` for processes hung past a grace window).
4. **Re-measure** CPU idle, load, live `disk0` I/O, power draw, and VM disk size, then report the Phase 1 before → after delta.
5. **Reboot checkpoint.** When a system daemon retains a large in-memory footprint/RSS or swap stays pinned after stopping workloads, ask the user to save open work (noting `/tmp` clears on reboot, including ephemeral DB directories), reboot, wait 5–10 minutes idle with containers closed, and reply. Re-run [baseline.sh](scripts/baseline.sh) once back.

**Done when:** Active CPU, disk-write, and battery bleed are verified flat, the rollback log records every stopped service and original restart policy, zero files were deleted, and any required reboot has been re-baselined.

## Phase 2: Reclaim and leash (gated)

List the exact Phase 2 actions you plan to run (config/dotfile edits, build/package cache prunes, home-directory removals, and any diagnostic DB log truncation) and **wait for user approval** before mutating anything. Load only the references matching the user's stack and Phase 0 findings. Back up every edited dotfile, plist, or runtime config to `"$LOG"` first. Run approved branches with disjoint targets in parallel when the harness supports subagents; verify each branch live on completion.

- **Containers, VM tuning, uncapped logs, emulation, or observability stacks** → [docker-and-volumes.md](references/docker-and-volumes.md). Return the runtime to its desired idle state afterward.
- **Startup bloat, `brew services`, LSPs, headless browsers, or local LLM runtimes** → [startup-and-processes.md](references/startup-and-processes.md).
- **Shell startup, package/build caches, or slow `git status`** → [shell-and-caches.md](references/shell-and-caches.md). Re-check `fseventsd` RSS after pruning large caches.
- **Daemons, APFS local snapshots, iCloud sync, or Spotlight exclusions** → [daemons-and-spotlight.md](references/daemons-and-spotlight.md).
- **Linked git worktrees** → [worktrees-and-git.md](references/worktrees-and-git.md) (inventory and classify only; remove nothing yet).
- **Cold-disk candidates** → Inventory old simulator runtimes, Xcode Archives/DeviceSupport, old installers (`.dmg`/`.pkg` in `~/Downloads`), stale model weights, and large agent session logs without deleting them.

**Done when:** Every applied branch passes its live check (row-count + HTTP parity across restart for any pruned database, direct tool resolution for shell edits, flat `fseventsd` RSS after bulk cache prunes), backups are saved, and Phase 3 candidates are queued with exact counts and sizes.

## Phase 3: Gated deep sweep and guardrails

Present every candidate as a numbered, opt-in list showing exact count, size, and what stays preserved. Wait for the user's **gate** and execute only approved items.

- **Container deep sweep** (old tagged images, dangling/test-only volumes, sparse core dumps, unused foreign-arch sub-manifests) → [docker-and-volumes.md](references/docker-and-volumes.md).
- **Clean, merged git worktrees** (strictly `clean+merged`; keep all `dirty`, `clean+unmerged`, primary checkouts, and branches) → [worktrees-and-git.md](references/worktrees-and-git.md).
- **Startup services & APFS local snapshots** — disable only approved LaunchAgents / `brew services` and prune only approved local snapshots (never during an active backup).
- **Cold-disk items** — delete only approved older simulator runtimes (keep newest per platform), Xcode Archives/DeviceSupport, old installers, stale model weights, or archived agent session logs.
- **Overlapping MCPs & parallel-agent guardrails** (deduplicate heavy MCPs; optionally install [agent-run](scripts/agent-run), set language-appropriate worker caps, and add the one-line rule to every active agent harness) → [agent-guardrails.md](references/agent-guardrails.md).

**Done when:** Every approved removal or disablement is logged (timestamp, path/ID, pre-check), preserved exclusions are verified intact, `agent-run --status` passes (if installed), and no runaway process remains.

## Phase 4: Final scorecard and plain-terms report

Re-run [baseline.sh](scripts/baseline.sh) (`bash scripts/baseline.sh [active_repo_paths ...]`) and confirm `=== END ===` appears. If `fseventsd` is briefly high on CPU right after deleting millions of files, confirm its **RSS stays flat** and note the transient flush.

Deliver four sections:

1. **Start → Now scorecard** (include only applicable rows and add rows for stack-specific wins such as APFS snapshots, LaunchAgents, or zombie LSPs; every value must come from a live command in this session):

| Metric | Start | Now | Change |
|---|---:|---:|---:|
| SSD free (`/System/Volumes/Data`) | | | |
| SSD files (inodes `iused`) | | | |
| Container VM disk (actual `du`) | | | |
| Images / volumes | | | |
| Linked git worktrees | | | |
| Top daemon / process-family RSS | | | |
| Swap / memory pressure free % | | | |
| CPU idle / load avg (1m) | | | |
| Live idle disk I/O (`disk0`) | | | |
| Interactive shell startup (median) | | | |
| `git status` median (active repos) | | | |
| Battery / power & NVMe SMART wear | | | |

2. **Plain-terms impact** — map deltas directly to the user's workload (terminals & Git, parallel subagents, local test suites, containers, unified-memory apps, battery/fans/disk).
3. **Honest ceiling and caveats** — distinguish measured gains from estimates, state what remains bound by the healthy hardware ceiling (cloud API token speed, single uncontested GPU render or build), and list preserved ambiguous items plus one-time manual actions (such as Spotlight Search Privacy UI or Login Items settings).
4. **On-demand commands and rollback pointer** — exact start/stop commands for any leashed stack, the path to `"$LOG"`, and a reminder to delete `"$LOG"` once everything looks good (it may contain backed-up dotfiles/MCP configs with tokens).

**Done when:** Every number in the scorecard traces to live session output, measured and estimated gains are separated, and the user has exact rollback and manual follow-up instructions.
