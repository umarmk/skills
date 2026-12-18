# Containers, Runtimes, and Volumes

Use when a container runtime (Docker Desktop, OrbStack, Colima, Podman, or Rancher Desktop) is active, crash-looping, consuming large disk space, or running local database/observability stacks.

## Inspect before stopping (Phase 1)

Record every running container (plus stopped containers with `always` or `unless-stopped`) and its guest image architecture to the rollback log (bash- and zsh-safe; substitute `podman` if using Podman):

```bash
: "${LOG:?set LOG first}"
{
  echo "=== RUNNING ==="
  running=$(docker ps -q)
  [ -n "$running" ] && printf '%s\n' "$running" | xargs docker inspect --format '{{.Name}} | {{.Id}} | {{.Config.Image}} | {{.HostConfig.RestartPolicy.Name}} | {{.State.Status}} | restarts={{.RestartCount}}'
  echo "=== STOPPED AUTO-START ==="
  stopped=$(docker ps -aq -f status=exited -f status=created)
  [ -n "$stopped" ] && printf '%s\n' "$stopped" | xargs docker inspect --format '{{.Name}} | {{.Config.Image}} | {{.HostConfig.RestartPolicy.Name}}' | grep -E 'always|unless-stopped' || true
  echo "=== PLATFORMS ==="
  for cid in $(docker ps -q); do
    img=$(docker inspect --format '{{.Image}}' "$cid")
    name=$(docker inspect --format '{{.Name}}' "$cid")
    arch=$(docker image inspect --format '{{.Os}}/{{.Architecture}}' "$img" 2>/dev/null || echo "unknown")
    echo "$name | $arch"
  done
} > "$LOG/docker-rollback.txt"
```

- On Apple Silicon, a container running `linux/amd64` executes under emulation inside the Linux VM even when host Rosetta (`oahd`) shows zero processes. Heavy databases or log stores emulated in a small VM cause severe CPU burn and write stalls.
- Always compare **actual allocated** VM disk size (`du -sh`) against **logical** size (`ls -lh`). APFS sparse files compact after a clean shutdown (`osascript -e 'quit app "Docker"'`, `orb stop`, `colima stop`, `podman machine stop`); wait for VM processes to exit instead of using `kill -9`.

## Safe cleanup and runtime tuning (Phase 2)

### Safe prunes

- `docker builder prune -af` and `docker image prune -f` (dangling images only) reclaim cache without deleting tagged images or volumes.
- Inspect `docker system df -v` to see largest images, volumes, and build cache.

### Runtime settings (scale to host)

Back up the runtime config before editing. Aim for roughly half of host cores for CPU and a RAM cap that leaves ample headroom for parallel agents and unified-memory GPU apps (e.g., 4–6 GiB on 16–24 GB Macs; 8–12 GiB on 36–64 GB Macs).

- **Docker Desktop** (`~/Library/Group Containers/group.com.docker/settings-store.json`): set `Cpus`, `MemoryMiB`, `UseResourceSaver: true`, `AutoPauseTimeoutSeconds: 300`, `AutoStart: false`, `EnableDockerAI: false`, `AnalyticsEnabled: false`. Leave the `DiskSizeMiB` ceiling untouched (shrinking it can truncate or fail). Verify values persist after restart; if `EnableDockerAI` was `true`, an idle `docker-agent` helper may stay resident until reboot.
- **OrbStack:** Dynamically scales RAM/disk and idles lightly; inspect with `orb config show` and check memory/CPU caps (`orb config set memory_mib ...`, `orb config set cpu ...`) plus auto-start in preferences.
- **Colima:** Inspect `~/.colima/default/colima.yaml` (or `colima list`); prefer `vmType: vz` + `mountType: virtiofs` on Apple Silicon (`macOS 13+`), and tune `cpu`/`memory` on start.
- **Podman / Rancher Desktop:** Check `podman machine inspect` or Rancher Desktop settings (`VZ` virtualization, `virtiofs`, memory cap, auto-start off).
- **Switching runtimes:** Benchmark an alternative (e.g., OrbStack vs. Docker Desktop) only *after* fixing the workload and settling any pending OS upgrade so the comparison is fair.

### Common runaway-disk culprits & leashes

1. **Uncapped default container logs (`json-file`):** Docker keeps container stdout/stderr forever by default. Set a global daemon cap (or per-service Compose logging) to `driver: local` (or `json-file`) with `max-size: "20m"` and `max-file: "3"`. Check current largest container logs via `docker inspect --format '{{.Name}} {{.LogPath}}' $(docker ps -aq)` (inside the VM).
2. **Database WAL / AOF / journal bloat:**
   - **Postgres / MySQL:** Check `pg_wal` (unclaimed replication slots or long-running transactions) and MySQL binlogs (`expire_logs_days` / `binlog_expire_logs_seconds`).
   - **Redis / Valkey:** Check oversized `appendonly.aof` (run `BGREWRITEAOF` or disable persistence for disposable dev caches).
   - **Elasticsearch / OpenSearch / Loki:** Set index lifecycle/retention TTLs and explicit JVM heap limits (`ES_JAVA_OPTS=-Xms512m -Xmx512m`).
3. **Sparse `core` dumps:** `docker system df -v` reports *logical* bytes. Inspect huge volumes with `du -sh` vs. `ls -lh` inside a throwaway container — a `150+ GB` logical volume may be a `~1 GiB` sparse ELF core dump.
4. **Local Compose overrides (keeping tracked repos clean):** Put `restart: "no"`, log rotation, per-service `mem_limit` (summing below the VM cap), `stop_grace_period: 2m` for slow workers, and — **only on Apple Silicon (`[ "$(uname -m)" = "arm64" ]`)** — pinned `linux/arm64` digests in an untracked `compose.override.yaml` and register it in `.git/info/exclude` (so `git clean -fd` keeps it; normalize permissions to `0644`).
   - **Precedence caveat:** `compose.override.yaml` overrides a tracked `docker-compose.override.yml`; Compose prints a warning and ignores the tracked override, so carry forward any required port bindings and inform the user.
   - **Exit `137` caveat:** Some workers print shutdown messages yet hang until `SIGKILL` (exit `137`) at `stop_grace_period`. Inspect `docker inspect --format '{{.State.OOMKilled}}'` before treating exit `137` as an OOM crash.

### Example: leashing ClickHouse / observability stacks (e.g., Langfuse)

Local ClickHouse stacks commonly accumulate tens or hundreds of GiB in diagnostic `system.*_log` tables for a few MiB of actual application traces.

1. **Verify the target is local** and run queries via `docker exec` into the local ClickHouse container (never against a port-forwarded remote host). Snapshot exact row counts for every application table/view (e.g., `default.*`) and schema hash + key counts for any companion DB.
2. With explicit Phase 2 approval, truncate only diagnostic `system.*_log` tables (for tables exceeding ClickHouse's 50 GB drop guard, pass a **statement-scoped** `SETTINGS max_table_size_to_drop=<bytes_above_table_size>` rather than raising it globally) and clear oversized server logs.
3. Mount a read-only leash (`clickhouse-system-logs.xml` → `/etc/clickhouse-server/config.d/z-system-logs.xml:ro`, also listed in `.git/info/exclude`):

```xml
<clickhouse>
    <trace_log remove="remove"/><text_log remove="remove"/><part_log remove="remove"/>
    <metric_log remove="remove"/><asynchronous_metric_log remove="remove"/>
    <opentelemetry_span_log remove="remove"/><processors_profile_log remove="remove"/>
    <query_thread_log remove="remove"/><query_views_log remove="remove"/>
    <latency_log remove="remove"/><background_schedule_pool_log remove="remove"/>
    <query_metric_log remove="remove"/>
    <query_log><ttl>event_date + INTERVAL 7 DAY</ttl><flush_interval_milliseconds>60000</flush_interval_milliseconds></query_log>
    <error_log><ttl>event_date + INTERVAL 7 DAY</ttl><flush_interval_milliseconds>60000</flush_interval_milliseconds></error_log>
    <logger><level>warning</level><size>50M</size><count>3</count></logger>
    <max_server_memory_usage_to_ram_ratio>0.65</max_server_memory_usage_to_ram_ratio>
</clickhouse>
```

4. Verify application row counts and companion DB schema hash match before cleanup, after cleanup, and after a full restart, plus HTTP `200` on the web UI. Stop the stack afterward if used on demand.

## Gated deep sweep (Phase 3)

Run only on items explicitly approved by the user:

- **Old tagged images** (e.g., `≥ 14d` old and unused by any container).
- **Unused foreign-arch sub-manifests:** When `docker rmi` skips a multi-arch image index marked in use alongside an active `arm64` digest, remove only the foreign manifest: `docker image rm --platform linux/amd64 <image>`.
- **Dangling anonymous volumes and verified test-only volumes** (e.g., stale `*-test*` DB volumes), plus confirmed ELF `core` dumps inside volumes. Preserve ambiguous named volumes alongside live databases and list them in the final report.
- Quit the container runtime cleanly so the VM disk compacts, then verify actual `du -sh` size and zero lingering runtime processes.
