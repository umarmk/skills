# Parallel-Agent Guardrails, MCP Hygiene, and Session Logs

Use in Phase 3 to stop parallel coding agents from thrashing CPU cores, spawning duplicate heavy MCPs, piling up session logs, or leaving orphaned test processes behind.

## Why metering heavy jobs makes parallel agents faster

Light agent work — reading, editing, search, `git`, LLM streaming, and targeted single-file tests — runs uncapped (10–12+ agents in parallel). Metering *only* full multi-core test suites, builds, and container runs keeps performance cores saturated without thrashing: when 5 agents launch parallel test suites at once on 8 P-cores, 20+ workers fight over cache, disk/DB `fsync`, and laptop thermals so all 5 finish late together. Running 2–3 heavy jobs at a time lets the first agents finish at full speed and return to thinking/editing while the rest take their slots — improving both completed tasks/hour and time-to-first-result. The timeout and process-group reaper also help prevent cancelled runs from leaving zombie workers behind.

## Core-aware defaults (`agent-run`, optional)

[agent-run](../scripts/agent-run) reads `hw.perflevel0.physicalcpu` (falling back to `hw.physicalcpu`, then `os.cpu_count()`) and `pmset -g batt` to pick default slots automatically when `--slots` and `AGENT_RUN_SLOTS` are unset:

| P-cores (`perflevel0`) | AC default slots | Battery default slots | Suggested per-job workers (AC / battery) |
|---|---:|---:|---|
| `≤ 4` | `2` | `1` | `2` / `2` |
| `5–10` | `3` | `2` | `4` / `3` |
| `11–12` | `4` | `3` | `4` / `3` |
| `13–16` | `5` | `3` | `4` / `3` |
| `17+` | `6` | `3` | `4` / `3` |

On a compact 14" laptop (or while rendering 3D/video), drop one slot via `AGENT_RUN_SLOTS` or `--slots` for quieter fans. Inspect all CLI flags with `agent-run --help`.

### Per-job worker flags by ecosystem

| Runner | Worker cap flag / env |
|---|---|
| `pytest` (`xdist`) | `-n <W>` |
| `vitest` / `jest` | `--maxWorkers=<W>` |
| `playwright` | `--workers=<W>` |
| `cargo test` / `cargo build` | `--jobs <W>` (or `CARGO_BUILD_JOBS=<W>`) |
| `go test` | `-p <W> -parallel <W>` |
| `gradle` / `maven` | `--max-workers=<W>` / `-T <W>` |
| Node builds (`next`, `tsc`, `vite`) | Also cap heap if multiple run in parallel (e.g., `NODE_OPTIONS=--max-old-space-size=4096`) |

### Install and verify (when approved)

1. Copy [agent-run](../scripts/agent-run) to `~/.local/bin/agent-run` and `chmod 0755`. Confirm `~/.local/bin` is on `PATH`.
2. Run `agent-run --status` and confirm detected power mode, P-cores, and default slots.
3. Run an isolated smoke test (using a temporary `AGENT_RUN_DIR` so active user slots are untouched):

```bash
TEST_DIR=$(mktemp -d) || exit 1
AGENT_RUN_DIR="$TEST_DIR" agent-run -- python3 -c "import sys; sys.exit(0)"
AGENT_RUN_DIR="$TEST_DIR" agent-run --timeout 1 --grace 0.5 -- \
  python3 -c "import signal, subprocess, time; signal.signal(signal.SIGTERM, signal.SIG_IGN); p=subprocess.Popen(['python3','-c','import signal,time; signal.signal(signal.SIGTERM, signal.SIG_IGN); time.sleep(60)']); print(p.pid, flush=True); time.sleep(60)" \
  > "$TEST_DIR/gc.pid"; rc=$?; sleep 0.2
[ -s "$TEST_DIR/gc.pid" ] && ! kill -0 "$(cat "$TEST_DIR/gc.pid")" 2>/dev/null && echo "OK: rc=$rc grandchild reaped" || echo "FAIL: grandchild check"
AGENT_RUN_DIR="$TEST_DIR" agent-run --slots 1 -- sleep 2 &
HOLD=$!
for _ in $(seq 1 40); do [ -s "$TEST_DIR/slot-1.lock" ] && break; sleep 0.05; done
AGENT_RUN_DIR="$TEST_DIR" agent-run --slots 1 --no-wait -- true; echo "no-wait rc=$? (expect 75)"
wait "$HOLD"
# Kernel flock releases immediately if agent-run itself is SIGKILLed:
AGENT_RUN_DIR="$TEST_DIR" agent-run --slots 1 -- sleep 2 &
KP=$!
for _ in $(seq 1 40); do [ -s "$TEST_DIR/slot-1.lock" ] && break; sleep 0.05; done
kill -9 "$KP"; wait "$KP" 2>/dev/null || true
AGENT_RUN_DIR="$TEST_DIR" agent-run --slots 1 --no-wait -- true && echo "OK: slot freed after SIGKILL"
rm -rf "$TEST_DIR"
```

### Register the one-line rule in active harnesses

Keep the rule to one line to minimize always-on context load; tailor the example runner and worker cap to the user's stack and P-core count:

```markdown
- Wrap heavy finite local commands (full test suites, builds) in `agent-run -- ...` (`~/.local/bin/agent-run`) to cap concurrency (auto-scaled to AC/battery), enforce a 30-minute timeout, and clean up child process groups. Skip long-running dev servers, detached containers (`docker compose up -d`), and stateful DB migrations. Cap parallel test workers (e.g., 4 on AC, 3 on battery).
```

Back up existing files and write only to harnesses the user actually uses:

- **Claude Code:** `~/.claude/CLAUDE.md`
- **Codex:** `~/.codex/AGENTS.md`
- **OpenCode:** `~/.config/opencode/AGENTS.md`
- **Cursor:** User Rules (Cursor Settings → Rules, or project `.cursor/rules/`)
- **Windsurf:** `~/.codeium/windsurf/memories/global_rules.md`
- **Zed / Cline / Roo Code / VS Code Copilot:** Check their existing user rules directory or settings before creating one.
- **Gemini CLI:** `~/.gemini/GEMINI.md`
- **Antigravity (including T3 Code Antigravity):** `~/.gemini/config/rules/agent-run.md` with frontmatter `trigger: always_on` (T3 Code symlinks `config/rules/`, not `GEMINI.md`; verify the symlink resolves when present).

### Detached-daemon caveat (`setsid`)

`agent-run` uses kernel `flock` locks (released automatically even on `SIGKILL`) and signals the child's session/process group via `os.killpg`. If `agent-run` itself is killed with `SIGKILL`, the child continues running in its own session. Daemons that call `setsid()` — notably `pg_ctl start` — also detach into a new session and survive `killpg`. Prefer:

1. Running the DB in the foreground (`postgres -D ...`) inside the test runner's process group.
2. Keeping a **dedicated throwaway test-only** Postgres cluster and creating per-run/per-worker databases via `CREATE DATABASE ... TEMPLATE` — eliminating repeated `initdb` + migration overhead across parallel agents. Only set cluster-wide `fsync=off` and `full_page_writes=off` on a dedicated throwaway cluster (a crash can corrupt every database in the cluster); on a cluster that also holds real dev data, use at most per-database/per-session `synchronous_commit=off`.

## Deduplicate overlapping MCPs and prune session logs

- **MCP servers:** Inspect existing global agent MCP configs (`~/.claude.json`, `~/.claude/settings.json`, `~/.codex/config.toml`, `~/.cursor/mcp.json`, `~/.config/opencode/opencode.json`, `~/.codeium/windsurf/mcp_config.json`, `~/.config/zed/settings.json`, or Antigravity MCP config) for duplicate servers providing the same capability — especially overlapping browser automation MCPs (`playwright`, `chrome-devtools`, `puppeteer`, `browser-use`). Each enabled server costs startup latency, context tokens, and memory. Back up the config, ask which single server to keep, and disable or remove the rest.
- **Agent session logs & state:** Check `du -sh` on `~/.claude/projects`, `~/.codex/sessions`, `~/.local/share/opencode`, and `~/.claude/state` (or hook logs). Present old/oversized logs at the Phase 3 gate rather than deleting conversation history silently.
