<#
.SYNOPSIS
    Runs an Apache JMeter performance test plan, generates an HTML Dashboard Report, and validates SLA thresholds.
.EXAMPLE
    .\scripts\run-test.ps1 -Suite digination-browse -Env digination -Profile smoke -OpenReport
    .\scripts\run-test.ps1 -Suite digination-upload -Env digination -Profile smoke -UploadFile sample-1mb.pdf
    .\scripts\run-test.ps1 -Suite digination-admin -Env digination -Profile smoke
    .\scripts\run-test.ps1 -Suite digination-full -Env digination -Profile load -EnableMonitoring -OpenReport
    .\scripts\run-test.ps1 -Suite digination-browse -Env digination -Gui
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$Suite = "digination-browse",

    [ValidateSet("digination", "dev", "staging", "prod")]
    [string]$Env = "digination",

    [ValidateSet("smoke", "load", "stress", "soak", "spike")]
    [string]$Profile = "smoke",

    [int]$Threads = 0,
    [int]$Rampup = 0,
    [int]$Duration = 0,

    [string]$UploadFile = "",
    [string]$AuditMaxItems = "",

    [string]$Heap = "-Xms1g -Xmx2g -XX:MaxMetaspaceSize=256m",

    [switch]$SkipMetadata,
    [switch]$EnableMonitoring,
    [switch]$SkipSla,
    [switch]$OpenReport,
    [switch]$Gui
)

$ErrorActionPreference = "Stop"
$ProjectRoot = Split-Path -Parent $PSScriptRoot

# 1. Resolve JMeter executable (prefer local .tools/jmeter, fallback to PATH)
$localJMeter = Join-Path $ProjectRoot ".tools\jmeter\bin\jmeter.bat"
if (Test-Path $localJMeter) {
    $JMeterBin = $localJMeter
} else {
    $cmd = Get-Command jmeter -ErrorAction SilentlyContinue
    if ($cmd) {
        $JMeterBin = $cmd.Source
    } else {
        Write-Error "Apache JMeter not found! Run '.\scripts\setup-jmeter.ps1' first or add JMeter to PATH."
        exit 1
    }
}

# 2. Resolve test plan path
$suiteMap = @{
    "digination-browse"   = "tests\digination\digination-ecm-browse.jmx"
    "digination-upload"   = "tests\digination\digination-ecm-upload-download.jmx"
    "digination-admin"    = "tests\digination\digination-admin-load.jmx"
    "digination-doctypes" = "tests\digination\digination-document-types.jmx"
    "digination-full"     = "tests\digination\digination-full-suite.jmx"
    "rest"                = "tests\api\rest-api-load.jmx"
    "graphql"             = "tests\api\graphql-api-load.jmx"
    "web"                 = "tests\web\web-ui-flow.jmx"
    "webdriver"           = "tests\web\webdriver-browser-flow.jmx"
}

if ($suiteMap.ContainsKey($Suite.ToLower())) {
    $TestPlan = Join-Path $ProjectRoot $suiteMap[$Suite.ToLower()]
    $SuiteName = $Suite.ToLower()
} elseif (Test-Path $Suite) {
    $TestPlan = (Resolve-Path $Suite).Path
    $SuiteName = [System.IO.Path]::GetFileNameWithoutExtension($TestPlan)
} else {
    Write-Error "Unknown suite '$Suite'. Use one of: $($suiteMap.Keys -join ', '), or a valid .jmx path."
    exit 1
}

$EnvProps     = Join-Path $ProjectRoot "config\environments\$Env.properties"
$ProfileProps = Join-Path $ProjectRoot "config\profiles\$Profile.properties"
$UserProps    = Join-Path $ProjectRoot "config\user.properties"
$DataDir      = (Join-Path $ProjectRoot "data") -replace '\\', '/'

# Load optional .env file into process environment
$dotEnvPath = Join-Path $ProjectRoot ".env"
if (Test-Path $dotEnvPath) {
    Get-Content $dotEnvPath | ForEach-Object {
        if ($_ -match '^\s*([^#][^=]+)=(.*)$') {
            [System.Environment]::SetEnvironmentVariable($matches[1].Trim(), $matches[2].Trim(), "Process")
        }
    }
}

# Open GUI mode if requested
if ($Gui) {
    Write-Host "Launching JMeter GUI for $TestPlan ..." -ForegroundColor Cyan
    & $JMeterBin -t $TestPlan -q $UserProps -q $EnvProps -q $ProfileProps "-Jdata.dir=$DataDir"
    exit $LASTEXITCODE
}

# 3. Prepare output directories
$Timestamp     = Get-Date -Format "yyyyMMdd_HHmmss"
$RunId         = "${SuiteName}_${Env}_${Profile}_${Timestamp}"
$ResultsDir    = Join-Path $ProjectRoot "results\$RunId"
$ReportsParent = Join-Path $ProjectRoot "reports"
$ReportDir     = Join-Path $ReportsParent $RunId
$LogsDir       = Join-Path $ProjectRoot "logs"

New-Item -ItemType Directory -Force -Path $ResultsDir, $ReportsParent, $LogsDir | Out-Null
$JtlFile = Join-Path $ResultsDir "results.jtl"
$LogFile = Join-Path $LogsDir "$RunId.log"

# 4. Optionally enable InfluxDB Backend Listener in a temp JMX copy
$EffectivePlan = $TestPlan
if ($EnableMonitoring) {
    $TempPlan = Join-Path $ResultsDir "effective-plan.jmx"
    $rawXml = Get-Content -Path $TestPlan -Raw
    $patchedXml = $rawXml -replace 'testname="InfluxDB v2 Backend Listener" enabled="false"', 'testname="InfluxDB v2 Backend Listener" enabled="true"'
    Set-Content -Path $TempPlan -Value $patchedXml -Encoding UTF8
    $EffectivePlan = $TempPlan
    Write-Host "Live InfluxDB v2 Backend Listener ENABLED for this run." -ForegroundColor Magenta
}

# 5. Assemble JMeter CLI arguments
$jmeterArgs = @(
    "-n",
    "-t", $EffectivePlan,
    "-q", $UserProps,
    "-q", $EnvProps,
    "-q", $ProfileProps,
    "-l", $JtlFile,
    "-j", $LogFile,
    "-e",
    "-o", $ReportDir,
    "-Jdata.dir=$DataDir",
    "-Jenv=$Env",
    "-Jprofile=$Profile",
    "-Jtest.title=$RunId"
)

if ($env:API_AUTH_TOKEN)    { $jmeterArgs += "-Jauth.token=$($env:API_AUTH_TOKEN)" }
if ($env:INFLUXDB_INIT_TOKEN) { $jmeterArgs += "-Jinfluxdb.token=$($env:INFLUXDB_INIT_TOKEN)" }
if ($Threads -gt 0)         { $jmeterArgs += "-Jthreads=$Threads" }
if ($Rampup -gt 0)          { $jmeterArgs += "-Jrampup=$Rampup" }
if ($Duration -gt 0)        { $jmeterArgs += "-Jduration=$Duration" }
if ($UploadFile)            { $jmeterArgs += "-Jupload.sample.file=$UploadFile" }
if ($AuditMaxItems)         { $jmeterArgs += "-Jaudit.max.items=$AuditMaxItems" }
if ($SkipMetadata)          { $jmeterArgs += "-Jinclude.metadata=false" }

$env:HEAP = $Heap

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host " Apache JMeter Performance Run" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host " Run ID     : $RunId"
Write-Host " Test Plan  : $TestPlan"
Write-Host " Environment: $Env"
Write-Host " Profile    : $Profile"
Write-Host " JTL Output : $JtlFile"
Write-Host " HTML Report: $ReportDir\index.html"
Write-Host "============================================================" -ForegroundColor Cyan

$null | & $JMeterBin @jmeterArgs
$jmeterExit = $LASTEXITCODE

if ($jmeterExit -ne 0) {
    Write-Error "JMeter exited with non-zero code: $jmeterExit. Check log: $LogFile"
    exit $jmeterExit
}

Write-Host ""
Write-Host "HTML Dashboard Report generated at: $ReportDir\index.html" -ForegroundColor Green

if ($OpenReport -and (Test-Path (Join-Path $ReportDir "index.html"))) {
    Start-Process (Join-Path $ReportDir "index.html")
}

# 6. Evaluate SLA thresholds
if (-not $SkipSla) {
    Write-Host ""
    Write-Host "Evaluating Performance SLA Thresholds..." -ForegroundColor Cyan
    $slaScript = Join-Path $PSScriptRoot "check-sla.ps1"
    & $slaScript -JtlPath $JtlFile -Profile $Profile
    exit $LASTEXITCODE
}
