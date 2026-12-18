# System Daemons, APFS Snapshots, iCloud Sync, and Spotlight

Use when the baseline flags a high-CPU or high-memory system daemon, missing disk space after deletions (APFS snapshots), cloud-sync thrashing, or when configuring Spotlight exclusions.

## Capture volatile evidence before rebooting

A reboot clears a leaking daemon's heap, stack, and swap. Save diagnostics under `$LOG` *before* stopping workloads or rebooting (confirm before using `sudo`).

```bash
: "${LOG:?set LOG first}"
DAEMON="fseventsd" # Replace with the flagged daemon (e.g., mds_stores, backupd, WindowServer, bird, distnoted)
PID=$(pgrep -x "$DAEMON" | head -n 1)
[ -n "$PID" ] || { echo "daemon not running: $DAEMON" >&2; exit 1; }
BIN=$(ps -p "$PID" -o comm=)
sw_vers > "$LOG/daemon-meta.txt"
what "$BIN" >> "$LOG/daemon-meta.txt" 2>/dev/null || true

sudo -v # Refresh credentials upfront (non-interactive shells cannot prompt once running)
sudo footprint "$PID" > "$LOG/daemon-footprint.txt"
sudo lsof -p "$PID" > "$LOG/daemon-lsof.txt"
sudo sample "$PID" 10 -file "$LOG/daemon-sample.txt"
SAMPLERS="cpu_power,gpu_power,thermal"
[ "$(uname -m)" = "arm64" ] && SAMPLERS="$SAMPLERS,ane_power"
sudo powermetrics --samplers "$SAMPLERS" -i 2000 -n 3 > "$LOG/powermetrics.txt"
sudo fs_usage -t 10 -w -f filesys > "$LOG/fs-usage.txt" 2>&1 || true
```

How to read it:

- **`footprint` vs. `RSS`:** Under memory pressure, a daemon's true physical + compressed + swapped footprint can exceed `2×` its `ps` RSS, and RSS often *rises* temporarily when Docker or tests exit and free RAM.
- **Common daemon causes:**
  - `fseventsd`: Compare `du -sh /System/Volumes/Data/.fseventsd` and `lsof` count against `footprint`. A tiny `.fseventsd` (a few MiB) with tens of GiB of footprint indicates an in-memory leak or mutex spin (check `sample` for a logger thread blocking `notify`); rebooting clears it cleanly. Keep the binary version to verify whether a later macOS update resolves it.
  - `mds` / `mds_stores`: Spotlight indexing a noisy directory (code repos, worktrees, build outputs, virtual machines) or rebuilding after a macOS upgrade.
  - `kernel_task`: Usually macOS's thermal-protection throttle (check `pmset -g therm`, blocked vents, high ambient heat, or heavy USB-C charging + dock on a single side). Fix the underlying heat/CPU source rather than trying to signal it.
  - `WindowServer`: Driven by multiple high-DPI external displays, transparency/animations, or runaway Electron/GPU apps.
  - `backupd` / `photoanalysisd` / `mediaanalysisd` / `softwareupdated` / `mobileassetd`: Often transient — steady 20–50 MB/s writes paired with large network-in usually means a background macOS update download; hours of indexing/photo analysis after a major macOS release is expected.
- **Healthy flush after bulk deletion:** Pruning a large cache or dozens of worktrees deletes millions of files. `fseventsd` may spike CPU transiently while draining events. Sample RSS 10–20 seconds apart: flat RSS (~15–30 MiB) means a healthy flush; steadily climbing RSS indicates a leak.

## APFS local Time Machine snapshots

If deleting tens or hundreds of GiB barely changes reported free disk space, APFS local snapshots are often holding the deleted blocks as purgeable space:

```bash
tmutil listlocalsnapshots /
diskutil apfs listSnapshots /System/Volumes/Data 2>/dev/null || true
```

- Wait for any active Time Machine backup (`backupd`) to finish first. Target **only** `com.apple.TimeMachine.*` snapshots; leave `com.apple.os.update*` snapshots (sealed system volume and staged macOS updates) untouched.
- **Phase 3 (gated):** Reclaim space with `sudo tmutil thinlocalsnapshots / <bytes> 4` (or delete a specific Time Machine timestamp with `sudo tmutil deletelocalsnapshots <date>`). Report before/after `df -h` and snapshot count.

## iCloud Drive and cloud-sync thrashing

Repositories, `node_modules`, `.venv`, `target/`, or container images placed inside iCloud-synced `~/Desktop` or `~/Documents` (or Dropbox/OneDrive/Google Drive) trigger relentless `bird`, `cloudd`, and `fileproviderd` CPU, disk, and network churn.

- If active repos sit under `~/Desktop`, `~/Documents`, or `~/Library/Mobile Documents`, recommend moving them to an unsynced root (e.g., `~/Dev` or `~/Projects`). Do not move directories containing dirty work or active processes without explicit approval.

## Spotlight exclusions

Inspect existing exclusions first (may require `sudo`):

```bash
sudo defaults read /System/Volumes/Data/.Spotlight-V100/VolumeConfiguration Exclusions 2>/dev/null || echo "none"
```

Place empty `.metadata_never_index` files in the user's **discovered** high-churn code and agent roots (never hardcode roots that do not exist) to block *new* indexing without `sudo`:

```bash
for dir in "${CODE_ROOTS[@]}" "${AGENT_WORKTREE_ROOTS[@]}"; do
  [ -d "$dir" ] && touch "$dir/.metadata_never_index" && chmod 0644 "$dir/.metadata_never_index"
done
```

Two limits to tell the user:

1. `.metadata_never_index` only stops *new* indexing. To purge already-indexed entries, add those folders manually in **System Settings → Spotlight → Search Privacy**.
2. Neither `.metadata_never_index` nor Search Privacy disables FSEvents; keeping worktree and inode counts low is what protects `fseventsd`.
