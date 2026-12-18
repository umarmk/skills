# Docker, Container Runtimes, and Volumes

Use when a container runtime is active, crash-looping, consuming large disk space, or running local observability/database stacks.

## Inspect before stopping (Phase 1)

Record every running container (plus stopped containers with `always` or `unless-stopped`) and its guest image architecture to the rollback log:

```bash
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

- On Apple Silicon, a container running `linux/amd64` executes under emulation inside the Linux VM even when host Rosetta (`oahd`) shows zero processes. Heavy stores (ClickHouse, Postgres, Redis) emulated on a small VM cause severe CPU burn and write stalls.
- Always compare **actual allocated** VM disk size (`du -sh`) against **logical** size (`ls -lh`). APFS sparse files shrink automatically after a clean runtime shutdown (`osascript -e 'quit app "Docker"'`), wait until VM processes exit rather than using `kill -9`.

## Safe cleanup and runtime tuning (Phase 2)

### Docker Desktop settings

Back up `~/Library/Group Containers/group.com.docker/settings-store.json` before editing. Tune conservatively while preserving the existing `DiskSizeMiB` ceiling (shrinking it can truncate or fail):

- `Cpus`: roughly half of host cores (e.g., `4` on a 10-core machine; `6` on 12–16 cores).
- `MemoryMiB`: cap with headroom for parallel agents and unified-memory GPU apps (e.g., `8192`–`12288` on 64 GB; `4096`–`6144` on 16–24 GB).
- `UseResourceSaver: true`, `AutoPauseTimeoutSeconds: 300`, `AutoStart: false`, `EnableDockerAI: false`, `AnalyticsEnabled: false`.

Verify values persist after restarting Docker Desktop. If `EnableDockerAI` was previously `true`, an idle `docker-agent` helper may stay resident until reboot.

*(For OrbStack, Colima, Podman, or Rancher Desktop, inspect the runtime's own CLI/config and VM disk; benchmark switching runtimes only **after** fixing the workload and settling any pending macOS upgrade so the comparison is fair.)*

### Safe prunes

`docker builder prune -af` and `docker image prune -f` (dangling images only) reclaim cache without deleting tagged images or volumes.

## Leashing runaway ClickHouse / observability stacks

Local tracing stacks (such as Langfuse + ClickHouse) routinely accumulate tens or hundreds of GiB in `system.trace_log`, `system.metric_log`, and `system.part_log` for a few MiB of actual application traces.

1. **Snapshot parity counts first.** Save row counts for every table/view in the application database (e.g., `default.*` in ClickHouse) plus schema hash and key counts for any companion Postgres DB.
2. **Inspect logical vs. allocated volume size.** `docker system df -v` reports logical bytes; check inside the volume with `du -sh` and `ls -lh` for sparse ELF `core` dumps (a `180+ GB` logical volume may hold only `~1 GiB` of allocated blocks).
3. **Truncate only diagnostic `system.*_log` tables.** ClickHouse refuses to drop/truncate tables over 50 GB by default; pass a **statement-scoped** `SETTINGS max_table_size_to_drop=150000000000` (never raise it globally) and rotate/clear oversized server logs.
4. **Install a permanent log leash** via an untracked read-only mount (`clickhouse-system-logs.xml` → `/etc/clickhouse-server/config.d/z-system-logs.xml:ro`):

```xml
<clickhouse>
    <trace_log remove="remove"/>
    <text_log remove="remove"/>
    <part_log remove="remove"/>
    <metric_log remove="remove"/>
    <asynchronous_metric_log remove="remove"/>
    <opentelemetry_span_log remove="remove"/>
    <processors_profile_log remove="remove"/>
    <query_thread_log remove="remove"/>
    <query_views_log remove="remove"/>
    <latency_log remove="remove"/>
    <background_schedule_pool_log remove="remove"/>
    <query_metric_log remove="remove"/>
    <query_log>
        <ttl>event_date + INTERVAL 7 DAY</ttl>
        <flush_interval_milliseconds>60000</flush_interval_milliseconds>
    </query_log>
    <error_log>
        <ttl>event_date + INTERVAL 7 DAY</ttl>
        <flush_interval_milliseconds>60000</flush_interval_milliseconds>
    </error_log>
    <logger>
        <level>warning</level>
        <size>50M</size>
        <count>3</count>
    </logger>
    <max_server_memory_usage_to_ram_ratio>0.65</max_server_memory_usage_to_ram_ratio>
</clickhouse>
```

5. **Add an untracked `compose.override.yaml`** (leaving tracked `docker-compose.yml` untouched) to set:
   - `restart: "no"` on every service
   - `logging: { driver: local, options: { max-size: "20m", max-file: "3" } }`
   - per-service `mem_limit` summing below the VM's `MemoryMiB`
   - `stop_grace_period: 2m` on slow web/worker services
   - same-release pinned `linux/arm64` digests (or `platform: linux/arm64`) for every emulated service on Apple Silicon
6. **Three Compose caveats:**
   - `compose.override.yaml` takes precedence over a tracked `docker-compose.override.yml`. Compose prints a precedence warning and ignores the tracked override, so carry forward any required bindings (e.g., `127.0.0.1:5433:5432`) and inform the user.
   - Add both untracked files to `.git/info/exclude` (not `.gitignore` if the repo is shared) so `git clean -fd` preserves them. Normalize permissions to `0644`.
   - Some Node workers print `"Shutdown complete"` yet hang until `SIGKILL` (exit `137`) when `stop_grace_period` expires. Check `docker inspect --format '{{.State.OOMKilled}}'` before calling it an OOM kill.
7. **Verify parity:** Confirm application row counts and Postgres schema hash match before cleanup, after cleanup, and after a full `docker compose down/stop` + `up -d`, plus HTTP `200` on the web endpoint. Stop the stack and quit the runtime afterward.

## Gated deep sweep (Phase 3)

Run only on items explicitly approved by the user:

- **Old tagged images** (e.g., `≥ 14d` old and unused by any container).
- **Unused foreign-arch sub-manifests:** When `docker rmi` skips an old multi-arch image index marked in use alongside an active `arm64` digest, remove only the foreign manifest: `docker image rm --platform linux/amd64 <image>`.
- **Dangling anonymous volumes and verified test-only volumes** (e.g., stale `*-postgres-test*` volumes), plus confirmed ELF `core` dumps inside data volumes. Keep ambiguous named volumes (e.g., small unknown DB volumes) alongside live databases, and list them explicitly in the final report.
- Quit the container runtime cleanly so `Docker.raw` compacts, then verify actual `du -sh` size and zero lingering runtime processes.
