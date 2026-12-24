<#
.SYNOPSIS
    Provisions one Microsoft Store package for all users. Publish-MECMStoreApp.ps1 stages this script
    next to the package and runs it as SYSTEM, from Software Center, a required deployment or an OSD
    task sequence. No internet connection is used.

.DESCRIPTION
    Reads StoreApp.json (written by the publisher) from its own folder, then:
      1. does nothing when this version or a newer one is already provisioned;
      2. checks that the frameworks the app declares are on the device;
      3. runs Add-AppxProvisionedPackage with the license choice it was given;
      4. confirms the package is provisioned.

    Exactly one of -SkipLicense and -LicensePath is required. A failed licensed install is reported as
    a failure and never retried without the license. -SkipLicense is only for apps that do not need one.

    A success here means the package is provisioned. It does not prove the app opens: that needs a
    signed-in user on a disconnected device.

.NOTES
    Log          %windir%\Logs\StoreAppsOffline\<package>.log
    Record       HKLM\SOFTWARE\StoreAppsOffline\<package>
    Exit codes   0 done, 3010 done but restart needed, 10 unsupported environment or damaged content,
                 11 license problem, 12 missing framework, 13 not provisioned after the install.
                 Anything else is the Windows error itself, for example 0xC1570118.
#>
[CmdletBinding()]
param([switch]$SkipLicense, [string]$LicensePath)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

# Appx cmdlets need the 64-bit PowerShell. Restart there if MECM was told to run this as 32-bit.
if ([Environment]::Is64BitOperatingSystem -and ![Environment]::Is64BitProcess) {
    $argsBack = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath)
    if ($SkipLicense) { $argsBack += '-SkipLicense' }
    if ($LicensePath) { $argsBack += '-LicensePath', $LicensePath }
    & "$env:windir\Sysnative\WindowsPowerShell\v1.0\powershell.exe" @argsBack
    exit $LASTEXITCODE
}

$logDir = Join-Path $env:windir 'Logs\StoreAppsOffline'
$null = New-Item -ItemType Directory -Path $logDir -Force
$script:log = Join-Path $logDir 'Install-StoreApp.log'
function Write-Log {
    param([string]$Text)
    $line = '{0:yyyy-MM-dd HH:mm:ss}  {1}' -f (Get-Date), $Text
    Add-Content -LiteralPath $script:log -Value $line -Encoding UTF8
    Write-Output $line
}
function Stop-Install {
    param([int]$Code, [string]$Text)
    Write-Log ('FAILED ({0}): {1}' -f $(if ($Code -lt 0) { '0x{0:X8}' -f $Code } else { $Code }), $Text)
    exit $Code
}
function Get-ErrorCode {
    # DISM keeps the useful code in the text or in an inner exception, so look at both.
    param($ErrorRecord)
    $known = foreach ($m in [regex]::Matches(($ErrorRecord | Out-String) + $ErrorRecord.Exception.ToString(), '0x[0-9A-Fa-f]{8}')) { [Convert]::ToInt32($m.Value, 16) }
    $known = @($known | Where-Object { $_ -lt 0 })
    if ($known.Count) { return $known[0] }
    for ($e = $ErrorRecord.Exception; $e; $e = $e.InnerException) { if ($e.HResult -lt 0 -and $e.HResult -ne -2146233088) { return $e.HResult } }
    return 1
}

$app = $null
try { $app = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'StoreApp.json') -Raw -Encoding UTF8 | ConvertFrom-Json }
catch { Stop-Install 10 "StoreApp.json could not be read: $($_.Exception.Message)" }
$recordName = if ($app.IsFramework) { "$($app.Name)_$($app.Architecture)" } else { $app.Name }
$script:log = Join-Path $logDir "$recordName.log"
$recordKey = "HKLM:\SOFTWARE\StoreAppsOffline\$recordName"
$target = [version]$app.Version

function Get-ProvisionedCopy {
    # PackageName is Name_Version_Architecture_Resource_PublisherId. A bundle is provisioned under the
    # bundle's version, which is the version StoreApp.json holds.
    foreach ($p in (Get-AppxProvisionedPackage -Online)) {
        $part = $p.PackageName -split '_'
        if ($part.Count -eq 5 -and $part[0] -eq $app.Name -and $part[4] -eq $app.PublisherId -and $part[2] -in @($app.Architectures)) {
            [pscustomobject]@{ FullName = $p.PackageName; Version = [version]$part[1] }
        }
    }
}
function Get-DeviceCopy {
    # Every copy on the device, for any user or only staged. Provisioned or not is a separate question.
    param([string]$Name, [string]$PublisherId, [string[]]$Architectures, [string[]]$Types)
    foreach ($type in $Types) {
        foreach ($p in (Get-AppxPackage -AllUsers -Name $Name -PackageTypeFilter $type)) {
            if ($p.Name -eq $Name -and $p.PublisherId -eq $PublisherId -and "$($p.Architecture)" -in $Architectures) {
                [pscustomobject]@{ FullName = $p.PackageFullName; Version = [version]"$($p.Version)" }
            }
        }
    }
}
function Save-Record {
    param([hashtable]$Values)
    if (!(Test-Path -LiteralPath $recordKey)) { $null = New-Item -Path $recordKey -Force }
    foreach ($name in $Values.Keys) {
        $type = if ($Values[$name] -is [int]) { 'DWord' } else { 'String' }
        $null = New-ItemProperty -LiteralPath $recordKey -Name $name -Value $Values[$name] -PropertyType $type -Force
    }
}

try {
    $who = [Security.Principal.WindowsIdentity]::GetCurrent()
    $mode = if ($LicensePath) { "-LicensePath $LicensePath" } elseif ($SkipLicense) { '-SkipLicense' } else { 'no license choice' }
    Write-Log "===== $($app.Name) $target, $mode, as $($who.Name), Windows build $([Environment]::OSVersion.Version.Build), toolkit $($app.Toolkit)"

    # 1. Environment and content
    if ([bool]$SkipLicense -eq [bool]$LicensePath) { Stop-Install 11 'Give exactly one of -SkipLicense and -LicensePath.' }
    if (Test-Path 'HKLM:\SYSTEM\CurrentControlSet\Control\MiniNT') { Stop-Install 10 'This is Windows PE. Run the app step after Setup Windows and ConfigMgr, in the installed Windows.' }
    if (!([Security.Principal.WindowsPrincipal]$who).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { Stop-Install 10 'Administrator or SYSTEM rights are required.' }
    # OSVersion always ends in .0. The update level (UBR) is in the registry, and an app can ask for one.
    $os = [Environment]::OSVersion.Version
    $ubr = (Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue).UBR
    if ($ubr) { $os = New-Object Version $os.Major, $os.Minor, $os.Build, ([int]$ubr) }
    if ($os -lt [version]$app.MinOSVersion) { Stop-Install 10 "$($app.Name) needs Windows $($app.MinOSVersion) or newer. This device runs $os." }
    $package = Join-Path $PSScriptRoot $app.PackageFile
    if (!(Test-Path -LiteralPath $package)) { Stop-Install 10 "$($app.PackageFile) is missing from the content folder." }
    $license = $null
    if ($LicensePath) {
        $license = if ([IO.Path]::IsPathRooted($LicensePath)) { $LicensePath } else { Join-Path $PSScriptRoot $LicensePath }
        if (!(Test-Path -LiteralPath $license)) { Stop-Install 11 "License file $LicensePath is missing from the content folder." }
        if ($app.LicenseHash -and (Get-FileHash -LiteralPath $license -Algorithm SHA256).Hash -ne $app.LicenseHash) { Stop-Install 11 "$LicensePath is not the license this app was published with." }
    }

    # 2. Already done?
    $record = Get-ItemProperty -LiteralPath $recordKey -ErrorAction SilentlyContinue
    $current = @(Get-ProvisionedCopy | Sort-Object Version -Descending)
    if ($current.Count -and $current[0].Version -ge $target) {
        # Same rule as the detection script: this version has to have been installed with this very license file.
        $licensed = $record -and $record.LicenseSupplied -eq 1 -and ([version]$record.Version -gt $target -or
            ([version]$record.Version -eq $target -and $record.LicenseHash -eq $app.LicenseHash))
        if (!$license -or $licensed) {
            Write-Log "Nothing to do: $($current[0].FullName) is already provisioned."
            exit 0
        }
        if ($current[0].Version -gt $target) { Stop-Install 11 "$($current[0].FullName) is newer than this package and has no recorded license. Publish that version or newer with its license." }
        Write-Log 'This version is provisioned, but not with this license file on record. Provisioning it again with the license.'
    } elseif ($current.Count) { Write-Log "Upgrading $($current[0].FullName)." }

    # 3. Frameworks the app declares. Separate MECM applications install them first.
    $missing = @()
    foreach ($need in @($app.Requires | Where-Object { $_ })) {
        $have = @(Get-DeviceCopy $need.Name $need.PublisherId @($need.Architecture, 'neutral') @('Framework', 'Main') | Sort-Object Version -Descending)
        if ($have.Count -and $have[0].Version -ge [version]$need.MinVersion) { Write-Log "Framework present: $($have[0].FullName) (needs $($need.MinVersion))." }
        else {
            $provisioned = @(Get-AppxProvisionedPackage -Online | Where-Object {
                $part = $_.PackageName -split '_'
                $part.Count -eq 5 -and $part[0] -eq $need.Name -and $part[4] -eq $need.PublisherId -and $part[2] -in $need.Architecture, 'neutral' -and [version]$part[1] -ge [version]$need.MinVersion })
            if ($provisioned.Count) { Write-Log "Framework provisioned: $($provisioned[0].PackageName) (needs $($need.MinVersion))." }
            else { $missing += "$($need.Name) $($need.MinVersion) or newer ($($need.Architecture))$(if ($have.Count) { ', found only ' + $have[0].Version })" }
        }
    }
    if ($missing.Count) { Stop-Install 12 "Missing framework: $($missing -join '; '). Deploy the whole Application Group, or put the framework before this app in the task sequence." }

    # 4. Provision
    $started = Get-Date
    $install = @{ Online = $true; PackagePath = $package }
    if ($license) { $install.LicensePath = $license } else { $install.SkipLicense = $true }
    # Without -Regions, an app installed during OSD is dropped at the first sign-in after Windows setup (AppX event 809).
    # The parameter works on Windows client only, not on Windows Server.
    $isClient = (Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\ProductOptions' -ErrorAction SilentlyContinue).ProductType -eq 'WinNT'
    if ($isClient -and (Get-Command Add-AppxProvisionedPackage).Parameters.ContainsKey('Regions')) { $install.Regions = 'all' }
    $restart = $false
    try {
        $result = Add-AppxProvisionedPackage @install
        $restart = [bool](@($result) | Where-Object { $_.RestartNeeded })
    } catch {
        $code = Get-ErrorCode $_
        Write-Log ('Add-AppxProvisionedPackage failed with 0x{0:X8}: {1}' -f $code, $_.Exception.Message)
        # Name the package Windows complained about: the error text alone does not.
        $dism = Join-Path $env:windir 'Logs\DISM\dism.log'
        $lines = @(Get-Content -LiteralPath $dism -Tail 400 -ErrorAction SilentlyContinue | Where-Object { $_ -match 'Error|higher version' -and $_ -match '^(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)' -and [datetime]$Matches[1] -ge $started.AddSeconds(-2) })
        foreach ($line in ($lines | Select-Object -First 8)) { Write-Log "  dism.log: $line" }
        $events = @(Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-AppXDeploymentServer/Operational'; Level = 2; StartTime = $started } -MaxEvents 4 -ErrorAction SilentlyContinue)
        foreach ($e in $events) { Write-Log "  AppX event $($e.Id): $(($e.Message -split "`r?`n")[0])" }

        # Windows never replaces a package with an older one. For a framework that is harmless when a newer
        # copy really is on the device, so look for it instead of trusting the error code. For the app itself
        # it is not: a copy that only some users have leaves everybody else without the app.
        $refused = $code -in 0xC1570118, 0x800700B7, 0x80073D06
        $types = if ($app.IsFramework) { 'Framework' } elseif ($app.IsBundle) { 'Bundle' } else { 'Main' }
        $newer = @(Get-DeviceCopy $app.Name $app.PublisherId @($app.Architectures) $types | Where-Object { $_.Version -gt $target } | Sort-Object Version -Descending)
        if ($refused -and $newer.Count -and !$app.IsFramework) { Write-Log "A newer copy is on this device for some users only: $($newer[0].FullName). Publish that version or newer, or remove that copy first." }
        if ($refused -and $newer.Count -and $app.IsFramework) {
            Save-Record @{ RefusedVersion = "$target"; NewerVersion = "$($newer[0].Version)"; Updated = (Get-Date -Format s) }
            Write-Log "Windows kept the newer copy it already has: $($newer[0].FullName). Recorded, and treated as installed."
            exit 0
        }
        Stop-Install $code "$($app.Name) $target was not provisioned.$(if ($license) { ' It was not retried without the license.' })"
    }

    # 5. Verify
    $now = @(Get-ProvisionedCopy | Where-Object { $_.Version -ge $target })
    if (!$now.Count) { Stop-Install 13 "Windows reported success, but $($app.Name) $target is not in the provisioned list." }
    Save-Record @{ Version = "$target"; LicenseSupplied = $(if ($license) { 1 } else { 0 }); LicenseHash = $(if ($license) { [string]$app.LicenseHash } else { '' }); RefusedVersion = ''; NewerVersion = ''; Updated = (Get-Date -Format s) }
    Write-Log "Provisioned: $($now[0].FullName). Users get it at their next sign-in. This does not prove the app opens."
    if ($restart) { Write-Log 'Windows asks for a restart (3010).'; exit 3010 }
    exit 0
} catch {
    Stop-Install (Get-ErrorCode $_) "Unexpected error: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage -replace '\s+', ' ')"
}
