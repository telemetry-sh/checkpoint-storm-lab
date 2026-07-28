#!/usr/bin/env pwsh

param(
    [switch]$Json,
    [int]$Port = 0
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'CheckpointModel.psm1') -Force

if ($Json) {
    Invoke-CheckpointSimulation | ConvertTo-Json -Depth 12
    exit 0
}

if ($Port -le 0) {
    $Port = if ($env:PORT) { [int]$env:PORT } else { 8080 }
}
$publicDirectory = if ($env:PUBLIC_DIR) {
    [IO.Path]::GetFullPath($env:PUBLIC_DIR)
}
else {
    [IO.Path]::GetFullPath((Join-Path (Get-Location) 'public'))
}

$contentTypes = @{
    '/index.html' = 'text/html; charset=utf-8'
    '/styles.css' = 'text/css; charset=utf-8'
    '/app.js' = 'text/javascript; charset=utf-8'
}

function ConvertFrom-QueryString {
    param([string]$Query)

    $values = @{}
    if ([string]::IsNullOrWhiteSpace($Query)) {
        return $values
    }
    foreach ($pair in $Query.TrimStart('?').Split('&')) {
        $parts = $pair.Split('=', 2)
        $key = [Uri]::UnescapeDataString($parts[0].Replace('+', ' '))
        $value = if ($parts.Count -gt 1) {
            [Uri]::UnescapeDataString($parts[1].Replace('+', ' '))
        }
        else {
            ''
        }
        $values[$key] = $value
    }
    $values
}

function Send-Response {
    param(
        [System.Net.HttpListenerContext]$Context,
        [int]$Status,
        [string]$ContentType,
        [string]$Body
    )

    $bytes = [Text.Encoding]::UTF8.GetBytes($Body)
    $response = $Context.Response
    $response.StatusCode = $Status
    $response.ContentType = $ContentType
    $response.Headers['Cache-Control'] = 'no-store'
    $response.Headers['Content-Security-Policy'] = "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'"
    $response.Headers['Referrer-Policy'] = 'no-referrer'
    $response.Headers['X-Content-Type-Options'] = 'nosniff'
    $response.Headers['X-Frame-Options'] = 'DENY'
    $response.Headers['Permissions-Policy'] = 'camera=(), microphone=(), geolocation=()'
    if ($Context.Request.HttpMethod -eq 'HEAD') {
        $response.ContentLength64 = 0
    }
    else {
        $response.ContentLength64 = $bytes.Length
        $response.OutputStream.Write($bytes, 0, $bytes.Length)
    }
    $response.OutputStream.Close()
}

$listener = [System.Net.HttpListener]::new()
$listener.Prefixes.Add("http://*:$Port/")
$listener.Start()
Write-Host "checkpoint-storm-lab listening on http://0.0.0.0:$Port"

try {
    while ($listener.IsListening) {
        $context = $listener.GetContext()
        try {
            $request = $context.Request
            if ($request.HttpMethod -notin @('GET', 'HEAD')) {
                $context.Response.Headers['Allow'] = 'GET, HEAD'
                Send-Response $context 405 'application/json; charset=utf-8' (
                    @{ error = 'method not allowed' } | ConvertTo-Json -Compress
                )
                continue
            }

            switch ($request.Url.AbsolutePath) {
                '/health' {
                    Send-Response $context 200 'application/json; charset=utf-8' (
                        @{ status = 'ok' } | ConvertTo-Json -Compress
                    )
                }
                '/api/simulate' {
                    $query = ConvertFrom-QueryString $request.Url.Query
                    $body = Invoke-CheckpointSimulation $query | ConvertTo-Json -Depth 12 -Compress
                    Send-Response $context 200 'application/json; charset=utf-8' $body
                }
                default {
                    $assetPath = if ($request.Url.AbsolutePath -eq '/') {
                        '/index.html'
                    }
                    else {
                        $request.Url.AbsolutePath
                    }
                    if (-not $contentTypes.ContainsKey($assetPath)) {
                        Send-Response $context 404 'application/json; charset=utf-8' (
                            @{ error = 'not found' } | ConvertTo-Json -Compress
                        )
                        continue
                    }
                    $asset = [IO.Path]::GetFullPath((Join-Path $publicDirectory $assetPath.TrimStart('/')))
                    $prefix = $publicDirectory.TrimEnd([IO.Path]::DirectorySeparatorChar) +
                        [IO.Path]::DirectorySeparatorChar
                    if (-not $asset.StartsWith($prefix, [StringComparison]::Ordinal) -or
                        -not [IO.File]::Exists($asset)) {
                        Send-Response $context 404 'application/json; charset=utf-8' (
                            @{ error = 'not found' } | ConvertTo-Json -Compress
                        )
                        continue
                    }
                    Send-Response $context 200 $contentTypes[$assetPath] ([IO.File]::ReadAllText($asset))
                }
            }
        }
        catch {
            Send-Response $context 500 'application/json; charset=utf-8' (
                @{ error = 'internal server error'; type = $_.Exception.GetType().Name } |
                    ConvertTo-Json -Compress
            )
        }
    }
}
finally {
    $listener.Stop()
    $listener.Close()
}
