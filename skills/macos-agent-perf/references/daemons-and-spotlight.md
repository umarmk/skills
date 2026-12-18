# Daemons and Spotlight

Use when Phase 0 shows a system daemon (`fseventsd`, `mds_stores`, `mds`, `backupd`) burning sustained CPU or memory, or when setting up Spotlight exclusions.

## Capture volatile evidence before rebooting

A reboot clears a leaking daemon's heap, stack, and swap. Save these outputs under the rollback directory *before* stopping workloads or rebooting (confirm with the user before using `sudo`; macOS has no GNU `timeout` by default, so bound `fs_usage` with a background sleep/kill).

```bash
PID=$(pgrep -x fseventsd)
sw_vers > "$LOG/daemon-meta.txt"
what /System/Library/Frameworks/CoreServices.framework/Frameworks/FSEvents.framework/Support/fseventsd >> "$LOG/daemon-meta.txt" 2>/dev/null || true
du -sh /System/Volumes/Data/.fseventsd >> "$LOG/daemon-meta.txt" 2>/dev/null || true

sudo footprint "$PID" > "$LOG/daemon-footprint.txt"
sudo lsof -p "$PID" > "$LOG/daemon-lsof.txt"
sudo sample "$PID" 10 -file "$LOG/daemon-sample.txt"
sudo powermetrics --samplers cpu_power,gpu_power,ane_power,thermal -i 2000 -n 3 > "$LOG/powermetrics.txt"

sudo fs_usage -w -f filesys > "$LOG/fs-usage.txt" 2>&1 &
FSU_PID=$!; sleep 10; sudo kill -INT "$FSU_PID" 2>/dev/null || true; wait "$FSU_PID" 2>/dev/null || true
```

How to read it:

- **`footprint` vs. `RSS`:** On macOS, a daemon's true physical+compressed+swapped footprint can be more than 2× `ps` RSS while the system is under memory pressure, and RSS will *grow* temporarily when Docker or tests exit and free RAM.
- **In-memory leak vs. disk/FD bloat:** A tiny `/System/Volumes/Data/.fseventsd` (a few MiB) and a dozen `lsof` lines alongside tens of GiB of footprint means an in-memory leak or lock spin (check `sample` for a logger thread spinning inside string/path comparison under a mutex while blocking `notify`). Rebooting is the clean fix; keep the binary version so you can confirm whether a later macOS update resolves it.
- **Healthy flush after bulk deletion:** Pruning a large cache or dozens of worktrees deletes millions of files. `fseventsd` may briefly jump to ~90–100% CPU while draining the queue. Re-sample RSS 10–20 seconds apart: flat RSS (~15–30 MiB) means a healthy flush; steadily climbing RSS means a leak.
- **Transient OS activity:** Sudden large network-in paired with steady 20–50 MB/s large-block writes usually signals a background macOS update download (`softwareupdated`, `mobileassetd`). Several hours of elevated `mds_stores` or `photoanalysisd` after a major macOS release is expected.

## Spotlight exclusions

Inspect existing exclusions first (may require `sudo`):

```bash
sudo defaults read /System/Volumes/Data/.Spotlight-V100/VolumeConfiguration Exclusions 2>/dev/null || echo "none"
```

Drop empty `.metadata_never_index` markers in high-churn code and agent roots (for example `~/Dev`, `~/.t3`, `~/.codex/worktrees`) to stop *new* indexing without `sudo`:

```bash
for dir in "$HOME/Dev" "$HOME/.t3" "$HOME/.codex/worktrees"; do
  [ -d "$dir" ] && touch "$dir/.metadata_never_index" && chmod 0644 "$dir/.metadata_never_index"
done
```

Two limits to report to the user:

1. `.metadata_never_index` only blocks *new* indexing. To purge already-indexed entries, the user must add those folders manually in **System Settings → Spotlight → Search Privacy**.
2. Neither `.metadata_never_index` nor Spotlight Search Privacy disables FSEvents; keeping worktree and inode counts low is what protects `fseventsd`.
