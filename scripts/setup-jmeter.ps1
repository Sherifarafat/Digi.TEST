<#
.SYNOPSIS
    Downloads and configures Apache JMeter and JMeter Plugins Manager locally into .tools/jmeter.
.EXAMPLE
    .\scripts\setup-jmeter.ps1
    .\scripts\setup-jmeter.ps1 -InstallWebDriverPlugin
#>
[CmdletBinding()]
param(
    [string]$JMeterVersion = "5.6.3",
    [switch]$InstallWebDriverPlugin,
    [switch]$Force
)

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
$ProjectRoot = Split-Path -Parent $PSScriptRoot
$ToolsDir = Join-Path $ProjectRoot ".tools"
$JMeterDir = Join-Path $ToolsDir "jmeter"

function Download-Fast {
    param([string]$Url, [string]$OutFile)
    $curl = Get-Command curl.exe -ErrorAction SilentlyContinue
    if ($curl) {
        & curl.exe -fL --retry 3 --connect-timeout 15 -o $OutFile $Url
        if ($LASTEXITCODE -ne 0) {
            throw "curl.exe failed with exit code $LASTEXITCODE for $Url"
        }
    } else {
        Invoke-WebRequest -Uri $Url -OutFile $OutFile -UseBasicParsing
    }
}

# Verify Java
$javaCmd = Get-Command java -ErrorAction SilentlyContinue
if (-not $javaCmd) {
    Write-Error "Java (JDK 11+ / 17 recommended) is required but was not found in PATH."
    exit 1
}
Write-Host "Found Java: $($javaCmd.Source)" -ForegroundColor Cyan
& java -version

if ((Test-Path $JMeterDir) -and (-not $Force)) {
    Write-Host "JMeter is already installed at $JMeterDir (use -Force to reinstall)." -ForegroundColor Yellow
} else {
    if (Test-Path $JMeterDir) {
        Remove-Item -Recurse -Force $JMeterDir
    }
    New-Item -ItemType Directory -Force -Path $ToolsDir | Out-Null

    $zipPath = Join-Path $ToolsDir "apache-jmeter-$JMeterVersion.zip"
    if (Test-Path $zipPath) { Remove-Item -Force $zipPath }

    $urls = @(
        "https://dlcdn.apache.org//jmeter/binaries/apache-jmeter-$JMeterVersion.zip",
        "https://archive.apache.org/dist/jmeter/binaries/apache-jmeter-$JMeterVersion.zip"
    )
    $downloaded = $false
    foreach ($u in $urls) {
        try {
            Write-Host "Downloading Apache JMeter $JMeterVersion from $u ..." -ForegroundColor Green
            Download-Fast -Url $u -OutFile $zipPath
            $downloaded = $true
            break
        } catch {
            Write-Host "Mirror failed ($u), trying next..." -ForegroundColor Yellow
        }
    }
    if (-not $downloaded) {
        Write-Error "Failed to download Apache JMeter $JMeterVersion from all mirrors."
        exit 1
    }

    Write-Host "Extracting to $ToolsDir..." -ForegroundColor Green
    $extractedDir = Join-Path $ToolsDir "apache-jmeter-$JMeterVersion"
    if (Test-Path $extractedDir) { Remove-Item -Recurse -Force $extractedDir }
    Expand-Archive -Path $zipPath -DestinationPath $ToolsDir -Force
    Rename-Item -Path $extractedDir -NewName "jmeter"
    Remove-Item -Force $zipPath
}

# Install JMeter Plugins Manager + CommandRunner (cmdrunner)
$libExt = Join-Path $JMeterDir "lib\ext"
$libDir = Join-Path $JMeterDir "lib"
$pluginsManagerJar = Join-Path $libExt "jmeter-plugins-manager.jar"
$cmdRunnerJar = Join-Path $libDir "cmdrunner-2.3.jar"

if (-not (Test-Path $pluginsManagerJar)) {
    Write-Host "Installing JMeter Plugins Manager..." -ForegroundColor Green
    Download-Fast -Url "https://jmeter-plugins.org/get/" -OutFile $pluginsManagerJar
}

if (-not (Test-Path $cmdRunnerJar)) {
    Write-Host "Installing JMeter CommandRunner (cmdrunner)..." -ForegroundColor Green
    Download-Fast -Url "https://repo1.maven.org/maven2/kg/apc/cmdrunner/2.3/cmdrunner-2.3.jar" -OutFile $cmdRunnerJar
}

# Bootstrap PluginsManagerCMD
Write-Host "Bootstrapping PluginsManagerCMD..." -ForegroundColor Cyan
& java -cp $pluginsManagerJar org.jmeterplugins.repository.PluginManagerCMDInstaller

$pluginsCmd = Join-Path $JMeterDir "bin\PluginsManagerCMD.bat"
if (Test-Path $pluginsCmd) {
    $pluginsToInstall = @("jpgc-casutg", "jpgc-graphs-basic")
    if ($InstallWebDriverPlugin) {
        $pluginsToInstall += "jpgc-webdriver"
    }
    $pluginList = $pluginsToInstall -join ","
    Write-Host "Installing JMeter plugins: $pluginList ..." -ForegroundColor Green
    & $pluginsCmd install $pluginList
}

Write-Host ""
Write-Host "JMeter $JMeterVersion setup complete!" -ForegroundColor Green
Write-Host "Executable: $(Join-Path $JMeterDir 'bin\jmeter.bat')" -ForegroundColor Cyan
Write-Host "Run a smoke test with: .\scripts\run-test.ps1 -Suite digination-browse -Env digination -Profile smoke" -ForegroundColor Cyan
