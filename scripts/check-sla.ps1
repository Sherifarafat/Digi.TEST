<#
.SYNOPSIS
    Validates JMeter CSV/JTL results against SLA thresholds defined in config/sla-thresholds.json
    and prints a per-endpoint performance breakdown table.
.EXAMPLE
    .\scripts\check-sla.ps1 -JtlPath .\results\run\results.jtl -Profile smoke
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$JtlPath,

    [string]$ConfigPath = "",

    [string]$Profile = "smoke"
)

$ErrorActionPreference = "Stop"
$ProjectRoot = Split-Path -Parent $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
    $ConfigPath = Join-Path $ProjectRoot "config\sla-thresholds.json"
}

if (-not (Test-Path $JtlPath)) {
    Write-Error "JTL file not found: $JtlPath"
    exit 1
}

$slaConfig = Get-Content -Path $ConfigPath -Raw | ConvertFrom-Json
$thresholds = @{}
$slaConfig.defaults.PSObject.Properties | ForEach-Object { $thresholds[$_.Name] = [double]$_.Value }
if ($slaConfig.profiles.PSObject.Properties.Name -contains $Profile) {
    $slaConfig.profiles.$Profile.PSObject.Properties | ForEach-Object { $thresholds[$_.Name] = [double]$_.Value }
}

$allRows = @(Import-Csv -Path $JtlPath)
if ($allRows.Count -eq 0) {
    Write-Error "JTL file contains no sample rows: $JtlPath"
    exit 1
}

# Prefer real HTTP request rows (URL present) so Transaction Controller rollups are not double-counted
$httpRows = @($allRows | Where-Object { $_.URL -and $_.URL -ne "null" })
$rows = if ($httpRows.Count -gt 0) { $httpRows } else { $allRows }

function Get-Percentile {
    param([double[]]$SortedValues, [double]$Percent)
    if ($SortedValues.Count -eq 0) { return 0 }
    $idx = [math]::Ceiling(($Percent / 100.0) * $SortedValues.Count) - 1
    if ($idx -lt 0) { $idx = 0 }
    if ($idx -ge $SortedValues.Count) { $idx = $SortedValues.Count - 1 }
    return $SortedValues[$idx]
}

$elapsedList = New-Object System.Collections.Generic.List[double]
$byLabel = @{}
$minTs = [double]::MaxValue
$maxEndTs = [double]::MinValue
$errors = 0

foreach ($r in $rows) {
    $el = [double]$r.elapsed
    $ts = [double]$r.timeStamp
    $ok = ($r.success -eq "true")
    $label = $r.label

    $elapsedList.Add($el)
    if ($ts -lt $minTs) { $minTs = $ts }
    if (($ts + $el) -gt $maxEndTs) { $maxEndTs = ($ts + $el) }
    if (-not $ok) { $errors++ }

    if (-not $byLabel.ContainsKey($label)) {
        $byLabel[$label] = @{
            Values = (New-Object System.Collections.Generic.List[double])
            Errors = 0
        }
    }
    $byLabel[$label].Values.Add($el)
    if (-not $ok) { $byLabel[$label].Errors++ }
}

$totalSamples = $rows.Count
$sorted = $elapsedList.ToArray()
[Array]::Sort($sorted)

$avgMs = [math]::Round(($sorted | Measure-Object -Average).Average, 2)
$p90Ms = [math]::Round((Get-Percentile -SortedValues $sorted -Percent 90), 2)
$p95Ms = [math]::Round((Get-Percentile -SortedValues $sorted -Percent 95), 2)
$p99Ms = [math]::Round((Get-Percentile -SortedValues $sorted -Percent 99), 2)
$errorRate = [math]::Round(($errors / $totalSamples) * 100.0, 2)
$durationSec = [math]::Max(($maxEndTs - $minTs) / 1000.0, 0.001)
$throughputRps = [math]::Round($totalSamples / $durationSec, 2)

Write-Host ""
Write-Host "================ PERFORMANCE SUMMARY ($Profile) ================" -ForegroundColor Cyan
Write-Host ("HTTP Samples   : {0}" -f $totalSamples)
Write-Host ("Errors         : {0} ({1}%)" -f $errors, $errorRate)
Write-Host ("Duration       : {0} s" -f [math]::Round($durationSec, 2))
Write-Host ("Throughput     : {0} req/s" -f $throughputRps)
Write-Host ("Avg / P90      : {0} ms / {1} ms" -f $avgMs, $p90Ms)
Write-Host ("P95 / P99      : {0} ms / {1} ms" -f $p95Ms, $p99Ms)
Write-Host "================================================================" -ForegroundColor Cyan

Write-Host ""
Write-Host "Per-Endpoint Breakdown:" -ForegroundColor Cyan
$table = foreach ($k in ($byLabel.Keys | Sort-Object)) {
    $vals = $byLabel[$k].Values.ToArray()
    [Array]::Sort($vals)
    [PSCustomObject]@{
        Endpoint = $k
        Count    = $vals.Count
        Err      = $byLabel[$k].Errors
        AvgMs    = [math]::Round(($vals | Measure-Object -Average).Average, 1)
        P95Ms    = [math]::Round((Get-Percentile -SortedValues $vals -Percent 95), 1)
        MaxMs    = [math]::Round($vals[$vals.Count - 1], 1)
    }
}
$table | Format-Table -AutoSize

$failures = New-Object System.Collections.Generic.List[string]

if ($errorRate -gt $thresholds["maxErrorRatePercent"]) {
    $failures.Add("Error rate ${errorRate}% exceeded max $($thresholds['maxErrorRatePercent'])%")
}
if ($avgMs -gt $thresholds["maxAvgResponseMs"]) {
    $failures.Add("Avg response ${avgMs}ms exceeded max $($thresholds['maxAvgResponseMs'])ms")
}
if ($p90Ms -gt $thresholds["maxP90ResponseMs"]) {
    $failures.Add("P90 response ${p90Ms}ms exceeded max $($thresholds['maxP90ResponseMs'])ms")
}
if ($p95Ms -gt $thresholds["maxP95ResponseMs"]) {
    $failures.Add("P95 response ${p95Ms}ms exceeded max $($thresholds['maxP95ResponseMs'])ms")
}
if ($p99Ms -gt $thresholds["maxP99ResponseMs"]) {
    $failures.Add("P99 response ${p99Ms}ms exceeded max $($thresholds['maxP99ResponseMs'])ms")
}
if ($throughputRps -lt $thresholds["minThroughputRps"]) {
    $failures.Add("Throughput ${throughputRps} req/s fell below min $($thresholds['minThroughputRps']) req/s")
}

if ($failures.Count -gt 0) {
    Write-Host "SLA GATE FAILED:" -ForegroundColor Red
    foreach ($f in $failures) {
        Write-Host "  - $f" -ForegroundColor Red
    }
    exit 1
}

Write-Host "SLA GATE PASSED!" -ForegroundColor Green
exit 0
