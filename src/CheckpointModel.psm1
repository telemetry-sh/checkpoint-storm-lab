Set-StrictMode -Version Latest

function Get-DefaultParameters {
    [ordered]@{
        duration_seconds = 180
        shards = 8
        write_mb_s_per_shard = 18
        dirty_percent = 65
        checkpoint_interval_seconds = 30
        disk_throughput_mb_s = 500
        foreground_io_mb_s = 180
        jitter_window_seconds = 24
        latency_slo_ms = 80
    }
}

function Get-BoundedInteger {
    param(
        [hashtable]$Raw,
        [string]$Name,
        [int]$Fallback,
        [int]$Minimum,
        [int]$Maximum
    )

    if (-not $Raw.ContainsKey($Name)) {
        return $Fallback
    }
    $parsed = 0
    if (-not [int]::TryParse([string]$Raw[$Name], [ref]$parsed)) {
        return $Fallback
    }
    [Math]::Max($Minimum, [Math]::Min($Maximum, $parsed))
}

function Get-CheckpointParameters {
    param([hashtable]$Raw = @{})

    $defaults = Get-DefaultParameters
    $duration = Get-BoundedInteger $Raw 'duration_seconds' $defaults.duration_seconds 90 480
    $interval = Get-BoundedInteger $Raw 'checkpoint_interval_seconds' $defaults.checkpoint_interval_seconds 10 90

    [ordered]@{
        duration_seconds = $duration
        shards = Get-BoundedInteger $Raw 'shards' $defaults.shards 2 24
        write_mb_s_per_shard = Get-BoundedInteger $Raw 'write_mb_s_per_shard' $defaults.write_mb_s_per_shard 2 80
        dirty_percent = Get-BoundedInteger $Raw 'dirty_percent' $defaults.dirty_percent 20 95
        checkpoint_interval_seconds = $interval
        disk_throughput_mb_s = Get-BoundedInteger $Raw 'disk_throughput_mb_s' $defaults.disk_throughput_mb_s 150 2000
        foreground_io_mb_s = Get-BoundedInteger $Raw 'foreground_io_mb_s' $defaults.foreground_io_mb_s 20 800
        jitter_window_seconds = Get-BoundedInteger $Raw 'jitter_window_seconds' $defaults.jitter_window_seconds 4 $interval
        latency_slo_ms = Get-BoundedInteger $Raw 'latency_slo_ms' $defaults.latency_slo_ms 30 250
    }
}

function Get-PolicyDefinitions {
    @(
        [ordered]@{
            key = 'synchronized'
            label = 'Synchronized'
            eyebrow = 'same timer · every shard'
            description = 'All shards hand their dirty pages to storage on the same second.'
            mode = 'synchronized'
            capacity_multiplier = 1.0
            state = 'critical'
        }
        [ordered]@{
            key = 'bigger-disk'
            label = '1.8× disk'
            eyebrow = 'capacity without coordination'
            description = 'Faster storage shortens each burst but preserves its synchronized shape.'
            mode = 'synchronized'
            capacity_multiplier = 1.8
            state = 'expensive'
        }
        [ordered]@{
            key = 'jittered'
            label = 'Jittered boundaries'
            eyebrow = 'same work · different phase'
            description = 'Checkpoint phases are spread deterministically across the fleet.'
            mode = 'jittered'
            capacity_multiplier = 1.0
            state = 'stable'
        }
        [ordered]@{
            key = 'paced'
            label = 'Continuous pacing'
            eyebrow = 'flush at the write rate'
            description = 'Dirty pages drain continuously; checkpoints become metadata boundaries.'
            mode = 'paced'
            capacity_multiplier = 1.0
            state = 'smooth'
        }
    )
}

function Invoke-PolicySimulation {
    param(
        [System.Collections.IDictionary]$Parameters,
        [System.Collections.IDictionary]$Policy
    )

    $duration = [int]$Parameters.duration_seconds
    $shards = [int]$Parameters.shards
    $interval = [int]$Parameters.checkpoint_interval_seconds
    $dirtyPerSecond = [double]$shards * [double]$Parameters.write_mb_s_per_shard *
        ([double]$Parameters.dirty_percent / 100.0)
    $dirtyPerShardInterval = $dirtyPerSecond * $interval / $shards
    $diskCapacity = [double]$Parameters.disk_throughput_mb_s * [double]$Policy.capacity_multiplier
    $foregroundIo = [double]$Parameters.foreground_io_mb_s
    $backgroundCapacity = [Math]::Max(0.0, $diskCapacity - $foregroundIo)

    $dirtyMb = 0.0
    $queueMb = 0.0
    $totalFlushedMb = 0.0
    $diskUtilizationSum = 0.0
    $maxQueueMb = 0.0
    $maxDirtyMb = 0.0
    $maxWalMb = 0.0
    $maxP99Ms = 0.0
    $maxSimultaneous = 0
    $secondsOverSlo = 0
    $checkpoints = 0
    $timeline = [System.Collections.Generic.List[object]]::new()
    $events = [System.Collections.Generic.List[object]]::new()

    for ($second = 0; $second -le $duration; $second++) {
        $dirtyMb += $dirtyPerSecond
        $triggeredShards = 0
        $capturedMb = 0.0

        switch ([string]$Policy.mode) {
            'synchronized' {
                if ($second -gt 0 -and $second % $interval -eq 0) {
                    $triggeredShards = $shards
                    $capturedMb = $dirtyMb
                    $dirtyMb = 0.0
                    $checkpoints += $shards
                    if ($events.Count -lt 20) {
                        $events.Add([ordered]@{
                            second = $second
                            kind = 'barrier'
                            message = "$shards shards entered checkpoint together"
                        })
                    }
                }
            }
            'jittered' {
                for ($shard = 0; $shard -lt $shards; $shard++) {
                    $offset = [Math]::Floor(($shard * [double]$Parameters.jitter_window_seconds) / $shards)
                    $firstDue = [Math]::Max(1, [int]$offset)
                    if ($second -ge $firstDue -and (($second - $firstDue) % $interval) -eq 0) {
                        $triggeredShards++
                    }
                }
                if ($triggeredShards -gt 0) {
                    $capturedMb = [Math]::Min($dirtyMb, $dirtyPerShardInterval * $triggeredShards)
                    $dirtyMb -= $capturedMb
                    $checkpoints += $triggeredShards
                    if ($events.Count -lt 20) {
                        $events.Add([ordered]@{
                            second = $second
                            kind = 'phase'
                            message = "$triggeredShards shard checkpoint crossed its phase"
                        })
                    }
                }
            }
            'paced' {
                $capturedMb = [Math]::Min($dirtyMb, $dirtyPerSecond * 1.08)
                $dirtyMb -= $capturedMb
                if ($second -gt 0 -and $second % $interval -eq 0) {
                    $checkpoints += $shards
                    if ($events.Count -lt 20) {
                        $events.Add([ordered]@{
                            second = $second
                            kind = 'boundary'
                            message = 'checkpoint advanced without a flush burst'
                        })
                    }
                }
                $triggeredShards = [Math]::Min($shards, [Math]::Max(1, [Math]::Ceiling($capturedMb / [Math]::Max(1.0, $dirtyPerShardInterval))))
            }
        }

        $queueMb += $capturedMb
        $queueBeforeDrain = $queueMb
        $flushedMb = [Math]::Min($queueMb, $backgroundCapacity)
        $queueMb = [Math]::Max(0.0, $queueMb - $flushedMb)
        $totalFlushedMb += $flushedMb

        $activeShards = $triggeredShards
        if ($queueMb -gt 0.01) {
            if ($Policy.mode -eq 'synchronized') {
                $activeShards = [Math]::Max($activeShards, [Math]::Min($shards,
                    [Math]::Ceiling($queueMb / [Math]::Max(1.0, $dirtyPerShardInterval))))
            }
            elseif ($Policy.mode -eq 'jittered') {
                $activeShards = [Math]::Max(1, $activeShards)
            }
        }

        $diskUsed = [Math]::Min($diskCapacity, $foregroundIo + $flushedMb)
        $utilization = 100.0 * $diskUsed / [Math]::Max(1.0, $diskCapacity)
        $queuePressure = $queueMb / [Math]::Max(1.0, $diskCapacity)
        $p99Ms = 14.0 + 34.0 * [Math]::Pow($utilization / 100.0, 3.0) +
            42.0 * [Math]::Pow($queuePressure, 1.35)
        $walMb = 0.72 * ($dirtyMb + $queueMb)

        if ($p99Ms -gt [double]$Parameters.latency_slo_ms) {
            $secondsOverSlo++
        }
        $maxQueueMb = [Math]::Max($maxQueueMb, $queueMb)
        $maxDirtyMb = [Math]::Max($maxDirtyMb, $dirtyMb)
        $maxWalMb = [Math]::Max($maxWalMb, $walMb)
        $maxP99Ms = [Math]::Max($maxP99Ms, $p99Ms)
        $maxSimultaneous = [Math]::Max($maxSimultaneous, $activeShards)
        $diskUtilizationSum += $utilization

        $timeline.Add([ordered]@{
            second = $second
            dirty_mb = [Math]::Round($dirtyMb, 1)
            flush_queue_mb = [Math]::Round($queueMb, 1)
            flush_mb_s = [Math]::Round($flushedMb, 1)
            disk_util_percent = [Math]::Round($utilization, 1)
            p99_ms = [Math]::Round($p99Ms, 1)
            wal_retained_mb = [Math]::Round($walMb, 1)
            checkpointing_shards = [int]$activeShards
            captured_mb = [Math]::Round($capturedMb, 1)
            queue_before_drain_mb = [Math]::Round($queueBeforeDrain, 1)
        })
    }

    $note = switch ([string]$Policy.mode) {
        'jittered' {
            'Phase offsets flatten demand without changing checkpoint volume.'
        }
        'paced' {
            'The same dirty bytes drain continuously, leaving no recovery queue.'
        }
        default {
            if ($Policy.key -eq 'bigger-disk') {
                'More capacity shortens the stall; every shard still collides on the same boundary.'
            }
            else {
                'Average throughput looks affordable while synchronized one-second demand saturates storage.'
            }
        }
    }

    [ordered]@{
        key = $Policy.key
        label = $Policy.label
        eyebrow = $Policy.eyebrow
        description = $Policy.description
        state = $Policy.state
        average_disk_util_percent = [Math]::Round($diskUtilizationSum / ($duration + 1), 1)
        max_flush_queue_mb = [Math]::Round($maxQueueMb, 1)
        max_dirty_mb = [Math]::Round($maxDirtyMb, 1)
        max_wal_retained_mb = [Math]::Round($maxWalMb, 1)
        max_p99_ms = [Math]::Round($maxP99Ms, 1)
        seconds_over_slo = $secondsOverSlo
        max_simultaneous_checkpoints = $maxSimultaneous
        checkpoints = $checkpoints
        total_flushed_mb = [Math]::Round($totalFlushedMb, 1)
        note = $note
        events = $events.ToArray()
        timeline = $timeline.ToArray()
    }
}

function Invoke-CheckpointSimulation {
    param([hashtable]$Raw = @{})

    $parameters = Get-CheckpointParameters $Raw
    $strategies = @(
        foreach ($policy in Get-PolicyDefinitions) {
            Invoke-PolicySimulation $parameters $policy
        }
    )
    $synchronized = $strategies | Where-Object { $_.key -eq 'synchronized' }
    $paced = $strategies | Where-Object { $_.key -eq 'paced' }

    [ordered]@{
        meta = [ordered]@{
            lab = 'checkpoint-storm'
            model = 'deterministic'
            language = 'PowerShell'
            generated_at = 'synthetic'
        }
        parameters = $parameters
        diagnosis = [ordered]@{
            synchronized_peak_queue_mb = $synchronized.max_flush_queue_mb
            synchronized_peak_p99_ms = $synchronized.max_p99_ms
            paced_peak_queue_mb = $paced.max_flush_queue_mb
            latency_seconds_saved = $synchronized.seconds_over_slo - $paced.seconds_over_slo
            lesson = 'Average throughput hides when every shard asks for it.'
        }
        strategies = $strategies
    }
}

Export-ModuleMember -Function Get-DefaultParameters, Get-CheckpointParameters, Invoke-CheckpointSimulation
