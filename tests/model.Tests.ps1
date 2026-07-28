#!/usr/bin/env pwsh

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '../src/CheckpointModel.psm1') -Force

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) {
        throw "assertion failed: $Message"
    }
}

$result = Invoke-CheckpointSimulation
Assert-True ($result.meta.lab -eq 'checkpoint-storm') 'lab name'
Assert-True ($result.strategies.Count -eq 4) 'four policies'
Assert-True (($result.strategies.key -join ',') -eq 'synchronized,bigger-disk,jittered,paced') 'policy order'

$sync = $result.strategies | Where-Object { $_.key -eq 'synchronized' }
$bigger = $result.strategies | Where-Object { $_.key -eq 'bigger-disk' }
$jittered = $result.strategies | Where-Object { $_.key -eq 'jittered' }
$paced = $result.strategies | Where-Object { $_.key -eq 'paced' }

Assert-True ($sync.max_simultaneous_checkpoints -eq 8) 'synchronized fleet'
Assert-True ($sync.max_flush_queue_mb -gt 1000) 'synchronized queue spike'
Assert-True ($sync.max_p99_ms -gt 80) 'synchronized latency breach'
Assert-True ($bigger.max_flush_queue_mb -lt $sync.max_flush_queue_mb) 'bigger disk drains sooner'
Assert-True ($bigger.max_simultaneous_checkpoints -eq 8) 'bigger disk preserves collision'
Assert-True ($jittered.max_simultaneous_checkpoints -lt $sync.max_simultaneous_checkpoints) 'jitter spreads checkpoints'
Assert-True ($jittered.max_flush_queue_mb -lt $sync.max_flush_queue_mb) 'jitter reduces queue'
Assert-True ($paced.max_flush_queue_mb -eq 0) 'pacing has no queue'
Assert-True ($paced.seconds_over_slo -eq 0) 'pacing stays below SLO'
Assert-True ($sync.timeline.Count -eq 181) 'timeline length'
Assert-True (@($sync.timeline | Where-Object { $_.p99_ms -lt 0 }).Count -eq 0) 'nonnegative latency'

$sanitized = Invoke-CheckpointSimulation @{
    shards = '999'
    duration_seconds = '90'
    checkpoint_interval_seconds = '10'
    jitter_window_seconds = '999'
    disk_throughput_mb_s = 'not-a-number'
}
Assert-True ($sanitized.parameters.shards -eq 24) 'shard bound'
Assert-True ($sanitized.parameters.duration_seconds -eq 90) 'duration input'
Assert-True ($sanitized.parameters.jitter_window_seconds -eq 10) 'jitter interval bound'
Assert-True (
    $sanitized.parameters.disk_throughput_mb_s -eq (Get-DefaultParameters).disk_throughput_mb_s
) 'invalid default'

Write-Host 'model invariants passed'
