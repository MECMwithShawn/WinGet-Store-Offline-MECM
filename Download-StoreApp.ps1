<#
.SYNOPSIS
    Collect a Windows desktop Store release for disconnected deployment using WinGet.
.DESCRIPTION
    Review source and publisher terms in WinGet. The default requires a matching
    license. Use -SkipLicense only when separate authorization covers deployment
    without an XML file. No other download service is tried on failure.
.PARAMETER WithLicense
    Compatibility switch. The license is requested by default.
.PARAMETER Force
    Replace the local release only after a fresh download passes validation.
.EXAMPLE
    .\Download-StoreApp.ps1
    Prompts for app names and shows numbered Store matches to pick from.
.EXAMPLE
    .\Download-StoreApp.ps1 -Id 9N318R854RHH -Arch x64
#>
[CmdletBinding()]
param(
    [string[]]$Id,
    [ValidateSet('x64','x86','arm64')][string]$Arch='x64',
    [string]$OutDir='C:\StoreDownloads',
    [switch]$Force,
    [switch]$WithLicense,
    [switch]$SkipLicense
)
$ErrorActionPreference='Stop'
. "$PSScriptRoot/StorePackage.ps1"
if ($WithLicense -and $SkipLicense) { throw 'Choose one licensing mode.' }
$null = Get-Command winget -ErrorAction Stop
$root = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutDir)
$null = [IO.Directory]::CreateDirectory($root)
# WinGet saves files to <OutDir>\.p-xxxxxxxx\w\Dependencies\<package file>; package file names reach ~90 characters
# and Windows paths stop at 260. Fail early with a clear message instead of WinGet's 0x8A150008.
if ($root.Length -gt 140) { throw "Output folder path is $($root.Length) characters; keep it under 140 (for example -OutDir C:\StoreDownloads)." }

# Anonymous Store name search (the same msstore endpoint WinGet uses), so results can be numbered.
function Search-StoreApp {
    param([string]$Term)
    $body = @{ Query = @{ KeyWord = $Term; MatchType = 'Substring' } } | ConvertTo-Json
    $resp = Invoke-RestMethod -Uri 'https://storeedgefd.dsx.mp.microsoft.com/v9.0/manifestSearch' -Method Post -ContentType 'application/json' -Body $body
    @($resp.Data | Where-Object { $_.PackageIdentifier } | ForEach-Object {
        [pscustomobject]@{ Id = $_.PackageIdentifier; Name = $_.PackageName }
    })
}

# Returns @{ Id; Name } or $null when the user skips.
function Resolve-StoreProduct {
    param([string]$Query)
    $Query = $Query.Trim()
    if (!$Query) { throw 'Enter an app name or product ID.' }
    if ($Query -match '^(winget|app ?installer|winget-cli|Microsoft\.DesktopAppInstaller)$') { return [pscustomobject]@{ Id = '9NBLGGH4NNS1'; Name = 'App Installer' } }
    if ($Query -match '^https://(?:apps|www)\.microsoft\.com/(?:[^/?#]+/)*([A-Za-z0-9]{12,14})(?:[/?#]|$)') { $Query = $Matches[1] }
    if ($Query -match '^[A-Za-z0-9]{12,14}$') { return [pscustomobject]@{ Id = $Query.ToUpperInvariant(); Name = $null } }
    if ([Console]::IsInputRedirected) { throw 'Supply the exact Store product ID for unattended use.' }
    $hits = @(Search-StoreApp $Query)
    if (!$hits.Count) { Write-Warning "No Store matches for '$Query'."; return $null }
    Write-Host "Matches for '$Query':" -ForegroundColor Yellow
    for ($i = 0; $i -lt $hits.Count; $i++) { Write-Host ('  [{0}] {1}  ({2})' -f ($i + 1), $hits[$i].Name, $hits[$i].Id) }
    $sel = Read-Host 'Pick a number (blank to skip)'
    if (!$sel.Trim()) { return $null }
    $n = 0
    if (![int]::TryParse($sel, [ref]$n) -or $n -lt 1 -or $n -gt $hits.Count) { Write-Warning 'Invalid selection.'; return $null }
    $hits[$n - 1]
}

# Runs winget.exe on the console directly and returns its exit code. Piping it (| Out-Host) holds back
# unfinished lines, so the "[Y] Yes [N] No:" prompt would only appear after the answer was typed.
function Invoke-WinGet {
    param([string[]]$Options)
    $cmd = Get-Command winget
    if ($cmd.CommandType -eq 'Application') {
        $quoted = $Options | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }
        return (Start-Process -FilePath $cmd.Source -ArgumentList $quoted -NoNewWindow -Wait -PassThru).ExitCode
    }
    & winget @Options | Out-Host   # a PowerShell wrapper or test double
    $LASTEXITCODE
}

function Save-StoreRelease {
    param([string]$ProductId)
    # Keep these names short: WinGet renames each file into $raw, and the whole path must stay
    # under the 260-character Windows limit (an extracted ZIP in Downloads is already ~120).
    $token = [guid]::NewGuid().ToString('N').Substring(0,8)
    $work = Join-Path $root ".p-$token"
    $raw = Join-Path $work 'w'
    $flat = Join-Path $work 'r'
    $null = [IO.Directory]::CreateDirectory($flat)
    try {
        # No --platform: apps such as Microsoft Journal ship only a Universal package, and WinGet
        # rejects those for Windows.Desktop with "No applicable Microsoft Store package found".
        $options = @('download','--id',$ProductId,'--exact','--source','msstore',
            '--architecture',$Arch,'--download-directory',$raw)
        if ($SkipLicense) { $options += '--skip-license' }
        $code = Invoke-WinGet $options
        if ($code -ne 0) { throw "WinGet download failed ($code)." }

        $items = @(Get-ChildItem -LiteralPath $raw -Recurse -File -Force)
        # WinGet puts main packages in the top folder and names their platform (_Desktop_, _Universal_, ...).
        # If an app has one per platform, keep the desktop package, or else the Universal one.
        $mains = @($items | Where-Object { $_.DirectoryName -eq (Get-Item -LiteralPath $raw).FullName -and $_.Extension -in '.appx','.msix','.appxbundle','.msixbundle' })
        if ($mains.Count -gt 1) {
            $keep = @($mains | Where-Object Name -match '_Desktop_')
            if (!$keep.Count) { $keep = @($mains | Where-Object Name -match '_Universal_') }
            if ($keep.Count -eq 1) {
                Write-Host "Several platform packages found. Keeping $($keep[0].Name)."
                $drop = @($mains | Where-Object Name -ne $keep[0].Name | ForEach-Object FullName)
                $items = @($items | Where-Object FullName -notin $drop)
            }
        }
        $licenses = @($items | Where-Object Name -like '*_License.xml')
        $licenseHash = $null
        if (!$SkipLicense) {
            if ($licenses.Count -ne 1 -or $licenses[0].Name -ne "$($ProductId)_License.xml" -or !$licenses[0].Length) {
                throw "Expected one $($ProductId)_License.xml from WinGet."
            }
            $doc = New-Object System.Xml.XmlDocument
            $doc.XmlResolver = $null
            $doc.Load($licenses[0].FullName)
            $licenseHash = Get-StoreHash $licenses[0].FullName
            [IO.File]::Move($licenses[0].FullName,(Join-Path $flat $licenses[0].Name))
        } elseif ($licenses.Count) { throw 'Unexpected license in a package-only download.' }

        foreach ($item in $items) {
            if ($item.Extension -in '.appx','.msix','.appxbundle','.msixbundle') {
                [IO.File]::Move($item.FullName,(Join-Path $flat $item.Name))
            }
        }
        $plan = @(Get-StorePlan $flat $Arch -CheckSignatures)
        $main = $plan[-1].Identity
        if ($plan[-1].SkipsLicenseCheck) {
            Write-Host "$($main.PackageName) declares appLicensing: Windows skips the license check when it opens."
        } elseif ($SkipLicense) {
            Write-Warning "$($main.PackageName) does not declare appLicensing. Without a license, expect it not to open on an offline PC. If it does open, that PC already has a license for it. Download it again without -SkipLicense to get the license."
        }
        [ordered]@{
            ProductId=$ProductId; Package=$main.PackageName; Version=$main.Version
            Publisher=$main.Publisher; Arch=$Arch; LicenseHash=$licenseHash
            LicenseRequested=(!$SkipLicense)
        } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $flat 'StoreRelease.json') -Encoding UTF8
        $null = & "$PSScriptRoot/docs/video-guides/PackageManifest.ps1" -Mode Create -Directory $flat
        $hash = Get-StoreHash (Join-Path $flat 'manifest-sha256.csv')
        $null = Test-StoreRelease $flat $Arch $hash

        $parent = Join-Path $root "$ProductId-$Arch"
        $null = [IO.Directory]::CreateDirectory($parent)
        $dest = Join-Path $parent $main.Version
        $backup = Join-Path $root ".previous-$token"
        if ([IO.Directory]::Exists($dest)) {
            if (!$Force) {
                # Every download carries a freshly issued license, so the new manifest never matches an
                # earlier one. Check the existing release against its own manifest and keep it.
                $existingHash = Get-StoreHash (Join-Path $dest 'manifest-sha256.csv')
                $existing = Test-StoreRelease $dest $Arch $existingHash
                if ($existing.Receipt.LicenseRequested -eq [bool]$SkipLicense) {
                    throw "$dest was downloaded $(if ($SkipLicense) { 'with' } else { 'without' }) a license. Use -Force to replace it with this new download, or another -OutDir to keep both."
                }
                Write-Host "Already downloaded and verified: $dest (kept). Use -Force to replace it with this new download."
                Write-Host "Manifest SHA-256: $existingHash"
                return [pscustomobject]@{Directory=$dest; ManifestHash=$existingHash}
            }
            [IO.Directory]::Move($dest,$backup)
        }
        try { [IO.Directory]::Move($flat,$dest) }
        catch {
            if ([IO.Directory]::Exists($backup)) { [IO.Directory]::Move($backup,$dest) }
            throw
        }
        if ([IO.Directory]::Exists($backup)) { Write-Warning "Previous release retained for manual review at $backup" }
        Write-Host "Verified $($main.PackageName) $($main.Version) from $ProductId. Protect the manifest hash separately."
        Write-Host "Manifest SHA-256: $hash"   # the table below cuts it off in a narrow window
        [pscustomobject]@{Directory=$dest; ManifestHash=$hash}
    } finally {
        if ([IO.Directory]::Exists($work)) { [IO.Directory]::Delete($work,$true) }
    }
}

if (!$Id) {
    if ([Console]::IsInputRedirected) { throw 'Supply -Id.' }
    $Id = @()
    do {
        $entry = Read-Host 'Store product ID, link or search term (blank to finish)'
        if ($entry.Trim()) { $Id += $entry.Trim() }
    } while ($entry.Trim())
    if (!$Id) { throw 'No app selected.' }
}
$failed = @()
foreach ($query in $Id) {
    try {
        $product = Resolve-StoreProduct $query
        if (!$product) { continue }
        Save-StoreRelease $product.Id
    }
    catch { $failed += "$query - $($_.Exception.Message)" }
}
if ($failed.Count) { throw ($failed -join [Environment]::NewLine) }
