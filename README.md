# skills

Reusable [Agent Skills](https://skills.sh/) for Claude Code, Codex, Antigravity, Cursor, and other compatible coding agents.

## Install

Using the Skills CLI:

```bash
npx skills add umarmk/skills
```

Or install a single skill globally:

```bash
npx skills add umarmk/skills@macos-agent-perf -g
```

## Available skills

### [`macos-agent-perf`](skills/macos-agent-perf/SKILL.md)

Phased macOS performance audit, recovery, and permanent guardrails for machines running parallel coding agents, containers, and unified-memory workloads (3D/Blender, local LLMs).

**How it runs:**

| Phase | Mode | What it does |
|---|---|---|
| **0 — Baseline & triage** | Read-only | Runs [`baseline.sh`](skills/macos-agent-perf/scripts/baseline.sh) to capture CPU, memory, swap, disk, inodes, I/O, power, NVMe SMART wear, container VM disks, shell latency, and `git status` median. Ranks active *bleed* ahead of cold bloat. |
| **1 — Stop the bleed** | Non-destructive | Captures volatile daemon diagnostics *before* reboot (e.g., `fseventsd` leak/spin), logs rollback state outside `/tmp`, disables unwanted container auto-starts, stops verified orphans, and prompts a reboot if a daemon still pins RAM/swap. |
| **2 — Reclaim & leash** | Safe, reversible | Fixes root causes without touching tracked repo files or live DBs: prunes build/package caches, lazy-loads slow `nvm` startup, enables repo-local `core.untrackedCache`, drops Spotlight markers, moves emulated `linux/amd64` containers to `arm64`, and leashes runaway ClickHouse/observability logs with TTLs and memory caps. |
| **3 — Deep sweep & guardrails** | Opt-in gate | Removes only explicitly approved old tagged images, dangling/test-only volumes, `clean+merged` git worktrees (keeping every dirty, unmerged, and primary checkout + branch), old simulator runtimes/installers, and duplicate browser MCPs. Installs [`agent-run`](skills/macos-agent-perf/scripts/agent-run) to meter full suites/builds with a 30-minute timeout and process-group reaper. |
| **4 — Final scorecard** | Read-only | Re-runs [`baseline.sh`](skills/macos-agent-perf/scripts/baseline.sh), prints a Start → Now scorecard, translates gains into plain terms, separates measured deltas from estimates and hardware ceilings, and gives exact rollback/manual follow-up steps. |

#### Bundled scripts

- [`scripts/baseline.sh`](skills/macos-agent-perf/scripts/baseline.sh) — Read-only, `sudo`-free macOS snapshot (`--caches` adds package cache sizes and Xcode simulator runtimes; pass repo paths to benchmark `git status` and count worktrees).
- [`scripts/agent-run`](skills/macos-agent-perf/scripts/agent-run) — Dependency-free Python 3 wrapper for heavy local commands. Auto-scales concurrent slots to Apple Silicon P-cores (`hw.perflevel0.physicalcpu`) and AC/battery state, enforces a timeout (default 30 min), and terminates the entire child process group (`SIGTERM` → `SIGKILL`) so cancelled agents never leave orphaned test workers behind.

#### Real-world example (anonymized)

Measured on a 14" MacBook Pro (M1 Max, 64 GB unified memory, 1 TB SSD) used for parallel agentic worktrees and a local Docker observability stack (zero data loss, zero tracked repo edits, zero forced worktree removals):

| Metric | Before | After | Change |
|---|---:|---:|---:|
| SSD free (`/System/Volumes/Data`) | `291 GiB` (`68%` full) | **`661 GiB` (`28%` full)** | **`+370 GiB` freed** |
| SSD files (inodes `iused`) | `12.0M` | **`6.0M`** | **`-6.0M` files (-50%)** |
| `Docker.raw` on disk (actual `du`) | `329 GiB` peak (`314 GiB` start) | **`21 GiB`** | **`15.7×` smaller** |
| Local ClickHouse store | `148 GiB` (+ sparse core) | **`62 MiB`** | **`~2,400×` smaller** |
| Docker images / volumes | `201` / `258` | **`16` / `52`** | all containers `restart=no` |
| Linked git worktrees | `133` | **`48`** (`33` unmerged, `15` dirty) | **`-85` clean+merged removed** |
| `fseventsd` memory | `77.0 GiB` footprint (`34.1 GiB` RSS) | **`19.0 MiB` RSS** | cleared on reboot (flat during flush) |
| Swap / memory pressure free | `22.8 GiB` / `56%` | **`0.00 MiB` / `96%`** | `0` swapouts |
| Idle disk I/O (`disk0`) | `67–250 MB/s` | **`0.02 MB/s`** *(post-reboot idle)* | active write bleed eliminated |
| Battery draw (idle, on battery) | `-43.9 W` | **`-5.1 W`** (`6:27` est. at `93%`) | **`8.6×` lower** · SSD `6%` wear, `0` errors |
| Interactive `zsh` startup | `548 ms` clean (`~1.4 s` busy) | **`11.5 ms`** | **`47.6×` faster** (vs. clean) |
| `git status` (4 active repos) | `110–310 ms` | **`20–31 ms`** | **`~4–10×` faster** |

## License

[MIT](LICENSE)
