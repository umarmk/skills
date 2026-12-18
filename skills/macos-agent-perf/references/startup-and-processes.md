# Startup Services, Orphaned Processes, and Memory Hogs

Use when the baseline shows many LaunchAgents, idle background services, zombie language servers (LSPs), stray headless browsers, Electron app sprawl, or local LLM models pinned in unified memory.

## Startup and background services

Inspect auto-starting background items before disabling anything:

```bash
ls -la "$HOME/Library/LaunchAgents" /Library/LaunchAgents 2>/dev/null || true
command -v brew >/dev/null && brew services list || true
# macOS Login Items & Background Items (macOS 13+):
sfltool dumpbtm 2>/dev/null | grep -E 'Name:|URL:|Disposition:' | head -n 60 || true
```

Common bloat: forgotten database/broker services left running via Homebrew (`postgresql`, `redis`, `mysql`, `mongodb-community`, `elasticsearch`), updater daemons for uninstalled apps, old VPN agents, and unused cloud-sync clients.

- **Homebrew services (Phase 2/3, gated):** `brew services stop <name>` stops and removes its auto-start plist without deleting data. Record the stopped list in the rollback log.
- **User LaunchAgents (Phase 3, gated):** Copy the `.plist` to `"$LOG/"` before disabling (`: "${LOG:?set LOG first}"`), validate `[ -f "$PLIST" ] || exit 1`, extract the plist `Label` (e.g., `LABEL=$(plutil -extract Label raw "$PLIST")`), and disable persistently before stopping — using the `gui/<uid>/<label>` form so an empty variable can never reduce to a domain-only `bootout gui/<uid>`:
  ```bash
  [ -n "$LABEL" ] || exit 1
  launchctl disable "gui/$(id -u)/$LABEL"
  launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
  ```
- **App Login Items:** Point the user to **System Settings → General → Login Items & Extensions** to toggle app-bundled items cleanly.

## Zombie LSPs, test workers, and headless browsers

Parallel agents across multiple worktrees frequently leave behind orphaned helper processes even after the agent or editor closes:

- **Language servers:** `tsserver`, `pyright`, `basedpyright`, `rust-analyzer`, `clangd`, `gopls`, `jdtls`, `eslint_d` (each can consume 1–8+ GiB per worktree).
- **Headless browsers & MCP bridges:** `chrome-headless-shell`, `chromium`, `playwright`, `puppeteer`, `chromedriver`, `geckodriver`, `chrome-devtools-mcp`, and stray browser `crashpad_handler` trees.
- **Test runners & ephemeral DBs:** `pytest`, `vitest`, `jest`, `cargo-test`, `go test`, and temporary `postgres`/`redis`/`mongod` clusters under `/tmp`.

Check parent PIDs, elapsed time, and `cwd` before signaling:

```bash
ps -axo pid,ppid,%cpu,rss,etime,args | grep -iE 'tsserver|pyright|rust-analyzer|clangd|gopls|jdtls|chrome-headless|chromedriver|playwright|pytest|vitest|jest|postgres|redis|crashpad' | grep -v grep
```

- A `ppid` of `1` with multi-hour/multi-day `etime` **also matches legitimate `launchd` and `brew services` daemons** (such as managed Postgres or Redis). Always exclude PIDs listed in `launchctl list` and `brew services list`, confirm `cwd` via `lsof -a -p <pid> -d cwd`, and require explicit user approval before stopping *any* database process.
- For ephemeral PostgreSQL clusters, verify zero active queries in `pg_stat_activity` first, then run `pg_ctl -D <data_dir> -m fast stop`.
- For stray `crashpad_handler` processes, confirm the owning `.app` is closed (`pgrep -if "<AppName>.app"`).
- Send `SIGINT`/`SIGTERM` first; escalate to `SIGKILL` only if a non-database process remains alive after a grace window.

## Local LLM servers and unified memory

On Apple Silicon, CPU and GPU share unified memory. A single loaded local model (or an uncapped context window) can silently pin 10–48 GiB and push the OS into swap.

- **Ollama:** `ollama ps` lists loaded models and expiry. Unload idle models with `ollama stop <model>`. For on-demand usage, tune `OLLAMA_KEEP_ALIVE` (e.g., `5m`) and avoid leaving auto-start on if rarely used.
- **LM Studio / `llama-server` / MLX / vLLM:** Check `TOP 10 RSS` and `TOP 12 PROCESS FAMILIES BY TOTAL RSS` in the baseline; report loaded size and ask before unloading/quitting.
- **Multi-workload reminder:** Large local models and heavy GPU workloads (3D/Blender, video renders, local diffusion) compete for the same unified memory pool — advise against running both simultaneously near the RAM limit.

## Browser and Electron sprawl

When `TOP 12 PROCESS FAMILIES BY TOTAL RSS` shows browsers or multiple Electron apps (Chrome/Arc/Brave + multiple IDEs such as VS Code, Cursor, Windsurf + Slack/Discord/Notion) dominating RSS:

- Report the grouped process count and total GiB (never kill the user's browser or editor without explicit permission).
- Suggest high-leverage, zero-disruption habits: browser Memory Saver / tab suspension, keeping one primary IDE open instead of three across worktrees, and moving lightweight web apps out of separate Electron wrappers.
