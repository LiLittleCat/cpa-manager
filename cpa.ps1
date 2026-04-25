<#
.SYNOPSIS
  cpa - CLIProxyAPI controller for Windows
        (install / update / uninstall / start / stop / status / backup / version).

.DESCRIPTION
  Single-script replacement for update.ps1 / start.ps1. Can be invoked with
  a subcommand + pass-through options, or with no args to open an
  interactive menu.

  Subcommands:
    install   [-Version <tag>] [-Proxy <url>] [-Force] [-AddToPath]
    update    [-Version <tag>] [-Force] [-Restart] [-NoStop] [-Proxy <url>]
              [-KeepArchive] [-SkipConfigSync]
    uninstall [-Purge] [-KeepConfig] [-KeepAuth] [-KeepBackups]
              [-RemoveFromPath] [-Yes]
    start     [-Background] [-Tui] [-Standalone] [-Config <path>]
              [-LogFile <path>] [-ExtraArgs <args...>] [-Force]
    stop
    restart   [-Background]
    status
    version   [-Tag <release>] [-Proxy <url>]
    backup    [-Name <tag>] [-Dir <path>] [-List] [-Restore <file>]
    help

.EXAMPLE
  cpa                              # interactive menu
  cpa update -Force
  cpa update -Version v6.9.30 -Restart
  cpa start -Background
  cpa start -Tui -Standalone
  cpa stop
  cpa status
  cpa backup -Name pre-v7
  cpa backup -List
#>

[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(Position = 0)]
    [string]$Command = '',

    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$Rest
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

if (-not $Rest) { $Rest = @() }

# =========================================================================
#  Constants
# =========================================================================
$Repo        = 'router-for-me/CLIProxyAPI'
$ExeName     = 'cli-proxy-api.exe'
$ConfigName  = 'config.yaml'

# Resolve $InstallDir: where cli-proxy-api.exe lives (or should live).
# Order:
#   1. $env:CPA_INSTALL_DIR (explicit override)
#   2. $PSScriptRoot if it already contains cli-proxy-api.exe or config*.yaml
#   3. Parent of $PSScriptRoot (common layout: <install>/cpa-manager/cpa.ps1)
#   4. Fallback: $PSScriptRoot
function Resolve-InstallDir {
    if ($env:CPA_INSTALL_DIR -and (Test-Path $env:CPA_INSTALL_DIR)) {
        return (Resolve-Path $env:CPA_INSTALL_DIR).Path
    }
    $here = $PSScriptRoot
    $markers = @($ExeName, 'config.yaml', 'config.example.yaml')
    foreach ($m in $markers) {
        if (Test-Path (Join-Path $here $m)) { return $here }
    }
    $parent = Split-Path $here -Parent
    if ($parent) {
        foreach ($m in $markers) {
            if (Test-Path (Join-Path $parent $m)) { return $parent }
        }
    }
    return $here
}

$InstallDir  = Resolve-InstallDir
$ExePath     = Join-Path $InstallDir $ExeName
$ConfigPath  = Join-Path $InstallDir $ConfigName
$DefaultLog  = Join-Path $InstallDir 'cli-proxy-api.log'

# =========================================================================
#  Common helpers
# =========================================================================
function Write-Info ($m) { Write-Host "[cpa ] $m" -ForegroundColor Cyan }
function Write-Ok   ($m) { Write-Host "[ ok ] $m" -ForegroundColor Green }
function Write-Warn ($m) { Write-Host "[warn] $m" -ForegroundColor Yellow }
function Write-Err  ($m) { Write-Host "[fail] $m" -ForegroundColor Red }

function Invoke-Web {
    param([string]$Uri, [string]$OutFile, [string]$ProxyUrl, [hashtable]$ExtraHeaders = @{})
    $headers = @{ 'User-Agent' = 'CLIProxyAPI-CPA' }
    foreach ($k in $ExtraHeaders.Keys) { $headers[$k] = $ExtraHeaders[$k] }
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}
    $params = @{ Uri = $Uri; Headers = $headers; UseBasicParsing = $true }
    if ($ProxyUrl) { $params.Proxy = $ProxyUrl }
    if ($OutFile)  { $params.OutFile = $OutFile }
    $prev = $ProgressPreference
    $ProgressPreference = 'SilentlyContinue'
    try { Invoke-WebRequest @params } finally { $ProgressPreference = $prev }
}

# Resolve a release tag without hitting the GitHub API:
#   - specific version: just normalise it (no network call)
#   - latest: follow the /releases/latest redirect, extract tag from final URL
# Returns the tag string (e.g. "v1.2.3") or $null on failure.
function Get-ReleaseTagDirect {
    param([string]$Version = '', [string]$Proxy = '')
    if ($Version) { return Normalize-Tag $Version }
    try {
        try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}
        $req = [System.Net.HttpWebRequest]::Create("https://github.com/$Repo/releases/latest")
        $req.UserAgent = 'CLIProxyAPI-CPA'
        $req.AllowAutoRedirect = $true
        $req.Method = 'HEAD'
        if ($Proxy) { $req.Proxy = [System.Net.WebProxy]::new($Proxy) }
        $resp = $req.GetResponse()
        $finalUrl = $resp.ResponseUri.AbsoluteUri
        $resp.Close()
        if ($finalUrl -match 'releases/tag/([^/?#\s]+)') { return $Matches[1] }
    } catch { }
    return $null
}

# GitHub API GET: adds proper Accept/version headers and injects a Bearer token
# when $env:GH_TOKEN or $env:GITHUB_TOKEN is set (raises rate limit to 5000/hr).
function Invoke-GitHubApiWeb {
    param([string]$Uri, [string]$OutFile = '', [string]$ProxyUrl = '')
    $extra = @{
        'Accept'               = 'application/vnd.github+json'
        'X-GitHub-Api-Version' = '2022-11-28'
    }
    $token = if ($env:GH_TOKEN) { $env:GH_TOKEN } elseif ($env:GITHUB_TOKEN) { $env:GITHUB_TOKEN } else { $null }
    if ($token) { $extra['Authorization'] = "Bearer $token" }
    Invoke-Web -Uri $Uri -OutFile $OutFile -ProxyUrl $ProxyUrl -ExtraHeaders $extra
}

# This script only handles the `windows_<arch>.zip` asset family
# (CLIProxyAPI_<ver>_windows_{amd64,arm64}.zip).
# macOS / Linux / FreeBSD users should run cpa.sh, which picks the
# matching {darwin,linux,freebsd}_{amd64,arm64}.tar.gz.
function Get-Arch {
    $a = $env:PROCESSOR_ARCHITECTURE
    if ($env:PROCESSOR_ARCHITEW6432) { $a = $env:PROCESSOR_ARCHITEW6432 }
    switch ($a) {
        'AMD64' { 'amd64' }
        'ARM64' { 'arm64' }
        default { throw "Unsupported architecture: $a" }
    }
}

function Get-InstalledVersion {
    if (-not (Test-Path $ExePath)) { return $null }
    for ($i = 0; $i -lt 5; $i++) {
        try {
            $txt = (& cmd /c "`"$ExePath`" --version 2>nul") | Out-String
            if ($txt -match 'Version:\s*([0-9]+\.[0-9]+\.[0-9]+)') { return $Matches[1] }
        } catch { }
        Start-Sleep -Milliseconds 300
    }
    return $null
}

function Normalize-Tag ([string]$t) {
    if (-not $t) { return $null }
    if ($t.StartsWith('v')) { $t } else { "v$t" }
}

# Native SHA-256 (avoids a rare scoping quirk where Get-FileHash is not
# resolved from inside a nested function call via our dispatcher).
function Get-Sha256Hex {
    param([Parameter(Mandatory=$true)][string]$Path)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $fs = [IO.File]::OpenRead($Path)
        try { $bytes = $sha.ComputeHash($fs) } finally { $fs.Dispose() }
    } finally { $sha.Dispose() }
    return ([BitConverter]::ToString($bytes)).Replace('-','').ToLower()
}

function Get-CpaRunning {
    Get-Process -Name 'cli-proxy-api' -ErrorAction SilentlyContinue
}

function Get-ConfigPortInfo {
    param([string]$Path = $ConfigPath)
    $result = @{ Port = $null; Tls = $false }
    if (Test-Path $Path) {
        try {
            $text = Get-Content -Raw -Path $Path
            if ($text -match '(?m)^\s*port:\s*([0-9]+)') { $result.Port = $Matches[1] }
            if ($text -match '(?ms)^\s*tls:\s*\r?\n\s*enable:\s*true') { $result.Tls = $true }
        } catch {}
    }
    return $result
}

# =========================================================================
#  YAML diff helpers (active-key, line-based)
# =========================================================================
function Parse-YamlLeaves {
    param([string[]]$Lines)
    $leaves = [ordered]@{}
    $stack = New-Object System.Collections.ArrayList
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        $line = $Lines[$i]
        if ($line -match '^\s*#' -or $line -match '^\s*$') { continue }
        if ($line -notmatch '^(?<indent>[ ]*)(?<key>[A-Za-z_][A-Za-z0-9_\-]*):\s?(?<value>.*?)\s*$') { continue }
        $indent = $Matches['indent'].Length
        $key    = $Matches['key']
        $value  = $Matches['value']
        while ($stack.Count -gt 0 -and ($stack[$stack.Count - 1]).Indent -ge $indent) {
            $stack.RemoveAt($stack.Count - 1) | Out-Null
        }
        $parent = if ($stack.Count -eq 0) { '' } else { ($stack[$stack.Count - 1]).Path }
        $path   = if ($parent) { "$parent.$key" } else { $key }

        $commentStart = $i
        for ($j = $i - 1; $j -ge 0; $j--) {
            if ($Lines[$j] -match '^\s*#') { $commentStart = $j; continue }
            break
        }

        $blockEnd = $i
        for ($j = $i + 1; $j -lt $Lines.Count; $j++) {
            $ln = $Lines[$j]
            if ($ln -match '^\s*$' -or $ln -match '^\s*#') { $blockEnd = $j; continue }
            if ($ln -match '^(?<ind>[ ]*)\S') {
                if ($Matches['ind'].Length -le $indent) { break }
                $blockEnd = $j; continue
            }
            $blockEnd = $j
        }
        while ($blockEnd -gt $i -and ($Lines[$blockEnd] -match '^\s*$' -or $Lines[$blockEnd] -match '^\s*#')) {
            $blockEnd--
        }

        $leaves[$path] = [pscustomobject]@{
            Value        = $value
            Indent       = $indent
            LineIndex    = $i
            BlockStart   = $i
            BlockEnd     = $blockEnd
            CommentStart = $commentStart
            Parent       = $parent
            Key          = $key
        }

        if ([string]::IsNullOrWhiteSpace($value)) {
            [void]$stack.Add(@{ Name = $key; Indent = $indent; Path = $path })
        }
    }
    return $leaves
}

function Get-YamlBlock {
    param([string[]]$Lines, $Entry, [switch]$IncludeLeadingComments)
    $start = if ($IncludeLeadingComments) { $Entry.CommentStart } else { $Entry.BlockStart }
    $out = @()
    for ($i = $start; $i -le $Entry.BlockEnd; $i++) { $out += $Lines[$i] }
    return $out
}

function Find-UserMapRange {
    param([string[]]$Lines, [string]$MapName)
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        if ($Lines[$i] -match "^$([regex]::Escape($MapName)):\s*$") {
            $blockEnd = $i
            for ($j = $i + 1; $j -lt $Lines.Count; $j++) {
                $ln = $Lines[$j]
                if ($ln -match '^\s*$' -or $ln -match '^\s*#') { $blockEnd = $j; continue }
                if ($ln -match '^(?<ind>[ ]*)\S') {
                    if ($Matches['ind'].Length -le 0) { break }
                    $blockEnd = $j; continue
                }
            }
            while ($blockEnd -gt $i -and ($Lines[$blockEnd] -match '^\s*$' -or $Lines[$blockEnd] -match '^\s*#')) {
                $blockEnd--
            }
            return @{ Start = $i; End = $blockEnd }
        }
    }
    return $null
}

function Sync-UserConfig {
    param(
        [Parameter(Mandatory=$true)][string]$OldExampleText,
        [Parameter(Mandatory=$true)][string]$NewExampleText,
        [Parameter(Mandatory=$true)][string]$UserConfigPath
    )
    if (-not (Test-Path $UserConfigPath)) {
        Write-Info "No user config.yaml; skipping config diff."
        return
    }
    if ([string]::IsNullOrWhiteSpace($OldExampleText)) {
        Write-Info "No previous config.example.yaml to diff against; skipping."
        return
    }

    $split       = { param($t) ($t -split "`r?`n") }
    $oldLines    = & $split $OldExampleText
    $newLines    = & $split $NewExampleText
    $userRawText = [IO.File]::ReadAllText($UserConfigPath)
    $userEol     = if ($userRawText -match "`r`n") { "`r`n" } else { "`n" }
    $userLines   = & $split $userRawText

    $oldMap  = Parse-YamlLeaves -Lines $oldLines
    $newMap  = Parse-YamlLeaves -Lines $newLines
    $userMap = Parse-YamlLeaves -Lines $userLines

    $addedPaths    = @($newMap.Keys | Where-Object { -not $oldMap.Contains($_) })
    $removedPaths  = @($oldMap.Keys | Where-Object { -not $newMap.Contains($_) })
    $modifiedPaths = @($newMap.Keys | Where-Object {
        $oldMap.Contains($_) -and
        (-not [string]::IsNullOrWhiteSpace($newMap[$_].Value)) -and
        (-not [string]::IsNullOrWhiteSpace($oldMap[$_].Value)) -and
        ($newMap[$_].Value -ne $oldMap[$_].Value)
    })

    Write-Info "config.example.yaml diff: +$($addedPaths.Count) new / -$($removedPaths.Count) removed / ~$($modifiedPaths.Count) default-changed"

    if ($removedPaths.Count) {
        Write-Warn "Removed in new example (still in your config.yaml? Consider cleaning up):"
        foreach ($p in $removedPaths) { Write-Host "    - $p" -ForegroundColor Yellow }
    }
    if ($modifiedPaths.Count) {
        Write-Warn "Default value changed upstream (your config.yaml is left unchanged):"
        foreach ($p in $modifiedPaths) {
            Write-Host ("    ~ {0}: {1}  ->  {2}" -f $p, $oldMap[$p].Value, $newMap[$p].Value) -ForegroundColor Yellow
        }
    }

    if (-not $addedPaths.Count) { Write-Ok "No new config keys to merge."; return }

    $pathSet = New-Object System.Collections.Generic.HashSet[string]
    foreach ($p in $addedPaths) { [void]$pathSet.Add($p) }
    $pendingAdds = @()
    foreach ($p in $addedPaths) {
        if ($userMap.Contains($p)) { continue }
        $hasNewAncestor = $false
        $parts = $p.Split('.')
        for ($k = 1; $k -lt $parts.Count; $k++) {
            $anc = ($parts[0..($k-1)] -join '.')
            if ($pathSet.Contains($anc)) { $hasNewAncestor = $true; break }
        }
        if (-not $hasNewAncestor) { $pendingAdds += $p }
    }

    if (-not $pendingAdds.Count) { Write-Ok "All new keys already present in your config.yaml; nothing to merge."; return }

    Write-Info "Merging new keys into config.yaml:"
    foreach ($p in $pendingAdds) { Write-Host "    + $p" -ForegroundColor Green }

    $cfgBackup = "$UserConfigPath.bak"
    Copy-Item -Path $UserConfigPath -Destination $cfgBackup -Force
    Write-Info "Backup written: $(Split-Path $cfgBackup -Leaf)"

    $grouped = $pendingAdds | Group-Object { $newMap[$_].Parent }
    foreach ($g in $grouped) {
        $parentPath = $g.Name
        $entries    = $g.Group

        if ([string]::IsNullOrEmpty($parentPath)) {
            foreach ($p in ($entries | Sort-Object { $newMap[$_].LineIndex })) {
                $block = Get-YamlBlock -Lines $newLines -Entry $newMap[$p] -IncludeLeadingComments
                if ($userLines.Count -gt 0 -and $userLines[$userLines.Count - 1] -ne '') { $userLines += '' }
                $userLines += $block
            }
            continue
        }

        if ($parentPath -match '\.') {
            Write-Warn "Skipping deeply nested key (append manually): $($g.Name) -> $($g.Group -join ', ')"
            continue
        }

        $range = Find-UserMapRange -Lines $userLines -MapName $parentPath
        if (-not $range) {
            foreach ($p in ($entries | Sort-Object { $newMap[$_].LineIndex })) {
                $newParentEntry = $newMap[$parentPath]
                if ($newParentEntry) {
                    $block = Get-YamlBlock -Lines $newLines -Entry $newParentEntry -IncludeLeadingComments
                } else {
                    $block = Get-YamlBlock -Lines $newLines -Entry $newMap[$p] -IncludeLeadingComments
                }
                if ($userLines.Count -gt 0 -and $userLines[$userLines.Count - 1] -ne '') { $userLines += '' }
                $userLines += $block
            }
            continue
        }

        foreach ($p in ($entries | Sort-Object { $newMap[$_].LineIndex })) {
            $block = Get-YamlBlock -Lines $newLines -Entry $newMap[$p] -IncludeLeadingComments
            $insertAt = $range.End + 1
            $prefix = if ($insertAt -gt 0) { $userLines[0..($insertAt - 1)] } else { @() }
            $suffix = if ($insertAt -lt $userLines.Count) { $userLines[$insertAt..($userLines.Count - 1)] } else { @() }
            if ($prefix.Count -gt 0 -and $prefix[$prefix.Count - 1] -ne '') { $prefix += '' }
            $userLines = @() + $prefix + $block + $suffix
            $range = Find-UserMapRange -Lines $userLines -MapName $parentPath
            if (-not $range) { break }
        }
    }

    $final = ($userLines -join $userEol)
    if (-not $final.EndsWith($userEol)) { $final += $userEol }
    [IO.File]::WriteAllText($UserConfigPath, $final, (New-Object System.Text.UTF8Encoding($false)))
    Write-Ok "config.yaml updated ($($pendingAdds.Count) new keys added)."
}

# =========================================================================
#  Subcommand: update
# =========================================================================
function Invoke-Update {
    [CmdletBinding()]
    param(
        [string]$Version,
        [switch]$Force,
        [switch]$Restart,
        [switch]$NoStop,
        [string]$Proxy,
        [switch]$KeepArchive,
        [switch]$SkipConfigSync
    )

    $arch = Get-Arch
    Write-Info "Platform: windows_$arch"

    Write-Info "Resolving release tag ..."
    $targetTag = Get-ReleaseTagDirect -Version $Version -Proxy $Proxy
    if ($targetTag) {
        Write-Info "Tag resolved via redirect (no API)"
    } else {
        Write-Info "Redirect method failed, trying GitHub API ..."
        $apiUrl = if ($Version) {
            "https://api.github.com/repos/$Repo/releases/tags/$(Normalize-Tag $Version)"
        } else {
            "https://api.github.com/repos/$Repo/releases/latest"
        }
        try {
            $release = (Invoke-GitHubApiWeb -Uri $apiUrl -ProxyUrl $Proxy).Content | ConvertFrom-Json
        } catch {
            throw "Failed to query GitHub API ($apiUrl): $($_.Exception.Message)`n(HTTP 403 = rate limit or auth; set `$env:GH_TOKEN=<token> to authenticate)"
        }
        $targetTag = $release.tag_name
    }

    $targetVersion = $targetTag.TrimStart('v')
    $assetName     = "CLIProxyAPI_${targetVersion}_windows_${arch}.zip"
    $assetUrl      = "https://github.com/$Repo/releases/download/$targetTag/$assetName"
    $checksumUrl   = "https://github.com/$Repo/releases/download/$targetTag/checksums.txt"

    Write-Info "Target release : $targetTag"
    Write-Info "Asset          : $assetName"

    $installed = Get-InstalledVersion
    if ($installed) { Write-Info "Installed      : v$installed" } else { Write-Info "Installed      : (not detected)" }

    if ($installed -and ($installed -eq $targetVersion) -and -not $Force) {
        Write-Ok "Already on $targetTag. Use -Force to reinstall."
        return
    }

    $tmp      = Join-Path ([IO.Path]::GetTempPath()) ("cliproxyapi-" + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tmp | Out-Null
    $zipPath  = Join-Path $tmp $assetName
    $sumsPath = Join-Path $tmp 'checksums.txt'

    try {
        Write-Info "Downloading checksums ..."
        Invoke-Web -Uri $checksumUrl -OutFile $sumsPath -ProxyUrl $Proxy | Out-Null
        Write-Info "Downloading $assetName ..."
        Invoke-Web -Uri $assetUrl -OutFile $zipPath -ProxyUrl $Proxy | Out-Null

        $expected = (Get-Content $sumsPath |
            Where-Object { $_ -match "\s+\*?${assetName}\s*$" -or $_ -match "\s+${assetName}\s*$" } |
            ForEach-Object { ($_ -split '\s+')[0] } | Select-Object -First 1)
        if (-not $expected) { throw "Could not find $assetName in checksums.txt" }
        $actual = (Get-Sha256Hex -Path $zipPath)
        if ($actual -ne $expected.ToLower()) {
            throw "SHA-256 mismatch!`n  expected: $expected`n  actual  : $actual"
        }
        Write-Ok "SHA-256 verified ($actual)"

        $stage = Join-Path $tmp 'extracted'
        Expand-Archive -Path $zipPath -DestinationPath $stage -Force
        $newExe = Get-ChildItem -Path $stage -Recurse -Filter $ExeName | Select-Object -First 1
        if (-not $newExe) { throw "Archive does not contain $ExeName" }
        $stageRoot = $newExe.Directory.FullName

        $wasRunning = $false
        $procs = Get-CpaRunning
        if ($procs) {
            if ($NoStop) { throw "cli-proxy-api.exe is running (PID $($procs.Id -join ',')). Stop it or omit -NoStop." }
            $wasRunning = $true
            Write-Info "Stopping running cli-proxy-api.exe (PID $($procs.Id -join ','))"
            $procs | Stop-Process -Force
            for ($i = 0; $i -lt 20; $i++) {
                Start-Sleep -Milliseconds 250
                try {
                    if (Test-Path $ExePath) {
                        $fs = [IO.File]::Open($ExePath, 'Open', 'ReadWrite', 'None'); $fs.Close()
                    }
                    break
                } catch {}
            }
        }

        $backupExe = "$ExePath.bak"
        if (Test-Path $ExePath) {
            Write-Info "Backing up old binary -> $(Split-Path $backupExe -Leaf)"
            Copy-Item -Path $ExePath -Destination $backupExe -Force
        }

        $oldExamplePath = Join-Path $InstallDir 'config.example.yaml'
        $oldExampleText = if (Test-Path $oldExamplePath) { [IO.File]::ReadAllText($oldExamplePath) } else { '' }

        try {
            Write-Info "Installing files to $InstallDir"
            Get-ChildItem -Path $stageRoot -Recurse -File | ForEach-Object {
                $rel  = $_.FullName.Substring($stageRoot.Length).TrimStart('\','/')
                if (@($ConfigName, 'README.md', 'README_CN.md', 'LICENSE') -icontains $rel) { return }
                $dest = Join-Path $InstallDir $rel
                $destDir = Split-Path $dest -Parent
                if ($destDir -and -not (Test-Path $destDir)) {
                    New-Item -ItemType Directory -Path $destDir -Force | Out-Null
                }
                Copy-Item -Path $_.FullName -Destination $dest -Force
            }
        } catch {
            Write-Err "Install failed: $($_.Exception.Message)"
            if (Test-Path $backupExe) {
                Write-Warn "Restoring previous binary from backup"
                Copy-Item -Path $backupExe -Destination $ExePath -Force
            }
            throw
        }

        $newVersion = Get-InstalledVersion
        if ($newVersion) { Write-Ok "Updated to v$newVersion" } else { Write-Warn "Updated, but could not read new version output." }

        if (-not $SkipConfigSync) {
            try {
                $newExamplePath = Join-Path $InstallDir 'config.example.yaml'
                if (Test-Path $newExamplePath) {
                    $newExampleText = [IO.File]::ReadAllText($newExamplePath)
                    Sync-UserConfig -OldExampleText $oldExampleText `
                                    -NewExampleText $newExampleText `
                                    -UserConfigPath $ConfigPath
                }
            } catch {
                Write-Warn "Config diff/sync failed: $($_.Exception.Message)"
            }
        }

        if ($wasRunning -and $Restart) {
            Write-Info "Restarting cli-proxy-api.exe ..."
            Start-Process -FilePath $ExePath -WorkingDirectory $InstallDir
        } elseif ($wasRunning) {
            Write-Warn "Service was stopped. Re-run it manually (cpa start), or pass -Restart next time."
        }
    }
    finally {
        if (-not $KeepArchive -and (Test-Path $tmp)) {
            Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
        } elseif ($KeepArchive) {
            Write-Info "Kept download artifacts in $tmp"
        }
    }
}

# =========================================================================
#  Subcommand: install / uninstall
# =========================================================================
# install -> fresh install: refuses if cli-proxy-api.exe already exists
#            (unless -Force), downloads the release via Invoke-Update,
#            bootstraps config.yaml from config.example.yaml, optionally
#            adds $InstallDir to the user PATH.
function Invoke-Install {
    [CmdletBinding()]
    param(
        [string]$Version,
        [string]$Proxy,
        [switch]$Force,
        [switch]$AddToPath
    )
    if ((Test-Path $ExePath) -and -not $Force) {
        $v = Get-InstalledVersion
        throw "cli-proxy-api.exe already exists (v$v). Use 'cpa update' to upgrade, or 'cpa install -Force' to reinstall."
    }

    # Run the update flow (works for fresh installs too).
    $updArgs = @{}
    if ($Version) { $updArgs.Version = $Version }
    if ($Proxy)   { $updArgs.Proxy   = $Proxy }
    $updArgs.Force          = $true
    $updArgs.SkipConfigSync = $true   # no prior config.example.yaml to diff
    Invoke-Update @updArgs

    # Bootstrap config.yaml if the user doesn't have one yet.
    $examplePath = Join-Path $InstallDir 'config.example.yaml'
    if (-not (Test-Path $ConfigPath) -and (Test-Path $examplePath)) {
        Copy-Item -Path $examplePath -Destination $ConfigPath -Force
        Write-Ok "Created $ConfigName from config.example.yaml"
        Write-Warn "Review $ConfigPath (port, auth-dir, API keys) before starting."
    } elseif (Test-Path $ConfigPath) {
        Write-Info "Existing $ConfigName preserved."
    }

    if ($AddToPath) {
        # Add the directory that actually contains cpa.cmd (i.e. $PSScriptRoot),
        # not the install dir. That way `cpa` resolves from any shell.
        $pathTarget = $PSScriptRoot
        $current = [Environment]::GetEnvironmentVariable('Path', 'User')
        $parts   = @()
        if ($current) { $parts = $current.Split(';') | Where-Object { $_ } }
        if ($parts -notcontains $pathTarget) {
            $parts += $pathTarget
            [Environment]::SetEnvironmentVariable('Path', ($parts -join ';'), 'User')
            Write-Ok "Added $pathTarget to your user PATH (open a new shell to pick it up)."
        } else {
            Write-Info "$pathTarget already in your user PATH."
        }
    }

    Write-Ok "Install complete. Next steps:"
    Write-Host "    1. Edit $ConfigPath"
    Write-Host "    2. (Optional) Authenticate: .\cli-proxy-api.exe -login  (or -claude-login / -codex-login ...)"
    Write-Host "    3. cpa start -Background"
}

# uninstall -> stop running instance, remove release artifacts. User data
#              (config.yaml, auth-dir, backups/) is kept unless -Purge.
function Invoke-Uninstall {
    [CmdletBinding()]
    param(
        [switch]$Purge,
        [switch]$KeepConfig,
        [switch]$KeepAuth,
        [switch]$KeepBackups,
        [switch]$RemoveFromPath,
        [switch]$Yes
    )
    $removeConfig  = $Purge -and -not $KeepConfig
    $removeAuth    = $Purge -and -not $KeepAuth
    $removeBackups = $Purge -and -not $KeepBackups

    # Files that came from the release zip or were produced by cpa itself.
    # Notably NOT touched: cpa.ps1, cpa.cmd, SCRIPTS.md.
    $releaseFiles = @(
        'cli-proxy-api.exe',
        'cli-proxy-api.exe.bak',
        'config.example.yaml',
        'LICENSE',
        'README.md',
        'README_CN.md',
        'config.yaml.bak',
        'cli-proxy-api.log',
        'cli-proxy-api.log.1',
        'cli-proxy-api.log.err'
    )

    $userDataDirs = Get-UserDataDirs
    $backupsDir   = Join-Path $InstallDir 'backups'

    Write-Warn "cpa uninstall - about to remove:"
    foreach ($f in $releaseFiles) {
        $p = Join-Path $InstallDir $f
        if (Test-Path $p) { Write-Host "    - $p" }
    }
    if ($removeConfig  -and (Test-Path $ConfigPath)) { Write-Host "    - $ConfigPath (user config)" -ForegroundColor Yellow }
    if ($removeAuth) {
        foreach ($d in $userDataDirs) { Write-Host "    - $d (OAuth tokens / logs)" -ForegroundColor Yellow }
    }
    if ($removeBackups -and (Test-Path $backupsDir)) { Write-Host "    - $backupsDir (all backups)" -ForegroundColor Yellow }
    Write-Info "Kept:"
    if (-not $removeConfig)  { Write-Host "    + $ConfigPath" }
    if (-not $removeAuth) {
        foreach ($d in $userDataDirs) { Write-Host "    + $d" }
    }
    if (-not $removeBackups) { Write-Host "    + $backupsDir" }
    Write-Host "    + $PSScriptRoot  (management scripts: cpa.ps1 / cpa.cmd / SCRIPTS.md)"

    if (-not $Yes) {
        $ans = Read-Host 'Type YES to proceed'
        if ($ans -ne 'YES') { Write-Info 'Aborted.'; return }
    }

    # Stop any running instance first (so we can delete the exe).
    $procs = Get-CpaRunning
    if ($procs) {
        Write-Info "Stopping cli-proxy-api.exe (PID $($procs.Id -join ','))"
        $procs | Stop-Process -Force
        Start-Sleep -Milliseconds 400
    }

    $errors = @()
    foreach ($f in $releaseFiles) {
        $p = Join-Path $InstallDir $f
        if (Test-Path $p) {
            try { Remove-Item -Force $p -ErrorAction Stop; Write-Ok "removed $f" }
            catch { $errors += "$f : $($_.Exception.Message)" }
        }
    }
    if ($removeConfig -and (Test-Path $ConfigPath)) {
        try { Remove-Item -Force $ConfigPath; Write-Ok "removed $ConfigName" }
        catch { $errors += "config.yaml : $($_.Exception.Message)" }
    }
    if ($removeAuth) {
        foreach ($d in $userDataDirs) {
            if (-not (Test-Path $d)) { continue }
            try { Remove-Item -Recurse -Force $d; Write-Ok "removed $d" }
            catch { $errors += "$d : $($_.Exception.Message)" }
        }
    }
    if ($removeBackups -and (Test-Path $backupsDir)) {
        try { Remove-Item -Recurse -Force $backupsDir; Write-Ok "removed backups/" }
        catch { $errors += "backups/ : $($_.Exception.Message)" }
    }

    if ($RemoveFromPath) {
        $pathTarget = $PSScriptRoot
        $current = [Environment]::GetEnvironmentVariable('Path', 'User')
        if ($current) {
            $parts = $current.Split(';') | Where-Object { $_ -and ($_ -ne $pathTarget) -and ($_ -ne $InstallDir) }
            [Environment]::SetEnvironmentVariable('Path', ($parts -join ';'), 'User')
            Write-Ok "Removed $pathTarget from user PATH."
        }
    }

    if ($errors.Count) {
        Write-Warn "Completed with errors:"
        foreach ($e in $errors) { Write-Host "    ! $e" -ForegroundColor Yellow }
    } else {
        Write-Ok "Uninstall complete."
    }
    Write-Info "To remove this folder entirely, close any shell here and delete: $InstallDir"
}

# =========================================================================
#  Subcommand: start
# =========================================================================
function Invoke-Start {
    [CmdletBinding()]
    param(
        [switch]$Background,
        [switch]$Tui,
        [switch]$Standalone,
        [string]$Config,
        [string]$LogFile,
        [string[]]$ExtraArgs,
        [switch]$Force
    )
    if (-not (Test-Path $ExePath)) { throw "cli-proxy-api.exe not found in $InstallDir" }
    if (-not $Config)  { $Config  = $ConfigPath }
    if (-not $LogFile) { $LogFile = $DefaultLog }
    if (-not (Test-Path $Config)) { throw "Config file not found: $Config" }

    $running = Get-CpaRunning
    if ($running) {
        if ($Force) {
            Write-Info "Stopping running instance (PID $($running.Id -join ','))"
            $running | Stop-Process -Force
            Start-Sleep -Milliseconds 500
        } else {
            Write-Warn "cli-proxy-api.exe already running (PID $($running.Id -join ',')). Use -Force to replace it."
            return
        }
    }

    $info = Get-ConfigPortInfo -Path $Config

    $argList = @('-config', $Config)
    if ($Tui)        { $argList += '-tui' }
    if ($Standalone) { $argList += '-standalone' }
    if ($ExtraArgs)  { $argList += $ExtraArgs }

    if ($Background) {
        if ($Tui) { throw "-Tui cannot be combined with -Background (TUI needs a console)." }

        if (Test-Path $LogFile) {
            $rot = "$LogFile.1"
            if (Test-Path $rot) { Remove-Item $rot -Force }
            Move-Item $LogFile $rot
        }
        $errLog = "$LogFile.err"
        if (Test-Path $errLog) { Remove-Item $errLog -Force }

        Write-Info "Launching in background ..."
        Write-Info "  exe  : $ExePath"
        Write-Info "  args : $($argList -join ' ')"
        Write-Info "  log  : $LogFile"

        $p = Start-Process -FilePath $ExePath `
            -ArgumentList $argList `
            -WorkingDirectory $InstallDir `
            -WindowStyle Hidden `
            -RedirectStandardOutput $LogFile `
            -RedirectStandardError $errLog `
            -PassThru

        Start-Sleep -Milliseconds 800
        $alive = Get-Process -Id $p.Id -ErrorAction SilentlyContinue
        if (-not $alive) {
            Write-Warn "Process exited immediately. See: $LogFile / $errLog"
            if (Test-Path $errLog) { Get-Content -Tail 30 $errLog | ForEach-Object { Write-Host $_ } }
            return
        }
        Write-Ok "Started (PID $($p.Id))"
        if ($info.Port) {
            $scheme = if ($info.Tls) { 'https' } else { 'http' }
            Write-Info "Listening on ${scheme}://localhost:$($info.Port)"
        }
        Write-Info "Stop with: cpa stop"
    } else {
        Write-Info "Launching in foreground ... (Ctrl+C to stop)"
        Write-Info "  args : $($argList -join ' ')"
        if ($info.Port -and -not $Tui) {
            $scheme = if ($info.Tls) { 'https' } else { 'http' }
            Write-Info "Listening on ${scheme}://localhost:$($info.Port)"
        }
        & $ExePath @argList
        exit $LASTEXITCODE
    }
}

# =========================================================================
#  Subcommand: stop / restart / status
# =========================================================================
function Invoke-Stop {
    [CmdletBinding()] param()
    $running = Get-CpaRunning
    if (-not $running) { Write-Info "cli-proxy-api.exe is not running."; return }
    Write-Info "Stopping PID $($running.Id -join ',')"
    $running | Stop-Process -Force
    Start-Sleep -Milliseconds 300
    $still = Get-CpaRunning
    if ($still) { Write-Err "Failed to stop: PID $($still.Id -join ',')" } else { Write-Ok "Stopped." }
}

function Invoke-Restart {
    [CmdletBinding()]
    param([switch]$Background)
    Invoke-Stop
    # Keep the default (foreground) unless Background was requested.
    if ($Background) { Invoke-Start -Background } else { Invoke-Start }
}

function Invoke-Status {
    [CmdletBinding()] param()
    Write-Info "InstallDir : $InstallDir"
    if ($env:CPA_INSTALL_DIR) { Write-Info '  (from $env:CPA_INSTALL_DIR)' }
    elseif ($InstallDir -eq $PSScriptRoot) { Write-Info "  (cpa-manager folder itself)" }
    else { Write-Info "  (auto-detected parent of cpa-manager)" }
    $v = Get-InstalledVersion
    if ($v) { Write-Info "Version    : v$v" } else { Write-Warn "Version    : (not installed, run: cpa install)" }
    $info = Get-ConfigPortInfo
    $running = Get-CpaRunning
    if ($running) {
        $scheme = if ($info.Tls) { 'https' } else { 'http' }
        $addr = if ($info.Port) { "${scheme}://localhost:$($info.Port)" } else { '(port unknown)' }
        Write-Ok "Running : PID $($running.Id -join ',')  -> $addr"
        try {
            $tcp = Get-NetTCPConnection -OwningProcess $running.Id[0] -State Listen -ErrorAction SilentlyContinue |
                   Select-Object -First 5
            foreach ($c in $tcp) { Write-Host ("    listen {0}:{1}" -f $c.LocalAddress, $c.LocalPort) }
        } catch {}
    } else {
        Write-Warn "Running : no"
    }
}

# =========================================================================
#  Subcommand: version
# =========================================================================
# Print the locally installed version and the latest (or pinned) release on
# GitHub, side-by-side with an update hint when they differ.
function Invoke-Version {
    [CmdletBinding()]
    param(
        [string]$Tag,
        [string]$Proxy
    )
    $local = Get-InstalledVersion
    if ($local) { Write-Info ("Installed : v{0}" -f $local) }
    else        { Write-Warn  "Installed : (not detected)" }

    $apiUrl = if ($Tag) {
        "https://api.github.com/repos/$Repo/releases/tags/$(Normalize-Tag $Tag)"
    } else {
        "https://api.github.com/repos/$Repo/releases/latest"
    }

    Write-Info "Fetching $(if ($Tag) { 'release ' + (Normalize-Tag $Tag) } else { 'latest release' }) from GitHub ..."
    try {
        $release = (Invoke-GitHubApiWeb -Uri $apiUrl -ProxyUrl $Proxy).Content | ConvertFrom-Json
    } catch {
        Write-Warn "Could not reach GitHub: $($_.Exception.Message) (set `$env:GH_TOKEN=<token> if rate-limited)"
        return
    }

    $remoteTag     = $release.tag_name
    $remoteVersion = $remoteTag.TrimStart('v')
    $published     = $release.published_at
    Write-Info ("Remote    : {0}  (published {1})" -f $remoteTag, $published)

    if (-not $local) {
        Write-Warn "No local install. Run 'cpa update' to install $remoteTag."
        return
    }

    if ($local -eq $remoteVersion) {
        if ($Tag) { Write-Ok "Matches pinned release." } else { Write-Ok "Up to date." }
    } elseif ($Tag) {
        Write-Warn "Differs from pinned release: v$local vs $remoteTag"
        Write-Info "Run 'cpa update -Version $remoteTag' to switch to this tag."
    } else {
        Write-Warn "Update available: v$local -> $remoteTag"
        Write-Info "Run 'cpa update' to upgrade."
    }
}

# =========================================================================
#  Subcommand: backup / restore
# =========================================================================
# Snapshots config.yaml + the resolved auth-dir into a timestamped zip under
# ./backups. Supports listing and restoring existing backups.
function Resolve-AuthDir {
    param([string]$ConfigFile = $ConfigPath)
    $raw = '~/.cli-proxy-api'
    if (Test-Path $ConfigFile) {
        try {
            $text = Get-Content -Raw -Path $ConfigFile
            if ($text -match '(?m)^\s*auth-dir:\s*"?([^"\r\n]+?)"?\s*$') { $raw = $Matches[1] }
        } catch {}
    }
    if ($raw.StartsWith('~')) {
        $raw = Join-Path $HOME $raw.TrimStart('~','/','\')
    }
    return [IO.Path]::GetFullPath($raw)
}

# Return every user-home data directory that might belong to cli-proxy-api.
# Primary: whatever auth-dir resolves to (may be overridden in config.yaml).
# Legacy:  ~/.cli-proxy-api and ~/cliproxyapi (older default locations).
# Result is de-duplicated and filtered to only existing directories.
function Get-UserDataDirs {
    $candidates = @(
        (Resolve-AuthDir),
        (Join-Path $HOME '.cli-proxy-api'),
        (Join-Path $HOME 'cliproxyapi')
    )
    $seen = @{}
    $out = @()
    foreach ($c in $candidates) {
        try { $full = [IO.Path]::GetFullPath($c) } catch { continue }
        $key = $full.ToLowerInvariant()
        if ($seen.ContainsKey($key)) { continue }
        $seen[$key] = $true
        if (Test-Path $full) { $out += $full }
    }
    return ,$out
}

function Invoke-Backup {
    [CmdletBinding(DefaultParameterSetName='Create')]
    param(
        [Parameter(ParameterSetName='List')]   [switch]$List,
        [Parameter(ParameterSetName='Restore')] [string]$Restore,
        [Parameter(ParameterSetName='Create')]  [string]$Name,
        [string]$Dir
    )
    if (-not $Dir) { $Dir = Join-Path $InstallDir 'backups' }
    if (-not (Test-Path $Dir)) { New-Item -ItemType Directory -Path $Dir | Out-Null }

    if ($List) {
        $items = Get-ChildItem -Path $Dir -Filter 'cpa-*.zip' -File -ErrorAction SilentlyContinue |
                 Sort-Object LastWriteTime -Descending
        if (-not $items) { Write-Info "No backups in $Dir"; return }
        Write-Info "Backups in $Dir :"
        $items | ForEach-Object {
            Write-Host ('    {0}  {1,10:N0} B  {2}' -f $_.Name, $_.Length, $_.LastWriteTime)
        }
        return
    }

    if ($Restore) {
        $zipPath = if (Test-Path $Restore) { (Resolve-Path $Restore).Path }
                   elseif (Test-Path (Join-Path $Dir $Restore)) { (Resolve-Path (Join-Path $Dir $Restore)).Path }
                   else { throw "Backup not found: $Restore" }
        if (Get-CpaRunning) {
            throw "cli-proxy-api.exe is running. Run 'cpa stop' before restoring."
        }
        $authDir = Resolve-AuthDir
        Write-Warn "About to restore from: $zipPath"
        Write-Warn "  -> config.yaml at $ConfigPath"
        Write-Warn "  -> auth-dir   at $authDir"
        $ans = Read-Host 'Type YES to proceed'
        if ($ans -ne 'YES') { Write-Info 'Aborted.'; return }

        # Safety backup of current state before overwriting
        $safety = Join-Path $Dir ("pre-restore-" + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.zip')
        Write-Info "Taking safety snapshot -> $(Split-Path $safety -Leaf)"
        New-BackupArchive -AuthDir $authDir -Destination $safety | Out-Null

        # Extract into a temp dir, then move into place atomically.
        $stage = Join-Path ([IO.Path]::GetTempPath()) ("cpa-restore-" + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $stage | Out-Null
        try {
            Expand-Archive -Path $zipPath -DestinationPath $stage -Force
            $srcCfg = Join-Path $stage 'config.yaml'
            if (Test-Path $srcCfg) {
                Copy-Item -Path $srcCfg -Destination $ConfigPath -Force
                Write-Ok "Restored config.yaml"
            }
            $srcAuth = Join-Path $stage 'auth-dir'
            if (Test-Path $srcAuth) {
                if (Test-Path $authDir) { Remove-Item -Recurse -Force $authDir }
                New-Item -ItemType Directory -Path $authDir -Force | Out-Null
                Copy-Item -Path (Join-Path $srcAuth '*') -Destination $authDir -Recurse -Force
                Write-Ok "Restored auth-dir ($authDir)"
            }
        } finally {
            Remove-Item -Recurse -Force $stage -ErrorAction SilentlyContinue
        }
        Write-Ok "Restore complete. Safety snapshot kept at $safety"
        return
    }

    # Create mode
    $stamp   = Get-Date -Format 'yyyyMMdd-HHmmss'
    $suffix  = if ($Name) { "-$Name" } else { '' }
    $zipPath = Join-Path $Dir ("cpa-$stamp$suffix.zip")
    $authDir = Resolve-AuthDir
    Write-Info "Creating backup ..."
    Write-Info "  config   : $ConfigPath"
    Write-Info "  auth-dir : $authDir"
    Write-Info "  output   : $zipPath"
    New-BackupArchive -AuthDir $authDir -Destination $zipPath | Out-Null
    $size = (Get-Item $zipPath).Length
    Write-Ok ("Backup written ({0:N0} B)" -f $size)
}

# Create a fresh zip with:
#   config.yaml  (top-level)
#   auth-dir/*   (everything under the resolved auth directory)
function New-BackupArchive {
    param([Parameter(Mandatory=$true)][string]$AuthDir,
          [Parameter(Mandatory=$true)][string]$Destination)
    $stage = Join-Path ([IO.Path]::GetTempPath()) ("cpa-bkup-" + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $stage | Out-Null
    $prevProgress = $ProgressPreference
    $ProgressPreference = 'SilentlyContinue'
    try {
        if (Test-Path $ConfigPath) {
            Copy-Item -Path $ConfigPath -Destination (Join-Path $stage 'config.yaml') -Force
        }
        if (Test-Path $AuthDir) {
            $dst = Join-Path $stage 'auth-dir'
            New-Item -ItemType Directory -Path $dst -Force | Out-Null
            Copy-Item -Path (Join-Path $AuthDir '*') -Destination $dst -Recurse -Force -ErrorAction SilentlyContinue
        }
        if (Test-Path $Destination) { Remove-Item -Force $Destination }
        Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $Destination -Force
        return $Destination
    } finally {
        $ProgressPreference = $prevProgress
        Remove-Item -Recurse -Force $stage -ErrorAction SilentlyContinue
    }
}

# =========================================================================
#  Help + interactive menu
# =========================================================================
function Show-Help {
    Get-Help -Full $MyInvocation.ScriptName 2>$null | Out-Null
    @"
cpa - CLIProxyAPI controller

Usage:
  cpa                                 # interactive menu
  cpa <command> [options...]

Commands:
  install    Fresh install: download release, create config.yaml from
             config.example.yaml, optionally add to PATH.
             Options: -Version <tag> -Proxy <url> -Force -AddToPath

  update     Pull latest release, verify SHA-256, merge config diffs.
             Options: -Version <tag> -Force -Restart -NoStop -Proxy <url>
                      -KeepArchive -SkipConfigSync

  uninstall  Stop instance, remove release artifacts. User data preserved
             by default (config.yaml, auth-dir, backups/).
             Options: -Purge -KeepConfig -KeepAuth -KeepBackups
                      -RemoveFromPath -Yes

  start      Launch cli-proxy-api.exe.
             Options: -Background -Tui -Standalone -Config <path>
                      -LogFile <path> -ExtraArgs <args...> -Force

  stop       Kill the running cli-proxy-api.exe (if any).

  restart    Stop then start. Options: -Background

  status     Show installed version, running PID, listening ports.

  version    Compare installed vs latest GitHub release.
             Options: -Tag <release> -Proxy <url>

  backup     Snapshot config.yaml + auth-dir into ./backups/cpa-*.zip.
             Options: -Name <tag> -Dir <path> -List -Restore <file>

  help     Show this message.

Examples:
  cpa install -AddToPath
  cpa update -Force
  cpa update -Version v6.9.30 -Restart
  cpa start -Background
  cpa start -Tui -Standalone
  cpa restart -Background
  cpa backup
  cpa backup -Name pre-v7
  cpa backup -List
  cpa backup -Restore cpa-20260424-120000.zip
  cpa uninstall
  cpa uninstall -Purge -RemoveFromPath -Yes
"@ | Write-Host
}

function Invoke-InteractiveMenu {
    while ($true) {
        Write-Host ''
        Write-Host '==== CLI Proxy API Controller ====' -ForegroundColor Cyan
        $v = Get-InstalledVersion
        $running = Get-CpaRunning
        $info = Get-ConfigPortInfo
        $verStr  = if ($v) { "v$v" } else { '(not detected)' }
        $runStr  = if ($running) {
            $scheme = if ($info.Tls) { 'https' } else { 'http' }
            $addr = if ($info.Port) { "${scheme}://localhost:$($info.Port)" } else { '' }
            "running (PID $($running.Id -join ',')) $addr"
        } else { 'stopped' }
        Write-Host ("Version: {0}   Status: {1}" -f $verStr, $runStr)
        Write-Host ''
        Write-Host '   [1] install          - first-time install (generates config.yaml)'
        Write-Host '   [2] update           - pull latest release'
        Write-Host '   [3] update --force   - reinstall current release'
        Write-Host '   [4] start (bg)       - launch in background'
        Write-Host '   [5] start (fg)       - launch in foreground'
        Write-Host '   [6] start --tui      - terminal UI'
        Write-Host '   [7] stop'
        Write-Host '   [8] restart (bg)'
        Write-Host '   [9] status'
        Write-Host '  [10] version          - local vs latest remote'
        Write-Host '  [11] backup           - snapshot config + auth-dir'
        Write-Host '  [12] list backups'
        Write-Host '  [13] uninstall        - remove release artifacts (keeps user data)'
        Write-Host '   [0] exit'
        $choice = Read-Host 'Select'

        switch ($choice) {
            '1'  { Invoke-Install }
            '2'  { Invoke-Update }
            '3'  { Invoke-Update -Force }
            '4'  { Invoke-Start  -Background -Force }
            '5'  { Invoke-Start  -Force; return }
            '6'  { Invoke-Start  -Tui -Force; return }
            '7'  { Invoke-Stop }
            '8'  { Invoke-Stop; Invoke-Start -Background }
            '9'  { Invoke-Status }
            '10' { Invoke-Version }
            '11' { Invoke-Backup }
            '12' { Invoke-Backup -List }
            '13' { Invoke-Uninstall }
            '0'  { return }
            ''   { continue }
            default { Write-Warn "Unknown option: $choice" }
        }
    }
}

# =========================================================================
#  Dispatcher
# =========================================================================
# Parse raw CLI args (array of strings) into @positional + @named hashtable,
# using the target function's parameter metadata so switches are recognized
# and prefix matching works (e.g. -Bg -> -Background).
function Invoke-Subcommand {
    param([string]$FuncName, [string[]]$RawArgs)
    $cmd = Get-Command $FuncName -CommandType Function
    $paramNames = @($cmd.Parameters.Keys)
    $switches   = @($cmd.Parameters.Values |
        Where-Object { $_.ParameterType -eq [switch] } |
        ForEach-Object { $_.Name })

    $named = @{}
    $positional = @()
    for ($i = 0; $i -lt $RawArgs.Count; $i++) {
        $a = $RawArgs[$i]
        if ($a -match '^-{1,2}(?<name>[A-Za-z][A-Za-z0-9_]*)(:(?<val>.*))?$') {
            $short = $Matches['name']
            $inline = $Matches['val']
            $matches2 = @($paramNames | Where-Object { $_ -like "$short*" })
            $full = if ($matches2.Count -eq 1) { $matches2[0] } else { $short }
            if ($null -ne $inline -and $inline -ne '') {
                $named[$full] = $inline
            } elseif ($switches -contains $full) {
                $named[$full] = $true
            } elseif (($i + 1) -lt $RawArgs.Count -and ($RawArgs[$i + 1] -notmatch '^-[A-Za-z]')) {
                $named[$full] = $RawArgs[$i + 1]
                $i++
            } else {
                $named[$full] = $true
            }
        } else {
            $positional += $a
        }
    }
    & $FuncName @positional @named
}

switch ($Command.ToLower()) {
    ''        { Invoke-InteractiveMenu }
    'update'  { Invoke-Subcommand 'Invoke-Update'  $Rest }
    'start'   { Invoke-Subcommand 'Invoke-Start'   $Rest }
    'stop'    { Invoke-Subcommand 'Invoke-Stop'    $Rest }
    'restart' { Invoke-Subcommand 'Invoke-Restart' $Rest }
    'status'    { Invoke-Subcommand 'Invoke-Status'    $Rest }
    'version'   { Invoke-Subcommand 'Invoke-Version'   $Rest }
    'backup'    { Invoke-Subcommand 'Invoke-Backup'    $Rest }
    'install'   { Invoke-Subcommand 'Invoke-Install'   $Rest }
    'uninstall' { Invoke-Subcommand 'Invoke-Uninstall' $Rest }
    'help'    { Show-Help }
    '-h'      { Show-Help }
    '--help'  { Show-Help }
    '/?'      { Show-Help }
    default   {
        Write-Err "Unknown command: $Command"
        Show-Help
        exit 1
    }
}
