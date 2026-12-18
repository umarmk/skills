# Parallel-Agent Guardrails and MCP Hygiene

Use in Phase 3 to prevent parallel coding agents from thrashing CPU cores, piling up duplicate browser MCPs, or leaving orphaned test processes burning for days.

## Why metering heavy jobs makes parallel agents faster

Light agent work — reading, editing, `rg`, `git`, LLM streaming, and targeted single-file tests — runs completely uncapped (10–12+ agents at once). Metering *only* full multi-core test suites, builds, and container runs keeps performance cores saturated without thrashing: when 5 agents launch `pytest -n 4` simultaneously on 8 P-cores, 20 workers fight over cache, Postgres `fsync`, and laptop thermals so all 5 finish late together. Running 2–3 heavy jobs at a time lets the first agents finish at full speed and return to thinking/editing while the rest take their slots — improving both completed tasks/hour and time-to-first-result. The timeout and process-group reaper also stop cancelled runs from leaving zombie workers behind.

## Core-aware defaults (`agent-run`)

[agent-run](../scripts/agent-run) reads `hw.perflevel0.physicalcpu` (falling back to `os.cpu_count()`) and `pmset -g batt` to pick default slots automatically when `--slots` and `AGENT_RUN_SLOTS` are unset:

| P-cores (`perflevel0`) | AC default slots | Battery default slots | Suggested `pytest -n` (AC / battery) |
|---|---:|---:|---|
| `≤ 4` | `2` | `1` | `2` / `2` |
| `5–10` | `3` | `2` | `4` / `3` |
| `11–12` | `4` | `3` | `4` / `3` |
| `13–16` | `5` | `3` | `4` / `3` |
| `17+` | `6` | `3` | `4` / `3` |

On a compact 14" laptop (or while rendering in Blender), override to one fewer slot via `AGENT_RUN_SLOTS` or `--slots` for quieter fans. Inspect all CLI flags with `agent-run --help`.

## Install and verify

1. Copy [agent-run](../scripts/agent-run) to `~/.local/bin/agent-run` and set `chmod 0755`. Confirm `~/.local/bin` is on `PATH`.
2. Run `agent-run --status` and confirm detected power mode, P-cores, and default slots.
3. Run an isolated smoke test (using a temporary `AGENT_RUN_DIR` so active user slots are untouched):

```bash
TEST_DIR=$(mktemp -d)
AGENT_RUN_DIR="$TEST_DIR" agent-run -- python3 -c "import sys; sys.exit(0)"
# Timeout returns 124 and kills SIGTERM-ignoring grandchildren:
AGENT_RUN_DIR="$TEST_DIR" agent-run --timeout 1 --grace 0.5 -- \
  python3 -c "import signal, subprocess, time; signal.signal(signal.SIGTERM, signal.SIG_IGN); p=subprocess.Popen(['python3','-c','import signal,time; signal.signal(signal.SIGTERM, signal.SIG_IGN); time.sleep(60)']); print(p.pid, flush=True); time.sleep(60)" \
  > "$TEST_DIR/gc.pid"; rc=$?; sleep 0.2
kill -0 "$(cat "$TEST_DIR/gc.pid")" 2>/dev/null && echo "FAIL: grandchild alive" || echo "OK: rc=$rc grandchild reaped"
# Full slot exits 75 with --no-wait:
AGENT_RUN_DIR="$TEST_DIR" agent-run --slots 1 -- sleep 2 &
HOLD=$!; sleep 0.3
AGENT_RUN_DIR="$TEST_DIR" agent-run --slots 1 --no-wait -- true; echo "no-wait rc=$? (expect 75)"
wait "$HOLD"
# Stale lock reap:
mkdir -p "$TEST_DIR/slot-99.lock" && echo '{"pid":999999}' > "$TEST_DIR/slot-99.lock/owner.json"
AGENT_RUN_DIR="$TEST_DIR" agent-run --reap
rm -rf "$TEST_DIR"
```

## Register the one-line rule in every active harness

Keep the rule to one line to minimize always-on context load; tailor the example worker cap to the host's P-core count:

```markdown
- Wrap heavy local commands (full `pytest`/test suites, builds, Docker runs) in `agent-run -- ...` (`~/.local/bin/agent-run`) to cap concurrency (auto-scaled to AC/battery), enforce a 30-minute timeout, and clean up child process groups. Cap parallel test workers (e.g., `pytest -n 4` on AC, `-n 3` on battery).
```

Check which harnesses are installed and add the line (backing up existing files first):

- **Claude Code:** `~/.claude/CLAUDE.md`
- **Codex:** `~/.codex/AGENTS.md`
- **Antigravity / T3 Code Antigravity:** `~/.gemini/config/rules/agent-run.md` with frontmatter `trigger: always_on`. T3 Code's Antigravity instance symlinks `config/rules/` (not `~/.gemini/GEMINI.md`); verify the symlink resolves when present.
- **Other harnesses (Cursor, Windsurf, Gemini CLI):** Write to their existing global rules location only if the user uses them.

## Detached-daemon caveat (`setsid`)

`agent-run` signals the child's session/process group via `os.killpg`. Daemons that call `setsid()` — notably `pg_ctl start` — detach into a new session and survive `killpg`. Prefer one of:

1. Running the DB in the foreground (`postgres -D ...`) inside the test runner's process group.
2. Keeping a single shared local Postgres cluster and creating per-run/per-worker databases via `CREATE DATABASE ... TEMPLATE` (with `fsync=off`, `synchronous_commit=off`, `full_page_writes=off` for throwaway test DBs) — this also eliminates repeated `initdb` + migration overhead across parallel agents.

## Deduplicate overlapping MCPs

Inspect global agent MCP configs (`~/.claude.json`, `~/.claude/settings.json`, `~/.codex/config.toml`, Cursor/Antigravity configs) for duplicate servers providing the same capability — most commonly overlapping browser MCPs (`playwright`, `chrome-devtools`, `browser-use`). Each enabled server consumes startup latency, context tokens, and memory. Back up the config file, ask the user which single server to keep, and disable or remove the duplicates.
