<#
.SYNOPSIS
  Server Stats installer for Windows (PowerShell).

.DESCRIPTION
  Detects Windows and checks the pre-requirements for Server Stats:
  Git, a web server (IIS), and PHP 8.0+ with shell_exec. Node.js is not required.
  Each missing pre-requirement is explained and offered for install (latest stable
  from winget/Chocolatey); when something is already installed, a newer stable
  version is checked and an optional upgrade is offered.
  Then it downloads the latest app from GitHub into <web root>\server-stats.

  Note: Server Stats collects Linux-only data (/proc, df, dpkg/apt, systemd).
  On Windows the files can be served for preview/testing, but most dashboard
  panels stay empty. For real stats, install on a Linux server with INSTALL.sh.

.PARAMETER Yes
  Accept all install/upgrade prompts non-interactively.

.PARAMETER DryRun
  Show what would happen without changing anything.

.PARAMETER WebRoot
  Override the web server document root (default: IIS site root, usually C:\inetpub\wwwroot).

.PARAMETER NoAuth
  Do not configure HTTP Basic Auth.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\INSTALL.ps1
  powershell -ExecutionPolicy Bypass -File .\INSTALL.ps1 -DryRun
#>
[CmdletBinding()]
param(
    [switch]$Yes,
    [switch]$DryRun,
    [string]$WebRoot = "",
    [switch]$NoAuth
)

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"

$RepoUrl = "https://github.com/bumpper/Server-Stats.git"
$AppName = "Server Stats"
$AppSlug = "server-stats"
$MinPhp = [version]"8.0.0"
$script:InstalledVersion = ""
$script:PhpExe = $null

try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }

function Write-Step([string]$Message) {
    Write-Host ""
    Write-Host "== $Message ==" -ForegroundColor Cyan
}
function Write-Ok([string]$Message) { Write-Host $Message -ForegroundColor Green }
function Write-Warn2([string]$Message) { Write-Host $Message -ForegroundColor Yellow }
function Write-Fail([string]$Message) {
    Write-Host $Message -ForegroundColor Red
    exit 1
}

function Ask-YesNo([string]$Question, [bool]$Default) {
    if ($Yes) { return $true }
    if ($DryRun) {
        Write-Host ("  [dry-run] would ask: {0} (default {1})" -f $Question, $(if ($Default) { "yes" } else { "no" }))
        return $Default
    }
    $suffix = if ($Default) { "[Y/n]" } else { "[y/N]" }
    while ($true) {
        $ans = Read-Host "$Question $suffix"
        if ([string]::IsNullOrWhiteSpace($ans)) { return $Default }
        switch ($ans.Trim().ToLowerInvariant()) {
            "y" { return $true }
            "yes" { return $true }
            "n" { return $false }
            "no" { return $false }
            default { Write-Host "Please answer y or n." }
        }
    }
}

function Test-IsAdmin {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        $p = New-Object Security.Principal.WindowsPrincipal($id)
        return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

function Test-CommandExists([string]$Name) {
    return [bool](Get-Command $Name -ErrorAction SilentlyContinue)
}

function Invoke-StepCommand([string]$FilePath, [string[]]$Arguments, [string]$Display) {
    if ($DryRun) {
        Write-Host ("  [dry-run] would run: {0} {1}" -f $FilePath, ($Arguments -join " "))
        return 0
    }
    Write-Host ("  Running: {0} {1}" -f $FilePath, ($Arguments -join " "))
    try {
        & $FilePath @Arguments
        return $LASTEXITCODE
    } catch {
        Write-Warn2 ("  Command failed: {0}" -f $_.Exception.Message)
        return 1
    }
}

function ConvertTo-SemVer([string]$Text) {
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    if ($Text -match '(\d+)\.(\d+)\.(\d+)') {
        return [version]("{0}.{1}.{2}" -f $Matches[1], $Matches[2], $Matches[3])
    }
    if ($Text -match '(\d+)\.(\d+)') {
        return [version]("{0}.{1}.0" -f $Matches[1], $Matches[2])
    }
    return $null
}

function Compare-SemVer([version]$A, [version]$B) {
    return $A.CompareTo($B)
}

function Update-SessionPath {
    try {
        $m = [Environment]::GetEnvironmentVariable("Path", "Machine")
        $u = [Environment]::GetEnvironmentVariable("Path", "User")
        $parts = @()
        if ($m) { $parts += $m }
        if ($u) { $parts += $u }
        if ($parts.Count -gt 0) { $env:Path = $parts -join ";" }
    } catch { }
}

# --------------------------------------------------------------------- Git
function Get-GitExe {
    $cmd = Get-Command git -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    foreach ($p in @(
            (Join-Path $env:ProgramFiles "Git\cmd\git.exe"),
            (Join-Path ${env:ProgramFiles(x86)} "Git\cmd\git.exe"),
            (Join-Path $env:LOCALAPPDATA "Programs\Git\cmd\git.exe"))) {
        if ($p -and (Test-Path $p)) { return $p }
    }
    return $null
}

function Get-GitVersion([string]$GitExe) {
    try {
        $out = & $GitExe --version 2>$null | Select-Object -First 1
        return ConvertTo-SemVer ([string]$out)
    } catch { return $null }
}

function Get-LatestGitVersion {
    try {
        $r = Invoke-RestMethod -Uri "https://api.github.com/repos/git-for-windows/git/releases/latest" -Headers @{ "User-Agent" = "server-stats-installer" } -TimeoutSec 12
        return ConvertTo-SemVer ([string]$r.tag_name)
    } catch { return $null }
}

function Install-Git {
    if (Test-CommandExists "winget") {
        $code = Invoke-StepCommand "winget" @("install", "--id", "Git.Git", "--exact", "--source", "winget", "--accept-package-agreements", "--accept-source-agreements", "--disable-interactivity") "winget install Git"
        if ($code -eq 0) { Update-SessionPath; return $true }
    }
    if (Test-CommandExists "choco") {
        $code = Invoke-StepCommand "choco" @("install", "git", "-y", "--no-progress") "choco install git"
        if ($code -eq 0) { Update-SessionPath; return $true }
    }
    if ($DryRun) {
        Write-Host "  [dry-run] would install Git (winget Git.Git or choco git; manual: https://git-scm.com/download/win)"
        return $true
    }
    return $false
}

function Upgrade-Git {
    if (Test-CommandExists "winget") {
        $code = Invoke-StepCommand "winget" @("upgrade", "--id", "Git.Git", "--exact", "--source", "winget", "--accept-package-agreements", "--accept-source-agreements", "--disable-interactivity") "winget upgrade Git"
        if ($code -eq 0) { Update-SessionPath; return $true }
    }
    if (Test-CommandExists "choco") {
        $code = Invoke-StepCommand "choco" @("upgrade", "git", "-y", "--no-progress") "choco upgrade git"
        if ($code -eq 0) { Update-SessionPath; return $true }
    }
    if ($DryRun) {
        Write-Host "  [dry-run] would attempt to upgrade Git"
        return $true
    }
    return $false
}

function Check-Git {
    Write-Step "Checking Git"
    Write-Host "Git is required to download $AppName from GitHub."
    $git = Get-GitExe
    if ($git) {
        $ver = Get-GitVersion $git
        Write-Ok ("Git is installed: {0} ({1})" -f $(if ($ver) { $ver } else { "unknown version" }), $git)
        $latest = Get-LatestGitVersion
        if ($latest -and $ver) {
            if ((Compare-SemVer $ver $latest) -lt 0) {
                Write-Host ("A newer stable Git is available: {0} (installed: {1})." -f $latest, $ver)
                if (Ask-YesNo "Would you like to upgrade Git? This is optional." $false) {
                    if (Upgrade-Git) { Write-Ok "Git upgrade attempted; re-run if the version did not change." }
                    else { Write-Warn2 "Git upgrade failed; continuing with the installed version." }
                } else {
                    Write-Host "Keeping the installed Git version."
                }
            } else {
                Write-Ok "Git is at the latest stable version."
            }
        } else {
            Write-Host "Could not check for a newer Git version (no internet access or GitHub unavailable)."
        }
        return
    }

    Write-Host "Git is not installed. It is required to download the app from GitHub."
    if (Ask-YesNo "Would you like to install the latest stable Git now?" $true) {
        if (-not (Install-Git)) { Write-Fail "Git installation failed. Install Git from https://git-scm.com/download/win and rerun this installer." }
        if (-not $DryRun) {
            Update-SessionPath
            $git = Get-GitExe
            if (-not $git) { Write-Fail "Git was installed but is not on PATH yet. Open a new PowerShell window and rerun this installer." }
            Write-Ok ("Git installed: {0}" -f (Get-GitVersion $git))
        } else {
            Write-Ok "Git would be installed now."
        }
    } else {
        Write-Fail "Git is required to continue. Install Git and rerun this installer."
    }
}

# -------------------------------------------------------------- IIS checks
function Test-IIS {
    return (Test-Path (Join-Path $env:windir "System32\inetsrv\appcmd.exe"))
}

function Install-IIS {
    $features = @(
        "IIS-WebServerRole", "IIS-WebServer", "IIS-CommonHttpFeatures", "IIS-StaticContent",
        "IIS-DefaultDocument", "IIS-HttpErrors", "IIS-RequestFiltering", "IIS-Security",
        "IIS-ManagementConsole"
    )
    if ($DryRun) {
        Write-Host ("  [dry-run] would enable Windows features: {0}" -f ($features -join ", "))
        return $true
    }
    try {
        $res = Enable-WindowsOptionalFeature -Online -FeatureName $features -All -NoRestart -ErrorAction Stop
        return $true
    } catch {
        Write-Warn2 ("Could not enable IIS automatically: {0}" -f $_.Exception.Message)
        return $false
    }
}

function Get-IisPhpHandlerCount {
    try {
        $appcmd = Join-Path $env:windir "System32\inetsrv\appcmd.exe"
        $list = & $appcmd list config -section:system.webServer/handlers 2>$null
        return (($list | Out-String) -match "(?i)FastCgiModule")
    } catch { return $false }
}

function Set-IisPhpHandler([string]$PhpExe) {
    if (-not (Test-IIS)) { return }
    if (Get-IisPhpHandlerCount) {
        Write-Ok "IIS already has a FastCGI handler configured."
        return
    }
    Write-Host "Configuring IIS FastCGI for PHP (best effort)..."
    if ($DryRun) {
        Write-Host ("  [dry-run] would register IIS FastCGI handler for {0}" -f $PhpExe)
        return
    }
    $appcmd = Join-Path $env:windir "System32\inetsrv\appcmd.exe"
    try {
        & $appcmd set config -section:system.webServer/fastCgi "/+[fullPath='$PhpExe',arguments='',maxInstances='4',instanceMaxRequests='10000',activityTimeout='30',requestTimeout='90',monitorChangesTo='$PhpExe']" /commit:apphost 2>$null | Out-Null
        & $appcmd set config -section:system.webServer/handlers "/+[name='PHP FastCGI',path='*.php',verb='GET,POST,HEAD',modules='FastCgiModule',scriptProcessor='$PhpExe',resourceType='Either',requireAccess='Script']" /commit:apphost 2>$null | Out-Null
        if (Get-IisPhpHandlerCount) {
            Write-Ok "IIS FastCGI handler configured for PHP."
        } else {
            Write-Warn2 "Could not configure IIS automatically. Add a FastCGI handler for .php in IIS Manager pointing at $PhpExe."
        }
    } catch {
        Write-Warn2 ("Could not configure IIS automatically: {0}" -f $_.Exception.Message)
        Write-Warn2 "Add a FastCGI handler for .php in IIS Manager, or place the folder under Apache/Nginx with PHP."
    }
}

function Get-IisWebRoot {
    if ($WebRoot) { return $WebRoot }
    try {
        $appcmd = Join-Path $env:windir "System32\inetsrv\appcmd.exe"
        if (Test-Path $appcmd) {
            $p = (& $appcmd list vdir "Default Web Site/" /text:physicalPath 2>$null | Select-Object -First 1)
            if ($p) {
                $p = ([string]$p).Trim().Trim('"')
                if ($p -and (Test-Path $p)) { return $p }
            }
        }
    } catch { }
    return (Join-Path $env:SystemDrive "inetpub\wwwroot")
}

function Check-Server {
    Write-Step "Checking web server (IIS)"
    Write-Host "$AppName is a PHP app: it needs a web server with PHP support to serve it. On Windows that is IIS."
    Write-Host "It does not need Node.js or a database."
    if (Test-IIS) {
        Write-Ok "IIS is installed: $(Join-Path $env:windir 'System32\inetsrv\appcmd.exe')"
    } else {
        Write-Warn2 "IIS is not installed. Without a web server the dashboard cannot be opened in a browser."
        if (Ask-YesNo "Would you like to install IIS now (Windows feature, latest available version)?" $true) {
            if (Install-IIS) {
                if ($DryRun) { Write-Ok "IIS would be installed now." }
                elseif (Test-IIS) { Write-Ok "IIS installed." }
                else { Write-Warn2 "IIS was requested but was not detected yet; a restart may be required before it is available." }
            } else {
                Write-Warn2 "IIS installation did not complete. You can still install the files for preview, but they will not be served until a web server is set up."
            }
        } else {
            Write-Warn2 "Continuing without IIS: the files can be downloaded, but no web server will serve them."
        }
    }
    Write-Warn2 "Note: Windows is a preview target for Server Stats. stats.php collects Linux-only data (/proc, df, dpkg/apt, systemd); most dashboard panels will be empty on Windows. Use INSTALL.sh on a Linux server for real stats."
}

# -------------------------------------------------------------- PHP checks
function Get-PhpExe {
    $cmd = Get-Command php -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $candidates = @()
    if ($env:LOCALAPPDATA) {
        $candidates += (Join-Path $env:LOCALAPPDATA "Microsoft\WinGet\Links\php.exe")
        $wg = Join-Path $env:LOCALAPPDATA "Microsoft\WinGet\Packages"
        if (Test-Path $wg) {
            try {
                $candidates += (Get-ChildItem -Path $wg -Filter "php.exe" -Recurse -Depth 4 -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName)
            } catch { }
        }
    }
    $candidates += @(
        "D:\PHP\php.exe",
        "C:\PHP\php.exe",
        "C:\php\php.exe",
        "C:\tools\php\php.exe",
        "C:\xampp\php\php.exe",
        "C:\laragon\bin\php\php.exe",
        (Join-Path $env:ProgramFiles "PHP\php.exe"),
        (Join-Path ${env:ProgramFiles(x86)} "PHP\php.exe")
    )
    foreach ($p in $candidates) {
        if ($p -and (Test-Path $p)) { return $p }
    }
    return $null
}

function Get-PhpVersion([string]$Exe) {
    try {
        $out = (& $Exe -r 'echo PHP_VERSION;' 2>$null | Out-String)
        if ($out -match '(\d+\.\d+\.\d+)') { return [version]$Matches[1] }
    } catch { }
    return $null
}

function Test-PhpShellExec([string]$Exe) {
    try {
        $out = (& $Exe -r 'echo function_exists(''shell_exec'') ? ''1'' : ''0'';' 2>$null | Out-String)
        return ($out.Trim() -eq "1")
    } catch { return $false }
}

function Get-LatestPhpInfo {
    try {
        $list = Invoke-RestMethod -Uri "https://endoflife.date/api/php.json" -TimeoutSec 12
        $first = @($list)[0]
        if ($first -and $first.latest) {
            $v = ConvertTo-SemVer ([string]$first.latest)
            if ($v) {
                return [pscustomobject]@{
                    Version = $v
                    Text    = [string]$first.latest
                    Cycle   = ("{0}.{1}" -f $v.Major, $v.Minor)
                }
            }
        }
    } catch { }
    return $null
}

function Get-PhpWingetId([string]$Cycle) {
    return "PHP.PHP.$Cycle"
}

function Install-Php([string]$Cycle) {
    if (-not $Cycle) { $Cycle = "8.6" }
    $wgId = Get-PhpWingetId $Cycle
    if (Test-CommandExists "winget") {
        $code = Invoke-StepCommand "winget" @("install", "--id", $wgId, "--exact", "--source", "winget", "--accept-package-agreements", "--accept-source-agreements", "--disable-interactivity") "winget install $wgId"
        if ($code -eq 0) { Update-SessionPath; return $true }
        $nts = "PHP.PHP.NTS.$Cycle"
        $code = Invoke-StepCommand "winget" @("install", "--id", $nts, "--exact", "--source", "winget", "--accept-package-agreements", "--accept-source-agreements", "--disable-interactivity") "winget install $nts"
        if ($code -eq 0) { Update-SessionPath; return $true }
    }
    if (Test-CommandExists "choco") {
        $code = Invoke-StepCommand "choco" @("install", "php", "-y", "--no-progress") "choco install php"
        if ($code -eq 0) { Update-SessionPath; return $true }
    }
    if ($DryRun) {
        Write-Host ("  [dry-run] would install latest stable PHP via winget ({0}) or choco (php)" -f $wgId)
        return $true
    }
    return $false
}

function Upgrade-Php([string]$Cycle, [bool]$SideBySide) {
    if (-not $Cycle) { $Cycle = "8.6" }
    $wgId = Get-PhpWingetId $Cycle
    if (Test-CommandExists "winget") {
        if ($SideBySide) {
            $code = Invoke-StepCommand "winget" @("install", "--id", $wgId, "--exact", "--source", "winget", "--accept-package-agreements", "--accept-source-agreements", "--disable-interactivity") "winget install $wgId"
        } else {
            $code = Invoke-StepCommand "winget" @("upgrade", "--id", $wgId, "--exact", "--source", "winget", "--accept-package-agreements", "--accept-source-agreements", "--disable-interactivity") "winget upgrade $wgId"
        }
        if ($code -eq 0) { Update-SessionPath; return $true }
    }
    if (Test-CommandExists "choco") {
        $code = Invoke-StepCommand "choco" @("upgrade", "php", "-y", "--no-progress") "choco upgrade php"
        if ($code -eq 0) { Update-SessionPath; return $true }
    }
    if ($DryRun) {
        Write-Host ("  [dry-run] would upgrade PHP via winget ({0}) or choco (php)" -f $wgId)
        return $true
    }
    return $false
}

function Check-Php {
    Write-Step "Checking PHP"
    Write-Host "PHP 8.0 or newer with shell_exec enabled is required: stats.php is the collector the dashboard polls."
    $php = Get-PhpExe
    $phpVer = $null
    $havePhp = $false
    if ($php) {
        $phpVer = Get-PhpVersion $php
        if ($phpVer -and (Compare-SemVer $phpVer $MinPhp) -ge 0) {
            Write-Ok ("PHP is installed: {0} ({1})" -f $phpVer, $php)
            $havePhp = $true
        } elseif ($phpVer) {
            Write-Warn2 ("PHP is installed but version {0} is older than the required {1}." -f $phpVer, $MinPhp)
        } else {
            Write-Warn2 "PHP was found at $php but its version could not be determined."
        }
    } else {
        Write-Host "PHP is not installed. It is the language stats.php runs on; without it the dashboard cannot collect any stats."
    }

    $latestInfo = Get-LatestPhpInfo
    $cycle = if ($latestInfo) { $latestInfo.Cycle } else { "8.6" }

    if (-not $havePhp) {
        if (Ask-YesNo "Would you like to install the latest stable PHP now?" $true) {
            if (-not (Install-Php $cycle)) {
                Write-Fail "PHP installation failed. Install PHP 8.0+ from https://windows.php.net/download/ or with 'winget install PHP.PHP.$cycle' and rerun this installer."
            }
            if (-not $DryRun) {
                Update-SessionPath
                $php = Get-PhpExe
                $phpVer = if ($php) { Get-PhpVersion $php } else { $null }
                if ($phpVer -and (Compare-SemVer $phpVer $MinPhp) -ge 0) {
                    Write-Ok ("PHP installed: {0} ({1})" -f $phpVer, $php)
                    $havePhp = $true
                } else {
                    Write-Fail "PHP was installed but is still older than $MinPhp or not on PATH. Open a new PowerShell window and rerun this installer."
                }
            } else {
                Write-Ok "PHP would be installed now."
            }
        } else {
            Write-Fail "PHP 8.0+ is required to run this app. Install PHP and rerun this installer."
        }
    }

    if ($havePhp -and $php) {
        if (Test-PhpShellExec $php) {
            Write-Ok "PHP shell_exec is available."
        } else {
            Write-Warn2 "shell_exec appears to be disabled in PHP. stats.php needs it; remove it from disable_functions in php.ini."
        }
        Set-IisPhpHandler $php

        # Optional newer-stable check.
        if ($latestInfo -and $phpVer) {
            if ((Compare-SemVer $phpVer $latestInfo.Version) -lt 0) {
                Write-Host ("A newer stable PHP is available: {0} (installed: {1})." -f $latestInfo.Text, $phpVer)
                if (Ask-YesNo "Would you like to upgrade PHP? This is optional." $false) {
                    $sideBySide = ($phpVer.Minor -ne $latestInfo.Version.Minor) -or ($phpVer.Major -ne $latestInfo.Version.Major)
                    if (Upgrade-Php $latestInfo.Cycle $sideBySide) {
                        if ($DryRun) { Write-Ok "PHP upgrade would be performed now." }
                        else {
                            Update-SessionPath
                            $newPhp = Get-PhpExe
                            $newVer = if ($newPhp) { Get-PhpVersion $newPhp } else { $null }
                            if ($newVer) { Write-Ok ("PHP is now: {0} ({1})" -f $newVer, $newPhp) }
                            else { Write-Warn2 "PHP upgrade was attempted; open a new PowerShell window and check 'php -v'." }
                        }
                    } else {
                        Write-Warn2 "PHP upgrade failed; continuing with the installed version."
                    }
                } else {
                    Write-Host "Keeping the installed PHP version."
                }
            } else {
                Write-Ok "PHP is at the latest stable version."
            }
        } else {
            Write-Host "Could not check for a newer PHP version (no internet access)."
        }
    }

    $script:PhpExe = $php
}

# ----------------------------------------------------------------- deploy
function Install-App {
    Write-Step "Downloading the latest $AppName from GitHub"
    $git = Get-GitExe
    if (-not $git) {
        if ($DryRun) {
            Write-Host ("  [dry-run] would run: git clone --depth 1 {0} <temp>\Server-Stats" -f $RepoUrl)
        } else {
            Write-Fail "Git is not available; cannot download the app."
        }
    }
    $tmp = Join-Path $env:TEMP ("server-stats-install-" + [Guid]::NewGuid().ToString("N"))
    $version = "(unknown)"

    if ($DryRun) {
        Write-Host ("  [dry-run] would run: git clone --depth 1 {0} {1}\Server-Stats" -f $RepoUrl, $tmp)
        Write-Host "  [dry-run] would read VERSION from the clone"
    } else {
        try {
            New-Item -ItemType Directory -Path $tmp -Force | Out-Null
            & $git clone --depth 1 $RepoUrl (Join-Path $tmp "Server-Stats") | Out-Null
            if ($LASTEXITCODE -ne 0) {
                Write-Fail "Could not download $AppName from $RepoUrl. Check your internet connection and try again."
            }
            $vf = Join-Path $tmp "Server-Stats\VERSION"
            if (Test-Path $vf) { $version = (Get-Content -Raw -Path $vf).Trim() }
        } catch {
            Write-Warn2 ("Clone failed: {0}" -f $_.Exception.Message)
            Write-Fail "Could not download $AppName from $RepoUrl. Check your internet connection and try again."
        }
    }

    $root = Get-IisWebRoot
    $target = Join-Path $root $AppSlug
    Write-Step "Installing $AppName $version into $target"
    if ($DryRun) {
        Write-Host ("  [dry-run] would create {0} and copy the app files there (without .git/.vs)" -f $target)
        if ($NoAuth) { Write-Host "  [dry-run] would remove .htaccess from the install (IIS does not read Apache .htaccess)." }
        else { Write-Host "  [dry-run] would remove .htaccess from the install and note that IIS auth must be configured manually." }
        $script:InstalledVersion = "latest from GitHub"
        return
    }

    try {
        New-Item -ItemType Directory -Path $target -Force | Out-Null
        Get-ChildItem -Path $target -Force -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
        $src = Join-Path $tmp "Server-Stats"
        Get-ChildItem -Path $src -Force | Where-Object { $_.Name -notin @(".git", ".vs") } | ForEach-Object {
            Copy-Item -Path $_.FullName -Destination $target -Recurse -Force
        }
        # IIS does not read Apache .htaccess; leaving it would serve it as a text file.
        $ht = Join-Path $target ".htaccess"
        if (Test-Path $ht) { Remove-Item -Path $ht -Force -ErrorAction SilentlyContinue }
        $vf = Join-Path $target "VERSION"
        if (Test-Path $vf) { $version = (Get-Content -Raw -Path $vf).Trim() }
    } catch {
        Write-Fail ("Could not copy the app files into {0}: {1}" -f $target, $_.Exception.Message)
    } finally {
        if (-not $DryRun) { Remove-Item -Path $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }

    if ($script:PhpExe) {
        try {
            $lint = (& $script:PhpExe -l (Join-Path $target "stats.php") 2>&1 | Out-String)
            if ($LASTEXITCODE -ne 0) { Write-Warn2 "PHP could not parse $target\stats.php; check the PHP version." }
        } catch { }
    }
    $script:InstalledVersion = $version
    Write-Ok ("Installed {0} {1} into {2}" -f $AppName, $version, $target)
}

function Show-Finish {
    $root = Get-IisWebRoot
    $target = Join-Path $root $AppSlug
    $phpText = "not detected"
    if ($script:PhpExe) {
        $v = Get-PhpVersion $script:PhpExe
        if ($v) { $phpText = "$v ($($script:PhpExe))" }
    }
    Write-Host ""
    if ($DryRun) {
        Write-Ok "Dry run complete - no changes were made."
    } else {
        Write-Ok "=================================================="
        Write-Ok " $AppName installation is complete!"
        Write-Ok "=================================================="
    }
    Write-Host (" Version : {0}" -f $(if ($script:InstalledVersion) { $script:InstalledVersion } else { "(unknown)" }))
    Write-Host (" Folder  : {0}" -f $target)
    Write-Host (" Web URL : http://localhost/{0}/" -f $AppSlug)
    Write-Host (" Help    : http://localhost/{0}/help.html" -f $AppSlug)
    Write-Host (" Android : http://localhost/{0}/server-stats.apk" -f $AppSlug)
    Write-Host (" PHP     : {0}" -f $phpText)
    if ($NoAuth) {
        Write-Host " Auth    : skipped (-NoAuth); the dashboard is readable by anyone who can reach it."
    } else {
        Write-Host " Auth    : configure HTTP Basic Auth in IIS (IIS Manager > Authentication, or a web.config authorization rule). Apache .htaccess was removed."
    }
    Write-Warn2 " Reminder: Windows is a preview target; most stats panels stay empty because the collector reads Linux sources."
    Write-Host " If the page does not load, check IIS is running (iisreset or Start-Service W3SVC) and that PHP is registered as an IIS FastCGI handler."
    Write-Host " Re-run this installer to update the local copy."
}

# ---------------------------------------------------------------------- main
if (-not $DryRun -and -not (Test-IsAdmin)) {
    Write-Step "Administrator rights"
    Write-Host "Installing prerequisites (IIS, PHP, Git) and writing to the IIS web root need administrator rights."
    if (Ask-YesNo "Relaunch this installer as administrator?" $true) {
        try {
            $argsList = @("-NoExit", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "`"$PSCommandPath`"")
            if ($Yes) { $argsList += "-Yes" }
            if ($WebRoot) { $argsList += @("-WebRoot", "`"$WebRoot`"") }
            if ($NoAuth) { $argsList += "-NoAuth" }
            Start-Process -FilePath "powershell.exe" -Verb RunAs -ArgumentList $argsList | Out-Null
            exit 0
        } catch {
            Write-Warn2 "Could not relaunch elevated; continuing (some steps may fail)."
        }
    }
}

Write-Host ("{0} installer (Windows{1})" -f $AppName, $(if ($DryRun) { ", dry run" } else { "" }))

Check-Git
Check-Server
Check-Php
Install-App
Show-Finish
