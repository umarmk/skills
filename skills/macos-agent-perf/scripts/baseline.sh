#!/usr/bin/env bash
# Non-destructive, sudo-free macOS performance baseline snapshot
# (no explicit disk writes; $SHELL -i runs the user's rc files).
# Usage: baseline.sh [--caches] [git_repo_path ...]

set -euo pipefail

command -v python3 >/dev/null 2>&1 || {
  echo "$(basename "$0"): python3 is required (install Xcode Command Line Tools: xcode-select --install)" >&2
  exit 1
}

INCLUDE_CACHES=0
REPOS=()
for arg in "$@"; do
  case "$arg" in
    --caches) INCLUDE_CACHES=1 ;;
    -h|--help)
      echo "Usage: $(basename "$0") [--caches] [git_repo_path ...]"
      echo "Non-destructive macOS performance snapshot for before/after scorecards."
      echo "  --caches   Also measure package/build/AI caches, agent logs, and Xcode runtimes (slower)."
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
top -l 2 -n 0 -s 1 2>/dev/null | awk '/^Processes:/{n++} n==2' | awk 'NR<=10' || true
sysctl vm.swapusage 2>/dev/null || true
memory_pressure 2>/dev/null | tail -n 3 || true

section "DISK & INODES"
DATA_VOL="/System/Volumes/Data"
[ -d "$DATA_VOL" ] || DATA_VOL="/"
df -h "$DATA_VOL"
df -i "$DATA_VOL"

section "APFS LOCAL SNAPSHOTS"
all_snaps=$(tmutil listlocalsnapshots / 2>/dev/null | grep -E '^com\.apple\.' || true)
tm_snaps=$(printf '%s\n' "$all_snaps" | grep '^com\.apple\.TimeMachine\.' || true)
os_snaps=$(printf '%s\n' "$all_snaps" | grep '^com\.apple\.os\.update' || true)
tm_count=$([ -n "$tm_snaps" ] && printf '%s\n' "$tm_snaps" | wc -l | tr -d ' ' || echo 0)
os_count=$([ -n "$os_snaps" ] && printf '%s\n' "$os_snaps" | wc -l | tr -d ' ' || echo 0)
printf 'time_machine: %s  os_update: %s (leave os_update untouched)\n' "$tm_count" "$os_count"
[ -n "$tm_snaps" ] && printf '%s\n' "$tm_snaps" | awk 'NR<=10' || true

section "DISK I/O (row 1 = since-boot avg, rows 2-3 = live 1s)"
iostat -d -w 1 -c 3 disk0 2>/dev/null || true

section "NVME SMART"
if command -v smartctl >/dev/null 2>&1; then
  smart_out=$(smartctl -H -A disk0 2>/dev/null || true)
  printf '%s\n' "$smart_out" | grep -iE 'overall-health|temperature:|available spare:|percentage used:|data units|power on hours:|unsafe shutdowns:|media and data|error information' || echo "smartctl returned no NVMe fields (may need sudo)"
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
    actual=$({ du -sh "$vm" 2>/dev/null || true; } | awk '{print $1}')
    actual="${actual:-unreadable}"
    if [ -f "$vm" ]; then
      logical=$({ ls -lh "$vm" 2>/dev/null || true; } | awk '{print $5}')
      logical="${logical:-unreadable}"
      printf 'actual=%s  logical=%s  %s\n' "$actual" "$logical" "$vm"
    else
      printf 'actual=%s  (dir)  %s\n' "$actual" "$vm"
    fi
  fi
done
[ "$found_vm" -eq 1 ] || echo "none found"

section "STARTUP & BACKGROUND SERVICES"
for d in "$HOME/Library/LaunchAgents" "/Library/LaunchAgents" "/Library/LaunchDaemons"; do
  if [ -d "$d" ]; then
    c=$({ find "$d" -maxdepth 1 -name '*.plist' 2>/dev/null || true; } | wc -l | tr -d ' ')
    printf '%s: %s plist(s)\n' "$d" "${c:-0}"
  fi
done
if [ -d "$HOME/Library/LaunchAgents" ]; then
  { find "$HOME/Library/LaunchAgents" -maxdepth 1 -name '*.plist' -exec basename {} \; 2>/dev/null || true; } | sort | awk 'NR<=25 {print "  " $0}'
fi
if command -v brew >/dev/null 2>&1; then
  echo "--- brew services (non-none) ---"
  { HOMEBREW_NO_AUTO_UPDATE=1 brew services list 2>/dev/null || true; } | awk 'NR==1 || $2 != "none"'
fi

section "LOCAL AI RUNTIMES"
if command -v ollama >/dev/null 2>&1 && pgrep -x ollama >/dev/null 2>&1; then
  python3 - <<'PY'
import subprocess
try:
    out = subprocess.check_output(["ollama", "ps"], text=True, stderr=subprocess.STDOUT, timeout=3)
    print(out.strip() or "ollama: running, no loaded models")
except Exception as exc:
    print(f"ollama ps unavailable: {exc}")
PY
else
  echo "ollama: not running"
fi

section "KEY DAEMONS & SUSPECT PROCESSES (RSS in KiB)"
ps -axo pid,ppid,%cpu,%mem,rss,etime,time,comm | awk 'NR==1 || tolower($0) ~ /(fseventsd|mds_stores|\/mds$|backupd|softwareupdated|mobileassetd|updatebrain|\/oahd$|\/bird$|\/cloudd$|fileproviderd|photoanalysisd|mediaanalysisd|kernel_task|windowserver|coreaudiod|docker|virtualization|orbstack|colima|limactl|qemu|rancher|chrome-headless|chromedriver|chromium|rust-analyzer|clangd|gopls|postgres|mysqld|mariadbd|mongod|redis|clickhouse|elasticsearch|opensearch|ollama|llama-server|lm studio)/' || true

section "LSP / TEST / BROWSER WORKER COUNTS (non-zero, RSS summed in MiB)"
python3 - <<'PY'
import os, re, subprocess
patterns = [
    ("tsserver", r"tsserver"),
    ("pyright/basedpyright", r"basedpyright|pyright-langserver"),
    ("rust-analyzer", r"rust-analyzer"),
    ("clangd", r"\bclangd\b"),
    ("gopls", r"\bgopls\b"),
    ("jdtls", r"jdtls"),
    ("eslint_d", r"eslint_d"),
    ("pytest", r"\bpytest\b"),
    ("vitest", r"\bvitest\b"),
    ("jest", r"\bjest\b"),
    ("playwright", r"playwright"),
    ("chrome-headless/chromium", r"chrome-headless-shell|chromedriver|ms-playwright/.*/chrom"),
    ("crashpad_handler", r"crashpad_handler"),
    ("mcp-server", r"chrome-devtools-mcp|browser-use|@modelcontextprotocol"),
]
compiled = [(name, re.compile(pat, re.I)) for name, pat in patterns]
stats = {name: [0, 0] for name, _ in patterns}
my_pid = str(os.getpid())
out = subprocess.check_output(["ps", "-axo", "pid,rss,args"], text=True, stderr=subprocess.DEVNULL)
for line in out.splitlines()[1:]:
    parts = line.strip().split(None, 2)
    if len(parts) < 3 or parts[0] == my_pid:
        continue
    pid, rss_s, args = parts
    try:
        rss = int(rss_s)
    except ValueError:
        continue
    for name, rx in compiled:
        if rx.search(args):
            stats[name][0] += 1
            stats[name][1] += rss
            break
found = False
for name, (cnt, kib) in sorted(stats.items(), key=lambda kv: kv[1][1], reverse=True):
    if cnt:
        found = True
        print(f"  {name}: count={cnt} total_rss={kib/1024:.1f} MiB")
if not found:
    print("  none")
PY

section "TOP 12 PROCESS FAMILIES BY TOTAL RSS"
python3 - <<'PY'
import collections, os, subprocess
totals = collections.defaultdict(lambda: [0, 0])
out = subprocess.check_output(["ps", "-axo", "rss,comm"], text=True, stderr=subprocess.DEVNULL)
for line in out.splitlines()[1:]:
    parts = line.strip().split(None, 1)
    if len(parts) < 2:
        continue
    try:
        rss = int(parts[0])
    except ValueError:
        continue
    name = os.path.basename(parts[1].strip())
    totals[name][0] += 1
    totals[name][1] += rss
for name, (cnt, kib) in sorted(totals.items(), key=lambda kv: kv[1][1], reverse=True)[:12]:
    print(f"  {kib/1024:8.1f} MiB  (x{cnt:<3d})  {name}")
PY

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
found_store=0
for store in \
  "$HOME/.codex/worktrees" \
  "$HOME/.claude/worktrees" \
  "$HOME/.cursor/worktrees" \
  "$HOME/.t3/worktrees" \
  "$HOME/.windsurf/worktrees" \
  "$HOME/.local/share/opencode/worktree"; do
  if [ -d "$store" ]; then
    found_store=1
    count=$({ find "$store" -mindepth 1 -maxdepth 1 2>/dev/null || true; } | wc -l | tr -d ' ')
    printf '%s: %s\n' "$store" "${count:-0}"
  fi
done
[ "$found_store" -eq 1 ] || echo "none found"

if [ "${#REPOS[@]}" -gt 0 ]; then
  section "REPOS (git status 5-run median & worktree count)"
  python3 - "${REPOS[@]}" <<'PY'
import os, statistics, subprocess, sys, time

home = os.path.expanduser("~")
icloud_prefixes = (
    os.path.join(home, "Library", "Mobile Documents") + os.sep,
    os.path.join(home, "Desktop") + os.sep,
    os.path.join(home, "Documents") + os.sep,
)

for repo in sys.argv[1:]:
    repo = os.path.realpath(os.path.expanduser(repo))
    if not os.path.isdir(repo):
        print(f"{repo}: not a directory")
        continue
    wt = subprocess.run(["git", "--no-optional-locks", "-c", "core.fsmonitor=false", "-C", repo, "worktree", "list", "--porcelain"], capture_output=True, text=True)
    if wt.returncode != 0:
        print(f"{repo}: not a git repo")
        continue
    wt_count = sum(1 for line in wt.stdout.splitlines() if line.startswith("worktree "))
    uc = subprocess.run(["git", "-C", repo, "config", "--get", "core.untrackedCache"], capture_output=True, text=True).stdout.strip() or "unset"
    samples = []
    timed_out = False
    for _ in range(5):
        t0 = time.perf_counter()
        try:
            subprocess.run(["git", "--no-optional-locks", "-c", "core.fsmonitor=false", "-C", repo, "status", "--short"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=15, check=False)
        except subprocess.TimeoutExpired:
            timed_out = True
            samples.append(15000.0)
            continue
        samples.append((time.perf_counter() - t0) * 1000.0)
    warn = " [NOTE: under Desktop/Documents/iCloud — check sync]" if (repo + os.sep).startswith(icloud_prefixes) else ""
    to_note = " [timeout]" if timed_out else ""
    print(f"{os.path.basename(repo)}: git_status_median={statistics.median(samples):.1f}ms worktrees={wt_count} untrackedCache={uc} ({repo}){to_note}{warn}")
PY
fi

if [ "$INCLUDE_CACHES" -eq 1 ]; then
  section "PACKAGE, BUILD, AI CACHES & AGENT LOGS"
  for path in \
    "$HOME/Library/Caches/uv" \
    "$HOME/Library/Caches/pip" \
    "$HOME/Library/Caches/pypoetry" \
    "$HOME/.npm" \
    "$HOME/Library/pnpm" \
    "$HOME/Library/Caches/Yarn" \
    "$HOME/.bun/install/cache" \
    "$HOME/Library/Caches/Homebrew" \
    "$HOME/.cargo/registry" \
    "$HOME/.cargo/git" \
    "$HOME/Library/Caches/go-build" \
    "$HOME/.cache/go-build" \
    "$HOME/go/pkg/mod" \
    "$HOME/.gradle/caches" \
    "$HOME/.m2/repository" \
    "$HOME/Library/Caches/CocoaPods" \
    "$HOME/Library/Caches/org.swift.swiftpm" \
    "$HOME/Library/Developer/Xcode/DerivedData" \
    "$HOME/Library/Developer/Xcode/Archives" \
    "$HOME/Library/Developer/Xcode/iOS DeviceSupport" \
    "$HOME/Library/Caches/ms-playwright" \
    "$HOME/Library/Caches/Cypress" \
    "$HOME/.cache/huggingface" \
    "$HOME/.ollama/models" \
    "$HOME/.lmstudio/models" \
    "$HOME/.claude/projects" \
    "$HOME/.codex/sessions" \
    "$HOME/.local/share/opencode" \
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

printf '\n=== END ===\n'
