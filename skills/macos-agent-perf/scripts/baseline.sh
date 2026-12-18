#!/usr/bin/env bash
# Read-only, sudo-free macOS performance baseline snapshot.
# Usage: baseline.sh [--caches] [git_repo_path ...]

set -euo pipefail

INCLUDE_CACHES=0
REPOS=()
for arg in "$@"; do
  case "$arg" in
    --caches) INCLUDE_CACHES=1 ;;
    -h|--help)
      echo "Usage: $(basename "$0") [--caches] [git_repo_path ...]"
      echo "Read-only macOS performance snapshot for before/after scorecards."
      echo "  --caches   Also measure package manager caches and Xcode simulator runtimes (slower)."
      exit 0
      ;;
    *) REPOS+=("$arg") ;;
  esac
done

section() { printf '\n=== %s ===\n' "$1"; }

section "SYSTEM"
date "+timestamp: %Y-%m-%dT%H:%M:%S%z"
printf 'macos: %s (%s)\n' "$(sw_vers -productVersion)" "$(sw_vers -buildVersion)"
printf 'arch: %s\n' "$(uname -m)"
printf 'cpu: %s\n' "$(sysctl -n machdep.cpu.brand_string 2>/dev/null || echo unknown)"
mem_bytes=$(sysctl -n hw.memsize 2>/dev/null || echo 0)
printf 'memory_gib: %s\n' "$((mem_bytes / 1073741824))"
printf 'cores_logical: %s\n' "$(sysctl -n hw.ncpu 2>/dev/null || echo unknown)"
printf 'cores_perf: %s\n' "$(sysctl -n hw.perflevel0.physicalcpu 2>/dev/null || echo n/a)"
printf 'cores_eff: %s\n' "$(sysctl -n hw.perflevel1.physicalcpu 2>/dev/null || echo n/a)"
printf 'uptime: %s\n' "$(uptime | sed 's/^ *//')"

section "POWER & THERMAL"
pmset -g batt 2>/dev/null || true
python3 - <<'PY' 2>/dev/null || true
import re, subprocess
out = subprocess.check_output(["ioreg", "-rw0", "-c", "AppleSmartBattery"], text=True, stderr=subprocess.DEVNULL)
v = re.search(r'"Voltage"\s*=\s*(\d+)', out)
a = re.search(r'"InstantAmperage"\s*=\s*(-?\d+)', out)
if v and a:
    mv = int(v.group(1))
    ma = int(a.group(1))
    if ma >= (1 << 63):
        ma -= (1 << 64)
    watts = (mv * ma) / 1_000_000.0
    print(f"instant_power_w: {watts:+.2f} (negative=draining, positive=charging)")
PY
pmset -g therm 2>/dev/null | grep -iE 'warning|level|limit' || true

section "CPU & MEMORY"
top -l 2 -n 0 -s 1 2>/dev/null | awk '/^Processes:/{n++} n==2' | head -n 10 || true
sysctl vm.swapusage 2>/dev/null || true
memory_pressure 2>/dev/null | tail -n 3 || true

section "DISK & INODES"
DATA_VOL="/System/Volumes/Data"
[ -d "$DATA_VOL" ] || DATA_VOL="/"
df -h "$DATA_VOL"
df -i "$DATA_VOL"

section "DISK I/O (row 1 = since-boot avg, rows 2-3 = live 1s)"
iostat -d -w 1 -c 3 disk0 2>/dev/null || true

section "NVME SMART"
if command -v smartctl >/dev/null 2>&1; then
  smartctl -H -A disk0 2>/dev/null | grep -iE 'overall-health|temperature:|available spare:|percentage used:|data units|power on hours:|unsafe shutdowns:|media and data|error information' || echo "smartctl returned no NVMe fields (may need sudo)"
else
  echo "smartctl not installed (brew install smartmontools)"
fi

section "CONTAINER VM DISKS (actual du vs logical ls)"
found_vm=0
for vm in \
  "$HOME/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw" \
  "$HOME/Library/Group Containers/HUAQ24HBR6.dev.orbstack/data/data.img" \
  "$HOME/.colima" \
  "$HOME/.local/share/containers/podman/machine" \
  "$HOME/.rd"; do
  if [ -e "$vm" ]; then
    found_vm=1
    actual=$(du -sh "$vm" 2>/dev/null | awk '{print $1}')
    if [ -f "$vm" ]; then
      logical=$(ls -lh "$vm" 2>/dev/null | awk '{print $5}')
      printf 'actual=%s  logical=%s  %s\n' "$actual" "$logical" "$vm"
    else
      printf 'actual=%s  (dir)  %s\n' "$actual" "$vm"
    fi
  fi
done
[ "$found_vm" -eq 1 ] || echo "none found"

section "KEY DAEMONS & SUSPECT PROCESSES (RSS in KiB)"
ps -axo pid,ppid,%cpu,%mem,rss,etime,time,comm | awk 'NR==1 || tolower($0) ~ /(fseventsd|mds_stores|mds$|backupd|softwareupdated|mobileassetd|oahd|docker|virtualization|orbstack|colima|limactl|qemu|pytest|vitest|jest|postgres|redis|clickhouse|playwright|chrome-devtools|browser-use|ollama|llama)/' || true

section "TOP 10 CPU (RSS in KiB)"
ps -axo pid,%cpu,%mem,rss,etime,comm -r | awk 'NR<=11'

section "TOP 10 RSS (RSS in KiB)"
ps -axo pid,%cpu,%mem,rss,etime,comm -m | awk 'NR<=11'

section "SHELL STARTUP (5-run median, ms)"
python3 - <<'PY'
import os, statistics, subprocess, time

shell = os.environ.get("SHELL", "/bin/zsh")
def measure(args, runs=5):
    samples = []
    for _ in range(runs):
        t0 = time.perf_counter()
        try:
            subprocess.run(args, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=10, check=False)
        except subprocess.TimeoutExpired:
            samples.append(10000.0)
            continue
        samples.append((time.perf_counter() - t0) * 1000.0)
    return statistics.median(samples), min(samples), max(samples)

for label, args in (("interactive", [shell, "-i", "-c", "exit"]), ("non_interactive", [shell, "-c", "exit"])):
    med, lo, hi = measure(args)
    print(f"{label} ({os.path.basename(shell)}): median={med:.1f}ms (min={lo:.1f} max={hi:.1f})")
PY

section "AGENT WORKTREE STORES (top-level entry counts)"
for store in "$HOME/.codex/worktrees" "$HOME/.claude/worktrees" "$HOME/.t3/worktrees"; do
  if [ -d "$store" ]; then
    count=$(find "$store" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l | tr -d ' ')
    printf '%s: %s\n' "$store" "$count"
  fi
done

if [ "${#REPOS[@]}" -gt 0 ]; then
  section "REPOS (git status 5-run median & worktree count)"
  python3 - "${REPOS[@]}" <<'PY'
import os, statistics, subprocess, sys, time

for repo in sys.argv[1:]:
    repo = os.path.expanduser(repo)
    if not os.path.isdir(repo):
        print(f"{repo}: not a directory")
        continue
    wt = subprocess.run(["git", "-C", repo, "worktree", "list", "--porcelain"], capture_output=True, text=True)
    if wt.returncode != 0:
        print(f"{repo}: not a git repo")
        continue
    wt_count = sum(1 for line in wt.stdout.splitlines() if line.startswith("worktree "))
    uc = subprocess.run(["git", "-C", repo, "config", "--get", "core.untrackedCache"], capture_output=True, text=True).stdout.strip() or "unset"
    samples = []
    for _ in range(5):
        t0 = time.perf_counter()
        subprocess.run(["git", "-C", repo, "status", "--short"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=15, check=False)
        samples.append((time.perf_counter() - t0) * 1000.0)
    print(f"{os.path.basename(repo)}: git_status_median={statistics.median(samples):.1f}ms worktrees={wt_count} untrackedCache={uc} ({repo})")
PY
fi

if [ "$INCLUDE_CACHES" -eq 1 ]; then
  section "PACKAGE CACHES & HOME NODE"
  for path in \
    "$HOME/Library/Caches/uv" \
    "$HOME/.npm" \
    "$HOME/Library/pnpm" \
    "$HOME/Library/Caches/Yarn" \
    "$HOME/Library/Caches/Homebrew" \
    "$HOME/Library/Caches/pip" \
    "$HOME/.cargo/registry" \
    "$HOME/Library/Caches/go-build" \
    "$HOME/Library/Caches/CocoaPods" \
    "$HOME/Library/Developer/Xcode/DerivedData" \
    "$HOME/node_modules"; do
    if [ -e "$path" ]; then
      du -sh "$path" 2>/dev/null || true
    fi
  done
  for f in "$HOME/package.json" "$HOME/package-lock.json" "$HOME/pnpm-lock.yaml" "$HOME/yarn.lock"; do
    [ -e "$f" ] && printf 'home_manifest: %s\n' "$f"
  done
  section "XCODE SIMULATOR RUNTIMES"
  if command -v xcrun >/dev/null 2>&1; then
    xcrun simctl runtime list 2>/dev/null || echo "simctl unavailable"
  else
    echo "xcrun not installed"
  fi
fi
