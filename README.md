# Checkpoint Storm Lab

An interactive observability experiment about periodic storage stalls that hide
behind a healthy average-throughput graph.

Eight shards write steadily to one storage device. Each shard accumulates dirty pages,
then submits them at the same thirty-second checkpoint boundary. The disk has enough
bandwidth for the average workload, but the synchronized one-second demand fills an
I/O queue, retains WAL, and pushes request latency far beyond its SLO.

The deterministic model and HTTP server are written in **PowerShell**, adding a
cross-platform operations language to the
[telemetry.sh labs](https://github.com/telemetry-sh). The interactive client uses
dependency-free HTML, CSS, and JavaScript.

## The four flush policies

- **Synchronized** is the control. Every shard submits its dirty generation on the
  same checkpoint second.
- **1.8× disk** adds storage bandwidth without changing checkpoint phase. The queue
  drains faster, but the collision remains.
- **Jittered boundaries** spreads shard checkpoint phases across a deterministic
  window while preserving the same work and interval.
- **Continuous pacing** drains dirty pages near the write rate, turning checkpoints
  into metadata boundaries instead of bulk-flush events.

Every policy sees the same application writes, dirty-page production, foreground
I/O, and storage device. The experiment reports dirty bytes, queued flush bytes,
checkpoint concurrency, retained WAL, disk utilization, request p99, and seconds over
the latency SLO.

## Run it

Requirements:

- PowerShell 7.5 or newer
- `jq`, `curl`, and Node.js for checks

```sh
make run
```

Open <http://localhost:8080>. Moving a control recomputes all four policies through
the PowerShell API.

Run the native suite:

```sh
make check
```

Or run the production container:

```sh
docker build -t checkpoint-storm-lab .
docker run --rm -p 8080:8080 checkpoint-storm-lab
```

The Alpine-based production image uses Microsoft's PowerShell container and runs as
the unprivileged `lab` user.

## Query the model

```sh
curl --silent \
  'http://localhost:8080/api/simulate?shards=8&write_mb_s_per_shard=18&checkpoint_interval_seconds=30' |
  jq '.strategies[] | {
    label,
    average_disk_util_percent,
    max_flush_queue_mb,
    max_wal_retained_mb,
    max_p99_ms,
    seconds_over_slo,
    max_simultaneous_checkpoints
  }'
```

For a machine-readable default run without starting the server:

```sh
pwsh -NoLogo -NoProfile -File src/server.ps1 -Json | jq
```

## What to look for

The default workload generates 93.6 MB of dirty pages per second across eight shards.
The device provides 500 MB/s while foreground reads and WAL consume 180 MB/s.

1. **The synchronized policy averages only 52% disk utilization.** That healthy
   rollup coexists with a 2.5 GB flush queue and request p99 above 400 ms.
2. **Every shard crosses the same boundary.** Checkpoint concurrency reaches eight
   even though the shards are otherwise independent.
3. **A 1.8× disk shortens the incident but does not change its cause.** The one-second
   collision remains and still breaches the latency SLO.
4. **Jitter preserves checkpoint volume while changing its phase.** Peak concurrency
   falls to one, the queue nearly disappears, and p99 remains below 50 ms.
5. **Continuous pacing eliminates the recovery queue.** Dirty work drains as it is
   created, leaving no periodic storage debt.

Increase shard count, write rate, or dirty percentage to increase deferred work.
Shorten the checkpoint interval to change pulse frequency. Change the jitter window
to see when staggered phases begin colliding again.

## Why telemetry.sh

No single storage graph proves a checkpoint storm:

- application write rate and dirty-page share establish deferred work;
- checkpoint starts by shard reveal a shared phase;
- flush bandwidth shows service rate, not queued demand;
- queue bytes and age show pressure carried into later seconds;
- retained WAL exposes incomplete checkpoint progress;
- request p99 connects the storage pulse to user impact;
- one-second resolution preserves the event that a five-minute average erases.

telemetry.sh makes application latency, database checkpoints, per-shard phase, WAL,
and device queues queryable in one investigation. Instead of buying a faster disk
from an average-utilization graph, an operator can align every checkpoint start with
the queue pulse, WAL retention, and the exact latency seconds users experienced.

## Project structure

```text
src/CheckpointModel.psm1 deterministic dirty-page and storage-queue model
src/server.ps1           PowerShell HTTP server, API, static assets, and CLI
public/                  responsive interactive investigation
tests/model.Tests.ps1    model and parameter invariants
tests/http-test.sh       API, assets, methods, and security headers
tests/container-test.sh  production image, CLI, user, and health checks
.github/workflows/ci.yml
```

## Safety

The workload is synthetic. It does not connect to a database, trigger checkpoints,
write to a disk, need credentials, or ingest telemetry.

## References

- [PostgreSQL WAL checkpoint configuration](https://www.postgresql.org/docs/current/wal-configuration.html)
- [PostgreSQL cumulative statistics](https://www.postgresql.org/docs/current/monitoring-stats.html)
- [PowerShell `ConvertTo-Json`](https://learn.microsoft.com/powershell/module/microsoft.powershell.utility/convertto-json?view=powershell-7.6)

## License

[MIT](LICENSE)
