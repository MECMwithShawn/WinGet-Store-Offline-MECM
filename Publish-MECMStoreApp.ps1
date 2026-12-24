<#
.SYNOPSIS
    Automates the creation of MECM/SCCM Applications for Microsoft Store app
    packages and their dependencies, configures device-wide provisioning, and
    builds an ordered Application Group.

.DESCRIPTION
    This script inspects downloaded Store packages (.appx, .msix, .appxbundle,
    .msixbundle), organizes content into standard MECM UNC shares, creates
    applications with a script deployment type that provisions the package for all
    users, and bundles them into an MECM Application Group sequenced in the correct
    install order (frameworks first, main apps last).
    Supports processing single or multiple downloaded applications in batch.

    Script types are used because the Install Application step of an OSD task sequence accepts them.
    It accepts neither MECM's native Windows app type nor Application Groups. For OSD, use -TaskSequenceName.

    Script deployment types run Install-StoreApp.ps1 on the device. It is copied next to
    the package, logs to %windir%\Logs\StoreAppsOffline and returns clear exit codes.

    Keep StorePackage.ps1, Install-StoreApp.ps1 and docs/video-guides/PackageManifest.ps1 with this script.
    Use one verified release per folder. No shares or permissions are created.
.PARAMETER ManifestHash
    Trusted SHA-256 of manifest-sha256.csv from the connected PC. Required for
    publication. For -All supply an array of approved hashes.
.PARAMETER All
    Publish every release below the StoreDownloads folder of the current directory. If an app is there in
    several versions, only the newest one is published.
.PARAMETER DistributeContent
    Send the content to the group in -DPGroupName, or to the distribution point named by -SiteServer. Content
    that was distributed before is updated.
.PARAMETER ConvertDeploymentType
    Explicitly convert a single toolkit-owned native type to script detection.
    This does not authorize a version change. Use -UpdateExisting for upgrades.
.PARAMETER TaskSequenceName
    Also create a task sequence for OSD with one folder per app, and in it one Install Application step per
    framework and then the app. Call it from your OSD task sequence with a Run Task Sequence step.
    An existing task sequence is never changed.
.EXAMPLE
    .\Publish-MECMStoreApp.ps1 -PackagePath $release -WhatIf
.EXAMPLE
    .\Publish-MECMStoreApp.ps1 -PackagePath $release -ContentShare $share -ManifestHash $trusted
#>
[CmdletBinding(SupportsShouldProcess=$true)]
param(
    [ValidatePattern('^[a-fA-F0-9]{64}$')][string[]]$ManifestHash,
    [switch]$ConvertDeploymentType,
    [Parameter(Position = 0)]
    [string]$PackagePath,

    [switch]$All,

    [Parameter(Position = 1)]
    [string]$ContentShare,

    [string]$SiteCode,

    [string]$SiteServer = 'localhost',

    [string]$AdminConsolePath,

    [string]$AppGroupName,

    [ValidateLength(1, 50)]
    [string]$TaskSequenceName,

    [ValidateSet('x64', 'x86', 'arm64')]
    [string]$Arch = 'x64',

    [switch]$DistributeContent,
    [switch]$UpdateExisting,

    [string]$DPGroupName,

    [string]$ConsoleRootFolder = 'Windows Store Applications',

    # Framework applications (VCLibs, UI.Xaml, WindowsAppRuntime, .NET Native)
    # get ONE PowerShell deployment type whose detection accepts the staged
    # version OR NEWER, provisioned for all users, and no native AppX deployment
    # type (MECM treats an application as present when ANY deployment type
    # detects it, so a native one would override that detection). Use this switch
    # to create the native AppX deployment type instead (exact-version
    # detection), as in v2.1.
    [switch]$FrameworkExactVersionOnly
)

$ErrorActionPreference = 'Stop'

# A previous run leaves the session on the site drive (e.g. CHQ:\). From there, Test-Path and
# other file cmdlets resolve UNC and relative paths against the ConfigMgr provider: every share
# check returns False, so the content-share discovery below falls back to \\<server>\Software
# and the permission step creates that share. Start from the file system instead.
if ((Get-Location).Provider.Name -ne 'FileSystem') {
    $fsStart = if ($PSScriptRoot) { $PSScriptRoot } else { "$env:SystemDrive\" }
    Write-Host "Current location is '$((Get-Location).Path)' (not a file system drive); switching to '$fsStart'." -ForegroundColor Yellow
    Set-Location -LiteralPath $fsStart
}

. "$PSScriptRoot/StorePackage.ps1"
# ------------------------------------------------------------------------------
# 4. Helper: Ensure MECM Console Folder & Move Object (PowerShell + WMI MoveMembers)
# ------------------------------------------------------------------------------
function Set-MECMConsoleFolder {
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('Application', 'ApplicationGroup', 'Application Groups', 'Applications')]
        [string]$RootType,

        [Parameter(Mandatory = $true)]
        [string[]]$FolderHierarchy,

        [Parameter(Mandatory = $true)]
        $InputObject,

        [string]$SiteCode,

        [string]$SiteServer = 'localhost'
    )

    try {
        if ([string]::IsNullOrWhiteSpace($SiteCode)) {
            $cmDrives = Get-PSDrive -PSProvider CMSite -ErrorAction SilentlyContinue
            if ($cmDrives) { $SiteCode = $cmDrives[0].Name }
        }

        $isGroup = ($RootType -match 'Group')
        $targetObjectType = if ($isGroup) { [uint32]224 } else { [uint32]6000 }
        $actualHierarchy = [System.Collections.Generic.List[string]]::new($FolderHierarchy)

        # Method A: Try native Move-CMObject first (for Applications)
        $moved = $false
        if (-not $isGroup) {
            $currentParent = 'Application'
            foreach ($seg in $actualHierarchy) {
                if ([string]::IsNullOrWhiteSpace($seg)) { continue }
                $targetPath = "$currentParent\$seg"
                $existing = Get-CMFolder -FolderPath $targetPath -ErrorAction SilentlyContinue
                if (-not $existing) {
                    try { $null = New-CMFolder -ParentFolderPath $currentParent -Name $seg -ErrorAction SilentlyContinue } catch { }
                }
                $currentParent = $targetPath
            }
            try {
                $null = Move-CMObject -FolderPath $currentParent -InputObject $InputObject -ErrorAction SilentlyContinue
                $moved = $true
            } catch { }
        }

        # Method B: WMI / CIM MoveMembers (for Application Groups and nested hierarchies)
        if ($SiteCode -and (-not $moved -or $isGroup)) {
            $ns = "root\sms\site_$SiteCode"
            $parentContainerID = [uint32]0
            foreach ($seg in $actualHierarchy) {
                if ([string]::IsNullOrWhiteSpace($seg)) { continue }
                $node = Get-CimInstance -Namespace $ns -ClassName SMS_ObjectContainerNode -Filter "ObjectType = $targetObjectType and ParentContainerNodeID = $parentContainerID and Name = '$($seg -replace "'","\'")'" -ErrorAction SilentlyContinue
                if (-not $node) {
                    $node = New-CimInstance -Namespace $ns -ClassName SMS_ObjectContainerNode -Property @{
                        Name                  = $seg
                        ObjectType            = [uint32]$targetObjectType
                        ParentContainerNodeID = [uint32]$parentContainerID
                    } -ErrorAction SilentlyContinue
                }
                if ($node) {
                    $parentContainerID = [uint32]$node.ContainerNodeID
                }
            }

            if ($parentContainerID -gt 0) {
                $candidateKeys = @($InputObject.ModelName, $InputObject.CI_ID, $InputObject.CI_UniqueID, $InputObject.AppGroupUniqueID) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }

                foreach ($key in $candidateKeys) {
                    try {
                        $moveParams = @{
                            ContainerNodeID       = [uint32]0
                            InstanceKeys          = [string[]]@([string]$key)
                            ObjectType            = [uint32]$targetObjectType
                            TargetContainerNodeID = [uint32]$parentContainerID
                        }
                        $null = Invoke-CimMethod -Namespace $ns -ClassName "SMS_ObjectContainerItem" -MethodName "MoveMembers" -Arguments $moveParams -ErrorAction Stop
                        $moved = $true
                        break
                    } catch {
                        try {
                            $server = if ($SiteServer -and $SiteServer -ne 'localhost') { $SiteServer } else { $env:COMPUTERNAME }
                            $wmiItemClass = [WMIClass]"\\$server\${ns}:SMS_ObjectContainerItem"
                            $inParams = $wmiItemClass.psbase.GetMethodParameters("MoveMembers")
                            $inParams.ContainerNodeID = [uint32]0
                            $inParams.InstanceKeys = [string[]]@([string]$key)
                            $inParams.ObjectType = [uint32]$targetObjectType
                            $inParams.TargetContainerNodeID = [uint32]$parentContainerID
                            $null = $wmiItemClass.psbase.InvokeMethod("MoveMembers", $inParams, $null)
                            $moved = $true
                            break
                        } catch { }
                    }
                }
            }
        }
    } catch { }
}

# ------------------------------------------------------------------------------
# 5. Helper: Locate the installed Admin Console SDK assemblies
# ------------------------------------------------------------------------------
function Resolve-ConfigMgrAdminConsoleBin {
    param(
        [string]$ExplicitPath,
        [ref]$CheckedLocations
    )

    $requiredAssemblies = @(
        'Microsoft.ConfigurationManagement.ApplicationManagement.dll',
        'Microsoft.ConfigurationManagement.ApplicationManagement.Win8Installer.dll'
    )
    $excludedPathPattern = '(?i)[\\/](CD\.Latest|CMUStaging|EasySetupPayload|backup(?:s)?|SMSSETUP)([\\/]|$)'
    $candidates = [System.Collections.Generic.List[string]]::new()

    function Add-AdminConsoleCandidate {
        param([string]$Path)

        if ([string]::IsNullOrWhiteSpace($Path)) { return }
        $candidate = [Environment]::ExpandEnvironmentVariables($Path.Trim().Trim('"'))
        if ([System.IO.Path]::HasExtension($candidate)) { $candidate = Split-Path $candidate -Parent }

        foreach ($possiblePath in @(
            $candidate,
            ([System.IO.Path]::Combine($candidate, 'bin')),
            ([System.IO.Path]::Combine($candidate, 'AdminConsole\bin'))
        )) {
            if (-not [string]::IsNullOrWhiteSpace($possiblePath) -and -not $candidates.Contains($possiblePath)) {
                $candidates.Add($possiblePath)
            }
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($ExplicitPath)) {
        Add-AdminConsoleCandidate -Path $ExplicitPath
    } else {
        Add-AdminConsoleCandidate -Path $env:SMS_ADMIN_UI_PATH

        $registryLocations = @(
            'HKLM:\SOFTWARE\Microsoft\ConfigMgr10\AdminUI',
            'HKLM:\SOFTWARE\WOW6432Node\Microsoft\ConfigMgr10\AdminUI',
            'HKLM:\SOFTWARE\Microsoft\SMS\Setup',
            'HKLM:\SOFTWARE\WOW6432Node\Microsoft\SMS\Setup'
        )
        $registryValueNames = @(
            'InstallationDirectory', 'InstallDir', 'AdminConsolePath',
            'AdminConsole', 'UI Installation Directory'
        )
        foreach ($registryLocation in $registryLocations) {
            $registryData = Get-ItemProperty -LiteralPath $registryLocation -ErrorAction SilentlyContinue
            if (-not $registryData) { continue }
            foreach ($valueName in $registryValueNames) {
                $property = $registryData.PSObject.Properties[$valueName]
                if ($property -and $property.Value -is [string]) {
                    Add-AdminConsoleCandidate -Path $property.Value
                }
            }
        }

        $fixedDriveRoots = @()
        try {
            $fixedDriveRoots = @(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType = 3' -ErrorAction Stop |
                ForEach-Object { "$($_.DeviceID)\" })
        } catch {
            $fixedDriveRoots = @([System.IO.DriveInfo]::GetDrives() |
                Where-Object { $_.DriveType -eq [System.IO.DriveType]::Fixed } |
                ForEach-Object { $_.RootDirectory.FullName })
        }

        foreach ($driveRoot in $fixedDriveRoots) {
            Add-AdminConsoleCandidate -Path ([System.IO.Path]::Combine($driveRoot, 'Program Files\Microsoft Configuration Manager\AdminConsole\bin'))
            Add-AdminConsoleCandidate -Path ([System.IO.Path]::Combine($driveRoot, 'Program Files (x86)\Microsoft Configuration Manager\AdminConsole\bin'))
            Add-AdminConsoleCandidate -Path ([System.IO.Path]::Combine($driveRoot, 'Program Files (x86)\Microsoft Endpoint Manager\AdminConsole\bin'))
        }
    }

    $checked = [System.Collections.Generic.List[string]]::new()
    foreach ($candidate in $candidates) {
        if ($candidate -match $excludedPathPattern) { continue }
        if (-not $checked.Contains($candidate)) { $checked.Add($candidate) }
        if (-not (Test-Path -LiteralPath $candidate -PathType Container)) { continue }

        $hasAllAssemblies = $true
        foreach ($assembly in $requiredAssemblies) {
            if (-not (Test-Path -LiteralPath ([System.IO.Path]::Combine($candidate, $assembly)) -PathType Leaf)) {
                $hasAllAssemblies = $false
                break
            }
        }
        if ($hasAllAssemblies) {
            $CheckedLocations.Value = @($checked)
            return $candidate
        }
    }

    $CheckedLocations.Value = @($checked)
    return $null
}

# ------------------------------------------------------------------------------
# 6. Helper: Enable "Provision this application for all users on the device" (SDK)
# ------------------------------------------------------------------------------
function Set-CMAppxProvisionForAllUsers {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true, ValueFromPipeline = $true, ValueFromPipelineByPropertyName = $true)]
        [string]$ApplicationName
    )

    # 1. Locate and load required ConfigMgr Admin Console SDK assemblies
    $checkedSdkLocations = @()
    $binDir = Resolve-ConfigMgrAdminConsoleBin -ExplicitPath $AdminConsolePath -CheckedLocations ([ref]$checkedSdkLocations)

    if (-not $binDir) {
        $checkedText = if ($checkedSdkLocations.Count) { $checkedSdkLocations -join "`n  - " } else { '(none)' }
        Write-Warning @"
Could not locate the installed ConfigMgr Admin Console SDK assemblies.
Required assemblies:
  - Microsoft.ConfigurationManagement.ApplicationManagement.dll
  - Microsoft.ConfigurationManagement.ApplicationManagement.Win8Installer.dll
Locations checked:
  - $checkedText
Specify the installed Admin Console bin directory explicitly, for example:
  -AdminConsolePath "D:\Program Files\Microsoft Configuration Manager\AdminConsole\bin"
Setup, staging, payload, backup, CD.Latest, and SMSSETUP directories are intentionally not accepted.
"@
        return $false
    }

    try {
        [System.Reflection.Assembly]::LoadFrom((Join-Path $binDir 'Microsoft.ConfigurationManagement.ApplicationManagement.dll')) | Out-Null
        [System.Reflection.Assembly]::LoadFrom((Join-Path $binDir 'Microsoft.ConfigurationManagement.ApplicationManagement.Win8Installer.dll')) | Out-Null
    } catch {
        Write-Warning "Failed to load ConfigMgr SDK assemblies: $($_.Exception.Message)"
        return $false
    }

    # 2. Retrieve Application WMI / SDK ResultObject
    $fullApp = Get-CMApplication -Name $ApplicationName -ErrorAction SilentlyContinue
    if (-not $fullApp) { return $false }

    $xml = $fullApp.SDMPackageXML
    if ([string]::IsNullOrWhiteSpace($xml)) {
        Write-Warning "SDMPackageXML is empty on Application '$ApplicationName'."
        return $false
    }

    # 3. Deserialize via official SccmSerializer
    try {
        $appObj = [Microsoft.ConfigurationManagement.ApplicationManagement.Serialization.SccmSerializer]::DeserializeFromString($xml, $true)
    } catch {
        Write-Warning "SccmSerializer deserialization failed on '$ApplicationName': $($_.Exception.Message)"
        return $false
    }

    $modified = $false
    foreach ($dt in $appObj.DeploymentTypes) {
        if ($dt.Installer -is [Microsoft.ConfigurationManagement.ApplicationManagement.Windows8AppInstaller] -or
            $dt.Installer -is [Microsoft.ConfigurationManagement.ApplicationManagement.Installer]) {
            if ($dt.Installer.ExecutionContext -ne [Microsoft.ConfigurationManagement.ApplicationManagement.ExecutionContext]::System) {
                $dt.Installer.ExecutionContext = [Microsoft.ConfigurationManagement.ApplicationManagement.ExecutionContext]::System
                $modified = $true
            }
        }
    }

    # 4. Re-serialize and persist back via SMS Provider
    if ($modified) {
        if ($PSCmdlet.ShouldProcess($ApplicationName, "Enable device-wide provisioning (ExecutionContext = System)")) {
            $newXml = [Microsoft.ConfigurationManagement.ApplicationManagement.Serialization.SccmSerializer]::SerializeToString($appObj, $true)
            $fullApp.SDMPackageXML = $newXml
            $null = $fullApp.Put()
            Write-Host "  Provision for all users successfully ENABLED on '$ApplicationName' (ExecutionContext = System)." -ForegroundColor Green
        }
        return $true
    } else {
        Write-Host "  Provision for all users is already enabled on '$ApplicationName'." -ForegroundColor DarkGray
        return $true
    }
}

# ------------------------------------------------------------------------------
# 6b. Helper: framework "version or newer" deployment type
# ------------------------------------------------------------------------------
# The native AppX deployment type detects the EXACT package version. A device
# that already has a NEWER framework provisioned (for example from Windows
# Update or another app) is reported NotInstalled, MECM tries to provision the
# older package, Windows refuses with 0x800700B7, and the whole Application
# Group stops at that member. Frameworks are backward compatible, so for them
# "installed" must mean "this version or newer is provisioned for all users".
#
# Detection deliberately looks only at Get-AppxProvisionedPackage. A per-user
# registration or a SYSTEM-staged copy (Get-AppxPackage -AllUsers) is not what
# the install command produces and does not prove new profiles are covered.
#
# The framework application carries ONLY this deployment type. MECM treats an
# application as present when ANY of its deployment types detects it, and the
# native AppX type detects the exact version registered for any single user.
# Kept alongside, it reports the framework Installed (application NotUpdated,
# requirement CompliancePartial) on a device where nothing is provisioned, so
# the install below never runs; after -UpdateExisting it would also keep
# detecting the OLD version.
#
# The same script deployment type is used for every MAIN application. The
# Install Application step of an OSD task sequence does not accept the native
# AppX type, and that type cannot supply an offline Store license
# (<ProductId>_License.xml). Apps that check for one install without it but
# fail to launch offline with 0x803FB017.
function Get-FrameworkMinVersionDeploymentTypeSpec {
    param(
        [Parameter(Mandatory = $true)][string]$AppName,
        [Parameter(Mandatory = $true)]$Package,
        [Parameter(Mandatory = $true)][string]$DeviceArch,
        [Parameter(Mandatory = $true)][string]$ContentFolder,
        # Offline Store license (<ProductId>_License.xml) staged next to the package.
        # When given, the install command uses -LicensePath instead of -SkipLicense.
        [string]$LicenseFileName,
        [string]$LicenseHash
    )
    $id = $Package.Identity
    $null = [version]$id.Version   # throws on a non-numeric version: never emit a broken detection script
    foreach ($v in @($id.PackageName, $id.Architecture, $Package.Name, $LicenseFileName) | Where-Object { $_ }) {
        if ($v -match "['`"]") { throw "Unsupported quote character in '$v'." }
    }
    $publisherId = Get-StorePublisherId $id.Publisher

    # Install-StoreApp.ps1 keeps one record per package. Frameworks can be there for several architectures.
    $recordName = if ($Package.IsFramework) { "$($id.PackageName)_$($id.Architecture)" } else { $id.PackageName }
    $marker = "HKLM:\SOFTWARE\StoreAppsOffline\$recordName"
    # A bundle is provisioned as "neutral". The same app can also be there as a package for one architecture.
    $architectures = @(@($id.Architecture) + $(if (!$Package.IsFramework) { $DeviceArch, 'neutral' }) | Select-Object -Unique)
    $check = if ($LicenseFileName) {
        # An app installs without its license too, and then may not open offline. The licensed
        # install therefore records that it supplied one, and detection requires that record.
        # It shows a license was supplied, not that the license is valid.
        "`$m = Get-ItemProperty -LiteralPath '$marker' -ErrorAction SilentlyContinue`n" +
        "if (`$hit -and `$m -and `$m.LicenseSupplied -eq 1 -and [version]`$m.Version -ge `$min) { Write-Output 'Installed' }"
    } elseif ($Package.IsFramework) {
        # Windows refuses a framework older than the one it has. The install records that, and it counts
        # as long as the newer copy is still there.
        "`$m = Get-ItemProperty -LiteralPath '$marker' -ErrorAction SilentlyContinue`n" +
        "if (!`$hit -and `$m -and `$m.NewerVersion -and `$m.RefusedVersion -eq '$($id.Version)') {`n" +
        "    `$hit = @(Get-AppxPackage -AllUsers -Name '$($id.PackageName)' -PackageTypeFilter Framework | Where-Object { `$_.PublisherId -eq '$publisherId' -and `"`$(`$_.Architecture)`" -eq '$($id.Architecture)' -and [version]`"`$(`$_.Version)`" -gt `$min })`n" +
        "}`n" +
        "if (`$hit) { Write-Output 'Installed' }"
    } else { "if (`$hit) { Write-Output 'Installed' }" }

    $detection = @"
# Generated by Publish-MECMStoreApp.ps1. Compliant only when $($id.PackageName)
# ($($architectures -join ', ')) at or above $($id.Version) is provisioned for all users (what the
# install command produces). Per-user or SYSTEM-staged copies do not count.
`$min = [version]'$($id.Version)'
`$hit = @(Get-AppxProvisionedPackage -Online -ErrorAction Stop | Where-Object { (`$_.PackageName -split '_')[0] -eq '$($id.PackageName)' -and (`$_.PackageName -split '_')[2] -in '$($architectures -join "', '")' -and [version]`$_.Version -ge `$min })
$check
"@

    # What Install-StoreApp.ps1 needs to know. Compressed, so every PowerShell version writes the same bytes.
    $config = [ordered]@{
        Toolkit = 'WinGet-Store-Offline-MECM'
        Name = $id.PackageName; Version = $id.Version; Architectures = $architectures
        Architecture = $id.Architecture; PublisherId = $publisherId; IsFramework = [bool]$Package.IsFramework; IsBundle = [bool]$Package.IsBundle
        MinOSVersion = $Package.MinOSVersion; PackageFile = $Package.Name; LicenseHash = $LicenseHash
        Requires = @($Package.Dependencies | Where-Object { $_ } | ForEach-Object {
            [ordered]@{ Name = $_.GetAttribute('Name'); Architecture = $DeviceArch
                PublisherId = Get-StorePublisherId $(if ($_.GetAttribute('Publisher')) { $_.GetAttribute('Publisher') } else { $id.Publisher })
                MinVersion = $(if ($_.GetAttribute('MinVersion')) { $_.GetAttribute('MinVersion') } else { '0.0.0.0' }) } })
    }
    # Written as bytes, so Mark of the Web on the downloaded toolkit is not carried over.
    $files = [ordered]@{
        'Install-StoreApp.ps1' = [IO.File]::ReadAllBytes([IO.Path]::Combine($PSScriptRoot, 'Install-StoreApp.ps1'))
        'StoreApp.json'        = [Text.Encoding]::UTF8.GetBytes(($config | ConvertTo-Json -Depth 5 -Compress))
    }
    # Other apps share the frameworks, so only the app itself can be uninstalled.
    if (!$Package.IsFramework) { $files['Remove-StoreApp.ps1'] = [IO.File]::ReadAllBytes([IO.Path]::Combine($PSScriptRoot, 'Remove-StoreApp.ps1')) }
    [pscustomobject]@{
        DeploymentTypeName = "$AppName - Script (version or newer)"
        ContentLocation    = $ContentFolder
        InstallCommand     = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Install-StoreApp.ps1 ' +
            $(if ($LicenseFileName) { "-LicensePath `".\$LicenseFileName`"" } else { '-SkipLicense' })
        UninstallCommand   = $(if (!$Package.IsFramework) { "powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Remove-StoreApp.ps1 -Name $($id.PackageName)" })
        DetectionScript    = $detection
        RuntimeMinutes     = $(if ($Package.IsFramework) { 30 } else { 60 })
        ExtraFiles         = $files
    }
}

function Get-ContentId($Name) {
    # From MECM each time: the console cmdlets give every content change a new ID.
    ([regex]::Matches([string](Get-CMApplication -Name $Name -ErrorAction Stop).SDMPackageXML, '<Content\s[^>]*?ContentId="([^"]+)"') | ForEach-Object { $_.Groups[1].Value }) -join ' '
}

function Update-AppContent([string]$Name) {
    # Update-CMDistributionPoint refuses some applications with only a warning ("The application has changed, please
    # refresh it"). The distribution points then keep the old files. Setting the same content folder again works there.
    $dt = Get-CMDeploymentType -ApplicationName $Name -ErrorAction Stop
    $refused = $null
    Update-CMDistributionPoint -ApplicationName $Name -DeploymentTypeName $dt.LocalizedDisplayName -WarningVariable refused -WarningAction SilentlyContinue -ErrorAction Stop
    if (!$refused) { return $true }
    if ($dt.Technology -ne 'Script') { return $false }
    $before = Get-ContentId $Name
    $folder = @(Get-ContentSources (Get-CMApplication -Name $Name -ErrorAction Stop))[0]
    $null = Set-CMScriptDeploymentType -ApplicationName $Name -DeploymentTypeName $dt.LocalizedDisplayName -ContentLocation $folder -ErrorAction Stop
    return (Get-ContentId $Name) -ne $before
}

function Set-FrameworkMinVersionDeploymentType {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][string]$ApplicationName,
        [Parameter(Mandatory = $true)]$Spec
    )

    $uninstall = if ($Spec.UninstallCommand) { @{ UninstallCommand = $Spec.UninstallCommand } } else { @{} }
    $existing = Get-CMDeploymentType -ApplicationName $ApplicationName -DeploymentTypeName $Spec.DeploymentTypeName -ErrorAction Stop
    if ($existing) {
        if ($PSCmdlet.ShouldProcess($ApplicationName, "Update '$($Spec.DeploymentTypeName)' (content, install command, minimum-version detection)")) {
            Set-CMScriptDeploymentType -ApplicationName $ApplicationName -DeploymentTypeName $Spec.DeploymentTypeName `
                -ContentLocation $Spec.ContentLocation -InstallCommand $Spec.InstallCommand `
                -ScriptLanguage PowerShell -ScriptText $Spec.DetectionScript -RebootBehavior BasedOnExitCode `
                -MaximumRuntimeMins $Spec.RuntimeMinutes -EstimatedRuntimeMins 5 @uninstall -ErrorAction Stop
            Write-Host "  [UPDATED] '$($Spec.DeploymentTypeName)'" -ForegroundColor Green
        }
    } else {
        if ($PSCmdlet.ShouldProcess($ApplicationName, "Add '$($Spec.DeploymentTypeName)'")) {
            $null = Add-CMScriptDeploymentType -ApplicationName $ApplicationName -DeploymentTypeName $Spec.DeploymentTypeName `
                -ContentLocation $Spec.ContentLocation -InstallCommand $Spec.InstallCommand `
                -ScriptLanguage PowerShell -ScriptText $Spec.DetectionScript `
                -InstallationBehaviorType InstallForSystem -LogonRequirementType WhetherOrNotUserLoggedOn `
                -UserInteractionMode Hidden -RebootBehavior BasedOnExitCode `
                -MaximumRuntimeMins $Spec.RuntimeMinutes -EstimatedRuntimeMins 5 @uninstall -ErrorAction Stop
            Write-Host "  Added '$($Spec.DeploymentTypeName)' (detects this version or newer)." -ForegroundColor Green
        }
    }

    # Script-only: remove any native AppX deployment type (see the note above).
    # Done after the script deployment type exists, so the application is never
    # left without one.
    $nativeDTs = @(Get-CMDeploymentType -ApplicationName $ApplicationName -ErrorAction Stop |
                   Where-Object { $_.Technology -eq 'Windows8App' })
    if ($nativeDTs.Count -and (!$ConvertDeploymentType -or $nativeDTs.Count -ne 1)) {
        throw "Unexpected native deployment type on $ApplicationName"
    }
    foreach ($dt in $nativeDTs) {
        $nativeName = [string]$dt.LocalizedDisplayName
        if ($PSCmdlet.ShouldProcess($ApplicationName, "Remove native AppX deployment type '$nativeName' (its exact-version detection would override the minimum-version detection)")) {
            Remove-CMDeploymentType -ApplicationName $ApplicationName -DeploymentTypeName $nativeName -Force -ErrorAction Stop
            Write-Host "  Removed '$nativeName' (this application is script-only)." -ForegroundColor Yellow
        }
    }
}

# ------------------------------------------------------------------------------
# 7. Helper: Extract icon PNG from an MSIX/AppX package
# ------------------------------------------------------------------------------
function Get-AppxPackageIcon {
    <#
    .SYNOPSIS
        Extracts the highest-resolution logo image from an MSIX/AppX package.
    .OUTPUTS
        Absolute path to a temporary PNG file, or $null on failure.
    #>
    param([Parameter(Mandatory)][string]$PackagePath)

    # --- Bundle Support ---
    if ($PackagePath -match '\.(msixbundle|appxbundle)$') {
        try {
            Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
            $zip = [System.IO.Compression.ZipFile]::OpenRead($PackagePath)
            $innerEntry = $zip.Entries | Where-Object { $_.FullName -like "*x64.msix" -or $_.FullName -like "*x64.appx" } |
                Sort-Object Length -Descending | Select-Object -First 1   # the app itself, not a small stub package
            if (-not $innerEntry) {
                $innerEntry = $zip.Entries | Where-Object { $_.FullName -like "*neutral.msix" -or $_.FullName -like "*neutral.appx" } | Select-Object -First 1
            }
            if (-not $innerEntry) {
                $innerEntry = $zip.Entries | Where-Object { $_.FullName -like "*.msix" -or $_.FullName -like "*.appx" } | Select-Object -First 1
            }

            if ($innerEntry) {
                $tempInner = Join-Path $env:TEMP $innerEntry.FullName
                $null = [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($tempInner))
                [System.IO.Compression.ZipFileExtensions]::ExtractToFile($innerEntry, $tempInner, $true)
                $zip.Dispose()

                $iconPath = Get-AppxPackageIcon -PackagePath $tempInner
                try { Remove-Item -LiteralPath $tempInner -Force -ErrorAction SilentlyContinue } catch {}
                return $iconPath
            }
            $zip.Dispose()
            return $null
        } catch {
            Write-Verbose "Bundle extraction failed for '$PackagePath': $($_.Exception.Message)"
            if ($zip) { try { $zip.Dispose() } catch {} }
            return $null
        }
    }

    # --- Standard AppX / MSIX Support ---
    try {
        Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
        $zip = [System.IO.Compression.ZipFile]::OpenRead($PackagePath)

        $manifestEntry = $zip.Entries | Where-Object { $_.FullName -match 'AppxManifest\.xml$' } | Select-Object -First 1
        if (-not $manifestEntry) { $zip.Dispose(); return $null }

        $reader = New-Object System.IO.StreamReader($manifestEntry.Open())
        [xml]$manifest = $reader.ReadToEnd()
        $reader.Dispose()

        # --- PREFERRED: Extract EXE Icon for premium 3D look ---
        # Traditional EXEs usually contain beautiful 3D icons, whereas UWP PNGs are often flat.
        $exeName = $manifest.Package.Applications.Application.Executable | Select-Object -First 1
        if (-not [string]::IsNullOrWhiteSpace($exeName)) {
            $exeBase = [System.IO.Path]::GetFileName($exeName)
            $targetExe = $null
            $tempExe = $null

            # 1. Prefer System32 if the EXE exists there (e.g., Windows 11 Notepad 3D execution alias)
            $sys32Path = Join-Path $env:windir "System32\$exeBase"
            if (Test-Path -LiteralPath $sys32Path -ErrorAction SilentlyContinue) {
                $targetExe = $sys32Path
            } else {
                # 2. Fall back to extracting the EXE directly from the MSIX package (e.g., Windows Terminal)
                $exeEntry = $zip.Entries | Where-Object { ($_.FullName -replace '\\','/') -like "*$exeBase" } | Select-Object -First 1
                if ($exeEntry) {
                    $tempExe = Join-Path $env:TEMP "MECM_$exeBase"
                    [System.IO.Compression.ZipFileExtensions]::ExtractToFile($exeEntry, $tempExe, $true)
                    $targetExe = $tempExe
                }
            }

            if ($targetExe) {
                try {
                    Add-Type -AssemblyName System.Drawing -ErrorAction SilentlyContinue
                    # ExtractAssociatedIcon returns Windows' generic program icon for an EXE without one.
                    if (-not ('StoreToolkit.IconCount' -as [type])) {
                        Add-Type -Namespace StoreToolkit -Name IconCount -MemberDefinition '[DllImport("shell32.dll", CharSet=CharSet.Unicode)] public static extern uint ExtractIconEx(string file, int index, IntPtr[] large, IntPtr[] small, uint count);'
                    }
                    if ([StoreToolkit.IconCount]::ExtractIconEx($targetExe, -1, $null, $null, 0) -eq 0) { throw 'The EXE has no icon of its own.' }
                    $icon = [System.Drawing.Icon]::ExtractAssociatedIcon($targetExe)

                    $iconDir  = Join-Path $env:TEMP 'MECMIcons'
                    $null     = [System.IO.Directory]::CreateDirectory($iconDir)
                    $safeBase = [System.IO.Path]::GetFileNameWithoutExtension($PackagePath) -replace '[^A-Za-z0-9_\-]', '_'
                    $iconPath = Join-Path $iconDir "${safeBase}_exe.png"
                    
                    $icon.ToBitmap().Save($iconPath, [System.Drawing.Imaging.ImageFormat]::Png)
                    $icon.Dispose()
                    if ($tempExe) { Remove-Item -LiteralPath $tempExe -Force -ErrorAction SilentlyContinue }
                    
                    $zip.Dispose()
                    return $iconPath
                } catch {
                    # Silent fallback to flat PNGs if EXE extraction fails
                    if ($tempExe) { try { Remove-Item -LiteralPath $tempExe -Force -ErrorAction SilentlyContinue } catch {} }
                }
            }
        }

        # --- FALLBACK: Extract flat UWP PNG from MSIX ---
        $candidateLogoPaths = @()
        try { $candidateLogoPaths += (Select-Xml -Xml $manifest -XPath '//@Square150x150Logo').Node.Value | Select-Object -First 1 } catch {}
        try { $candidateLogoPaths += (Select-Xml -Xml $manifest -XPath '//*[local-name()="Properties"]/*[local-name()="Logo"]').Node.InnerText.Trim() | Select-Object -First 1 } catch {}
        try { $candidateLogoPaths += (Select-Xml -Xml $manifest -XPath '//@Square44x44Logo').Node.Value | Select-Object -First 1 } catch {}

        $candidateLogoPaths = @($candidateLogoPaths | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })

        $iconPath = $null

        $allMatches = @()
        foreach ($rawLogoPath in $candidateLogoPaths) {
            $rawLogoPath = $rawLogoPath -replace '\\', '/'
            $logoDir  = ([System.IO.Path]::GetDirectoryName($rawLogoPath) -replace '\\', '/')
            $logoBase = [System.IO.Path]::GetFileNameWithoutExtension($rawLogoPath)
            $logoExt  = [System.IO.Path]::GetExtension($rawLogoPath)

            $pattern = if ([string]::IsNullOrEmpty($logoDir)) { "$logoBase*$logoExt" } else { "$logoDir/$logoBase*$logoExt" }
            $allMatches += @($zip.Entries | Where-Object { ($_.FullName -replace '\\','/') -like $pattern })
        }

        $bestEntry = $allMatches | Sort-Object {
            $score = 0
            if ($_.Name -match 'targetsize-(\d+)') {
                $score = [int]$Matches[1] + 1000
                if ($_.Name -match 'unplated') { $score += 500 }
            }
            elseif ($_.Name -match '\.scale-?(\d+)\.') { $score = [int]$Matches[1] }
            elseif ($_.Name -match '_scale(\d+)')  { $score = [int]$Matches[1] }
            else { $score = 100 }
            $score
        } -Descending | Where-Object {
            # Prevent exceeding MECM's 512x512 limit
            if ($_.Name -match '150x150' -and $_.Name -match 'scale-?(\d+)') {
                [int]$Matches[1] -le 200
            } elseif ($_.Name -match 'targetsize-(\d+)') {
                [int]$Matches[1] -le 512
            } else { $true }
        } | Select-Object -First 1

        if ($bestEntry) {
            $iconDir  = Join-Path $env:TEMP 'MECMIcons'
            $null     = [System.IO.Directory]::CreateDirectory($iconDir)
            $safeBase = [System.IO.Path]::GetFileNameWithoutExtension($PackagePath) -replace '[^A-Za-z0-9_\-]', '_'
            $logoExt  = [System.IO.Path]::GetExtension($bestEntry.Name)
            $iconPath = Join-Path $iconDir "$safeBase$logoExt"

            $es = $bestEntry.Open()
            $fs = [System.IO.File]::Create($iconPath)
            $es.CopyTo($fs)
            $fs.Dispose(); $es.Dispose()
        }

        $zip.Dispose()
        return $iconPath
    } catch {
        Write-Verbose "Get-AppxPackageIcon failed for '$PackagePath': $($_.Exception.Message)"
        if ($zip) { try { $zip.Dispose() } catch {} }
        return $null
    }
}
# 8. Connect to MECM / Configuration Manager
# ------------------------------------------------------------------------------
$mecmConnected = $false

function Connect-MECM {
    param([string]$SiteCode, [string]$SiteServer)

    if (-not (Get-Module -Name ConfigurationManager)) {
        $modulePath = $null
        if ($env:SMS_ADMIN_UI_PATH) {
            $modulePath = Join-Path (Split-Path $env:SMS_ADMIN_UI_PATH -Parent) 'ConfigurationManager.psd1'
        }
        if (-not $modulePath -or -not (Test-Path $modulePath)) {
            $candidates = @(
                "C:\Program Files (x86)\Microsoft Endpoint Manager\AdminConsole\bin\ConfigurationManager.psd1",
                "C:\Program Files (x86)\Microsoft Configuration Manager\AdminConsole\bin\ConfigurationManager.psd1"
            )
            foreach ($c in $candidates) {
                if (Test-Path $c) { $modulePath = $c; break }
            }
        }

        if ($modulePath -and (Test-Path $modulePath)) {
            Write-Host "Importing ConfigurationManager module from: $modulePath" -ForegroundColor Cyan
            Import-Module $modulePath -Force
        } else {
            throw "ConfigurationManager PowerShell module not found. Run on a machine with MECM Admin Console installed, or specify -WhatIf to preview."
        }
    }

    if ([string]::IsNullOrWhiteSpace($SiteCode)) {
        $cmDrives = Get-PSDrive -PSProvider CMSite -ErrorAction SilentlyContinue
        if ($cmDrives) {
            $SiteCode = $cmDrives[0].Name
        } else {
            $regSite = (Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\SMS\Identification' -Name 'Site Code' -ErrorAction SilentlyContinue).'Site Code'
            if ($regSite) { $SiteCode = $regSite }
        }
    }

    if ([string]::IsNullOrWhiteSpace($SiteCode)) {
        if (-not [Console]::IsInputRedirected) {
            $enteredSite = Read-Host "Enter MECM Site Code (e.g. PS1)"
            if (-not [string]::IsNullOrWhiteSpace($enteredSite)) {
                $SiteCode = $enteredSite.Trim()
            }
        }
    }

    if ([string]::IsNullOrWhiteSpace($SiteCode)) {
        throw "Could not determine MECM Site Code. Specify -SiteCode (e.g. -SiteCode 'PS1')."
    }

    if (-not (Get-PSDrive -Name $SiteCode -PSProvider CMSite -ErrorAction SilentlyContinue)) {
        $server = if ($SiteServer) { $SiteServer } else { 'localhost' }
        New-PSDrive -Name $SiteCode -PSProvider CMSite -Root $server -Description "MECM Site Drive" -Scope Global -ErrorAction Stop | Out-Null
    }

    Set-Location "$($SiteCode):" -ErrorAction Stop
    Write-Host "Connected to MECM Site: $SiteCode" -ForegroundColor Green
    return $true
}


function Get-ManagedObject {
    param([string]$Name,[switch]$Group)
    if ($Name -match '[*?\[\]]') { throw "Wildcards are not allowed in $Name" }
    if ($Group) { $found = @(Get-CMApplicationGroup -Name $Name -ErrorAction Stop) }
    else { $found = @(Get-CMApplication -Name $Name -ErrorAction Stop) }
    if (!$found.Count) { return }
    $item = $found[0]
    if ($found.Count -ne 1 -or $item.LocalizedDisplayName -ne $Name -or !$item.ModelName -or !$item.CI_ID) {
        throw "Ambiguous or incomplete MECM identity for $Name"
    }
    $description = [string]$item.LocalizedDescription
    if (!$description) { $description = [string]$item.Description }
    if ($description -notmatch '^\[WindowsStoreOfflineToolkit:v[\d.]+\]\s+') {
        throw "Refusing to change unmarked MECM object $Name"
    }
    return $item
}

function Get-GroupNameHolder {
    # MECM keeps every name a group ever had on its older revisions. It refuses a new group with such a name,
    # even though Get-CMApplicationGroup no longer finds it. Applications do not have this limit.
    # Returns the present name of the group that holds the name, or nothing when it is free.
    param([string]$Name)
    $text = $Name.Replace('\','\\').Replace("'","\'")
    $old = @(Invoke-CMWmiQuery -Query "SELECT * FROM SMS_ApplicationGroup WHERE LocalizedDisplayName = '$text'" -Option Lazy -ErrorAction Stop | Where-Object { $_ })
    if (!$old.Count) { return }
    $now = Get-CMApplicationGroup -ErrorAction Stop | Where-Object { $_ -and $_.ModelName -eq $old[0].ModelName } | Select-Object -First 1
    if ($now) { $now.LocalizedDisplayName } else { $old[0].ModelName }
}

function Assert-GroupOrder {
    param($Group,[string[]]$Models)
    $xml = [xml]$Group.SDMPackageXML
    $members = @($xml.SelectNodes("//*[local-name()='GroupItems']/*[local-name()='GroupItem']") |
        Sort-Object { [int]$_.Order })
    if ($members.Count -ne $Models.Count) { throw 'Group member count differs from the plan.' }
    for ($i=0; $i -lt $Models.Count; $i++) {
        $ref = $members[$i].ObjectId
        if ([int]$members[$i].Order -ne ($i+1) -or "$($ref.AuthoringScopeId)/$($ref.LogicalName)" -ne $Models[$i]) {
            throw "Unexpected application group member at position $($i+1). Review group membership in MECM."
        }
    }
}

function Invoke-FileRetry {
    # A virus scanner or the file server can hold a new file open for a moment after a copy.
    param([scriptblock]$Action,[string]$What)
    for ($try=1; ; $try++) {
        try { & $Action; return }
        catch {
            if ($try -ge 6) { throw }
            Write-Warning "$What failed, retrying in $try s: $($_.Exception.Message)"
            Start-Sleep -Seconds $try
        }
    }
}

function Clear-StoreZone {
    # Windows marks downloaded files (Mark of the Web), and a copy keeps the mark. A blocked package can fail to
    # install. Only called for files whose hash was just checked.
    param([string]$Path)
    if ([Environment]::OSVersion.Platform -ne 'Win32NT') { return }
    # From the site drive, these cmdlets would look for the file in ConfigMgr.
    Push-Location -LiteralPath $PSScriptRoot
    try {
        if (!(Get-Item -LiteralPath $Path -Stream 'Zone.Identifier' -ErrorAction SilentlyContinue)) { return }
        Unblock-File -LiteralPath $Path -ErrorAction Stop
        if (Get-Item -LiteralPath $Path -Stream 'Zone.Identifier' -ErrorAction SilentlyContinue) { throw "$Path is still blocked by Windows. Check your write access to the content share." }
        Write-Host "  Unblocked: $([IO.Path]::GetFileName($Path))"
    } finally { Pop-Location }
}

function Copy-VerifiedContent {
    # Returns $true when toolkit files in an existing folder were replaced, so the content has to be sent again.
    # With -CheckOnly it reports the same problems in an existing folder, and writes nothing.
    param([string]$Folder,$Package,$License,[string]$LicenseHash,$ExtraFiles,[switch]$Refresh,[switch]$CheckOnly)
    # Package and license files are immutable. Never merge with a previous partial copy.
    $expected = @{$Package.Name = $Package.Hash}
    if ($License) { $expected[$License.Name] = $LicenseHash }
    $extra = @($ExtraFiles.Keys | Where-Object { $_ })
    $newFolder = ![IO.Directory]::Exists($Folder)
    if ($newFolder -and $CheckOnly) { return }
    $path = $Folder
    if ($newFolder) {
        $path = "$Folder.pending-$([guid]::NewGuid().ToString('N'))"
        $null = [IO.Directory]::CreateDirectory($path)
    }
    $replaced = $false
    try {
        if ($newFolder) {
            [IO.File]::Copy($Package.File.FullName,[IO.Path]::Combine($path,$Package.Name))
            if ($License) { [IO.File]::Copy($License.FullName,[IO.Path]::Combine($path,$License.Name)) }
            foreach ($name in $extra) { [IO.File]::WriteAllBytes([IO.Path]::Combine($path,$name),$ExtraFiles[$name]) }
        }
        $known = @($expected.Keys) + $extra
        if ([IO.Directory]::GetFileSystemEntries($path) | Where-Object { [IO.Path]::GetFileName($_) -notin $known }) {
            throw "Unexpected staged content in $path. Review the existing release."
        }
        foreach ($name in $expected.Keys) {
            $file = [IO.Path]::Combine($path,$name)
            if (![IO.File]::Exists($file)) { throw "Missing $name in $path. Review the existing release." }
            if ((Get-StoreHash $file) -ne $expected[$name]) {
                throw "Staged SHA-256 mismatch for $name in $path. Publish the release it came from, or remove the application and that folder first."
            }
            if (!$CheckOnly) { Clear-StoreZone $file }
        }
        foreach ($name in $extra) {
            $file = [IO.Path]::Combine($path,$name)
            # An earlier toolkit release added fewer files, so a missing one is the same as an older one.
            if ([IO.File]::Exists($file) -and [Convert]::ToBase64String([IO.File]::ReadAllBytes($file)) -ceq [Convert]::ToBase64String($ExtraFiles[$name])) { continue }
            if (!$Refresh) { throw "$name in $path differs from this toolkit release. Add -UpdateExisting to replace it." }
            if ($CheckOnly) { continue }
            Invoke-FileRetry { [IO.File]::WriteAllBytes($file,$ExtraFiles[$name]) } "Writing $name"
            $replaced = $true
        }
        if ($newFolder) { Invoke-FileRetry { [IO.Directory]::Move($path,$Folder) } 'Finalizing the content folder' }
    } finally {
        if ($newFolder -and [IO.Directory]::Exists($path)) {
            # Report a cleanup problem without hiding the error that caused it.
            try { Invoke-FileRetry { if ([IO.Directory]::Exists($path)) { [IO.Directory]::Delete($path,$true) } } 'Removing the temporary folder' }
            catch { Write-Warning "Remove this folder yourself: $path" }
        }
    }
    if (!$CheckOnly) { $replaced }
}

function Get-ContentSources {
    param($Application)
    @(([xml]$Application.SDMPackageXML).SelectNodes("//*[local-name()='Location']") | ForEach-Object { $_.InnerText.TrimEnd('\') } | Select-Object -Unique)
}

function Get-DeviceArch {
    # The architecture an application was published for, or nothing when it can't be told. A bundle is 'neutral',
    # so earlier releases only recorded it in StoreApp.json, with the frameworks the app needs.
    param($Application)
    $text = "$($Application.LocalizedDescription) $($Application.Description)"
    if ($text -match 'Store Package \([a-z0-9]+\) for (x64|x86|arm64) devices' -or $text -match 'Store Package \((x64|x86|arm64)\)') { return $Matches[1] }
    foreach ($source in Get-ContentSources $Application) {
        $file = [IO.Path]::Combine($source,'StoreApp.json')
        if ([IO.File]::Exists($file)) { return @(([IO.File]::ReadAllText($file) | ConvertFrom-Json).Requires | Where-Object { $_ } | ForEach-Object Architecture)[0] }
    }
}

function Assert-AppChange {
    param($Application,$Package,[string]$Name,[bool]$ScriptType)
    if (!$Application) { return }
    if (!$Package.IsFramework) {
        $deviceArch = Get-DeviceArch $Application
        if ($deviceArch -and $deviceArch -ne $Arch) {
            throw "$Name is already published for $deviceArch devices, and an $Arch release would replace it. MECM can hold only one of them under this name."
        }
    }
    if (!$Application.SoftwareVersion) { throw "Missing MECM version for $Name" }
    $published = [version]$Application.SoftwareVersion
    $requested = [version]$Package.Identity.Version
    if (!$published -or $published -gt $requested) { throw "Refusing downgrade or unknown version for $Name" }
    # A framework this run has just created can be raised by a later release in the same run.
    if ($published -lt $requested -and !$UpdateExisting -and $createdNow -notcontains $Name) { throw "Upgrade of $Name requires -UpdateExisting." }
    $types = @(Get-CMDeploymentType -ApplicationName $Name -ErrorAction Stop)
    # An earlier run stopped between creating this application and its deployment type.
    if (!$types.Count -and $published -eq $requested) { return }
    if ($types.Count -ne 1) { throw "Review the deployment types for $Name manually." }
    $native = $types[0].Technology -eq 'Windows8App'
    if (!$native -and $types[0].LocalizedDisplayName -ne "$Name - Script (version or newer)") {
        throw "Unexpected deployment type for $Name"
    }
    if ($native -and $ScriptType -and !$ConvertDeploymentType) {
        throw "$Name has MECM's native deployment type, and this toolkit now uses a script type, which also works in OSD. Changing it requires -ConvertDeploymentType."
    }
    if (!$native -and !$ScriptType) { throw "Refusing to replace the existing script deployment type for $Name." }
    if (!$native -and !$Package.IsFramework) {
        $xml = [string]$Application.SDMPackageXML
        $licensed = $xml -like '*-LicensePath*'
        if ($licensed -and !$licenseFile) { throw "$Name was published with an offline license, and this release has none. Download it again with its license." }
        if ($licensed -and $xml -notlike "*$($licenseFile.Name)*") { throw "Existing license for $Name does not match the incoming product. Review manually." }
        if (!$licensed -and $licenseFile -and !$UpdateExisting) { throw "$Name was published without a license. Add -UpdateExisting to give it this one." }
    }
}

# Validate the complete input while still on the filesystem drive.
if ($PackagePath) {
    $selected = @((Get-Item -LiteralPath $PackagePath -ErrorAction Stop))
} else {
    $root = Join-Path $PWD 'StoreDownloads'
    if (!(Test-Path -LiteralPath $root)) { throw "There is no folder $root. Run this from the folder that holds StoreDownloads, or give one release with -PackagePath." }
    $selected = @(Get-ChildItem -LiteralPath $root -Directory | Where-Object Name -match '^[a-z0-9]{12,14}-(x64|x86|arm64)$' |
        ForEach-Object { Get-ChildItem -LiteralPath $_.FullName -Directory | Where-Object Name -match '^\d+\.\d+\.\d+\.\d+$' })
    if (!$All -and $selected.Count -gt 1) {
        if ([Console]::IsInputRedirected) { throw 'Specify one -PackagePath or use -All.' }
        for ($i=0; $i -lt $selected.Count; $i++) { Write-Host "[$($i+1)] $($selected[$i].FullName)" }
        $pick = [int](Read-Host 'Select one release')
        if ($pick -lt 1 -or $pick -gt $selected.Count) { throw 'Invalid release number.' }
        $selected = @($selected[$pick-1])
    }
}
if (!$selected.Count) { throw 'No release selected. Supply a nonempty version folder.' }
if ($TaskSequenceName -and $FrameworkExactVersionOnly) { throw 'A task sequence cannot install native deployment types. Leave out -FrameworkExactVersionOnly.' }
if (!$WhatIfPreference -and !$ManifestHash) { throw 'Supply the trusted -ManifestHash recorded on the connected PC.' }
if (!$WhatIfPreference -and (!$ContentShare -or $ContentShare -notmatch '^\\\\[^\\]+\\[^\\]+\\[^\\]+')) {
    throw 'Supply an existing dedicated UNC subfolder using -ContentShare.'
}
if ($ContentShare -and !$WhatIfPreference -and ![IO.Directory]::Exists($ContentShare)) {
    throw 'Content share unavailable. Have the administrator provision and authorize the folder first.'
}
$releases = @(foreach ($folder in $selected) {
    $hash = Get-StoreHash (Join-Path $folder.FullName 'manifest-sha256.csv')
    if ($ManifestHash -and $ManifestHash -notcontains $hash) { throw "Untrusted manifest in $($folder.FullName)" }
    Test-StoreRelease $folder.FullName $Arch $hash
})
# An application holds one version. Of several releases of the same app, publish only the newest.
$newest = @{}
foreach ($release in $releases) {
    $id = $release.Packages[-1].Identity
    if (!$newest[$id.PackageName] -or [version]$id.Version -gt [version]$newest[$id.PackageName].Version) { $newest[$id.PackageName] = $id }
}
$releases = @(foreach ($release in $releases) {
    $id = $release.Packages[-1].Identity
    if ([object]::ReferenceEquals($id,$newest[$id.PackageName])) { $release }
    else { Write-Warning "Skipping $($id.PackageName) $($id.Version): this run also has $($newest[$id.PackageName].Version)." }
})
# Releases can share a framework and its content folder. The same version has to be the same file, with the same name.
$shared = @{}
foreach ($pkg in $releases.Packages) {
    $key = "$($pkg.Identity.PackageName) $($pkg.Identity.Version) $($pkg.Identity.Architecture)"
    if ($shared[$key] -and $shared[$key] -ne "$($pkg.Name) $($pkg.Hash)") { throw "The selected releases hold different files for $key. Review the downloads." }
    $shared[$key] = "$($pkg.Name) $($pkg.Hash)"
}
$createdNow = @()
function New-PublishPlan {
    # Works out what one release needs. Reads MECM, changes nothing, and collects every problem.
    param($Release,[switch]$Quiet)
    $main = $Release.Packages[-1].Identity
    $licenseFile = $Release.License
    $problems = @()
    $groupName = "$($main.PackageName) $($main.Version) - Application Group"
    if ($AppGroupName -and $selected.Count -eq 1) { $groupName=$AppGroupName }
    if (!$Quiet) {
        Write-Host "Target Application Group: $groupName"
        if ($licenseFile) { Write-Host "Store license: $($licenseFile.Name)" }
        else { Write-Warning 'No offline license requested. Confirm deployment rights before proceeding.' }
    }
    $plans = foreach ($pkg in $Release.Packages) {
        $id = $pkg.Identity
        $name = $id.PackageName
        $folders = @($name,"v.$($id.Version)")
        if ($pkg.IsFramework) {
            $name = "$name ($($id.Architecture))"
            $folders = @('_Frameworks',$id.PackageName,"v.$($id.Version).$($id.Architecture)")
        }
        $license = if (!$pkg.IsFramework) { $licenseFile }
        $useScript = !$pkg.IsFramework -or !$FrameworkExactVersionOnly
        # Script types carry Install-StoreApp.ps1, so they get their own folder. Folders from v1.0.2 stay as they are.
        # An app without its license gets another one, so the license can be added later for the same version.
        $location = [IO.Path]::Combine([string]$ContentShare,($folders -join [IO.Path]::DirectorySeparatorChar)) +
            $(if ($useScript) { if ($pkg.IsFramework -or $license) { '.script' } else { '.nolicense.script' } })
        $spec = if ($useScript) {
            Get-FrameworkMinVersionDeploymentTypeSpec -AppName $name -Package $pkg -DeviceArch $Arch -ContentFolder $location -LicenseFileName $license.Name -LicenseHash $(if ($license) { $Release.Receipt.LicenseHash })
        }
        $existing = $null
        $older = $false
        $reuse = $false
        if (!$WhatIfPreference) {
            try {
                $existing = Get-ManagedObject $name
                $types = @(if ($existing) { Get-CMDeploymentType -ApplicationName $name -ErrorAction Stop })
                if ($existing.SoftwareVersion -and $pkg.IsFramework -and [version]$existing.SoftwareVersion -gt [version]$id.Version) {
                    # Another app brought a newer copy of this framework. It serves this app too.
                    if ($types.Count -ne 1 -or ($types[0].Technology -ne 'Windows8App' -and $types[0].LocalizedDisplayName -ne "$name - Script (version or newer)")) {
                        throw "Review the deployment types for $name manually."
                    }
                    if ($TaskSequenceName -and $types[0].Technology -eq 'Windows8App') { throw "$name has a native deployment type, which a task sequence cannot install. Convert it first: publish the release that holds version $($existing.SoftwareVersion) with -ConvertDeploymentType." }
                    $reuse = $true
                } else {
                    Assert-AppChange $existing $pkg $name $useScript
                    $same = $existing -and [version]$existing.SoftwareVersion -eq [version]$id.Version
                    if ($same -and $types.Count -eq 1 -and ($types[0].Technology -eq 'Windows8App') -eq !$useScript -and (!$useScript -or !$UpdateExisting)) {
                        $sources = @(Get-ContentSources $existing)
                        if ($sources -notcontains $location) {
                            if ($sources.Count -ne 1) { throw "Review the content location of $name manually." }
                            # Only v1.0.2 and earlier made script types without a '.script' folder.
                            if (!$useScript -or $sources[0] -like '*.script') {
                                throw "$name has its content in $($sources[0]), but this run would use $location. Write -ContentShare the way it was before$(if ($useScript) { ', or add -UpdateExisting to change the location' })."
                            }
                            if (![IO.Directory]::Exists($sources[0])) { throw "The content folder of $name is gone: $($sources[0]). Restore it, or add -UpdateExisting to publish the content again." }
                            $older = $true
                            $location = $sources[0]
                            if (!$Quiet) { Write-Warning "$name was published by an earlier release and stays as it is. Add -UpdateExisting to give it the new install script, log and longer run time." }
                        }
                    }
                    if (!$Quiet) { Copy-VerifiedContent $location $pkg $license $Release.Receipt.LicenseHash $(if ($spec -and !$older) { $spec.ExtraFiles }) -Refresh:$UpdateExisting -CheckOnly }
                }
            } catch { $problems += $_.Exception.Message }
        }
        if ($reuse) {
            if ($Quiet) { Write-Host "  $name stays at $($existing.SoftwareVersion), which is newer than the $($id.Version) in this release." }
        } elseif (!$Quiet) {
            Write-Host "  $name $($id.Version) -> $location"
            if ($WhatIfPreference -and $spec) {
                Write-Host $spec.InstallCommand
                Write-Host $spec.DetectionScript
            }
        }
        [pscustomobject]@{Name=$name; Package=$pkg; App=$existing; Spec=$spec; Location=$location; Older=$older; Reuse=$reuse
            Folders=$folders; License=$license; Path=[IO.Path]::Combine($location,$pkg.Name)}
    }
    $group = $null
    if (!$WhatIfPreference) {
        try {
            $group = Get-ManagedObject $groupName -Group
            if ($group) {
                if (@($plans | Where-Object { !$_.App }).Count) { throw "Group '$groupName' exists, but applications it needs are missing." }
                Assert-GroupOrder $group @($plans | ForEach-Object { $_.App.ModelName })
            } else {
                $holder = Get-GroupNameHolder $groupName
                if ($holder) { throw "Group name '$groupName' was used before by the group now called '$holder', and MECM does not allow it again. Choose another name with -AppGroupName, or delete '$holder' if nothing needs it." }
            }
        } catch { $problems += $_.Exception.Message }
    }
    [pscustomobject]@{ Release=$Release; Main=$main; GroupName=$groupName; Group=$group; Plans=@($plans); Problems=$problems }
}

function Get-StepName {
    # MECM allows 50 characters.
    param([string]$Name)
    if ($Name.Length -gt 50) { $Name.Substring(0,50).TrimEnd() } else { $Name }
}

if (!$WhatIfPreference -and !$PSCmdlet.ShouldProcess($ContentShare,'Stage verified packages and publish to MECM')) { return }
Push-Location
try {
    if (!$WhatIfPreference) {
        $null = Connect-MECM -SiteCode $SiteCode -SiteServer $SiteServer
        $SiteCode = (Get-Location).Drive.Name
    }
    # Check every release before the first change.
    $problems = @(foreach ($release in $releases) { (New-PublishPlan $release).Problems })
    if ($DistributeContent -and !$WhatIfPreference) {
        if ($DPGroupName) {
            $dpGroup = @(Get-CMDistributionPointGroup -Name $DPGroupName -ErrorAction Stop | Where-Object Name -eq $DPGroupName)
            if (!$dpGroup.Count) { $problems += "There is no distribution point group named '$DPGroupName'." }
            # MECM accepts content for an empty group and sends it nowhere.
            elseif ($dpGroup[0].MemberCount -eq 0) { $problems += "Distribution point group '$DPGroupName' has no distribution points, so nothing would be sent. Add one to the group, or use -SiteServer." }
        } elseif (!@(Get-CMDistributionPoint -SiteSystemServerName $SiteServer -ErrorAction Stop | Where-Object { $_ }).Count) {
            $servers = @(Get-CMDistributionPoint -ErrorAction Stop | Where-Object { $_ } | ForEach-Object { ([string]$_.NetworkOSPath).Trim('\') }) -join ', '
            $problems += "There is no distribution point named '$SiteServer'. Use -DPGroupName, or give the full server name in -SiteServer. This site has: $servers."
        }
    }
    if ($TaskSequenceName -and !$WhatIfPreference -and (Get-CMTaskSequence -Name $TaskSequenceName -Fast -ErrorAction Stop | Where-Object Name -eq $TaskSequenceName)) {
        $problems += "Task sequence '$TaskSequenceName' already exists and is never changed. Use another name, or leave out -TaskSequenceName."
    }
    $problems = $problems | Where-Object { $_ } | Select-Object -Unique
    if ($problems) { throw "Nothing was changed.`n  $(@($problems) -join "`n  ")" }
    if ($TaskSequenceName) { Write-Host "Task sequence: $TaskSequenceName, with $($releases.Count) folder(s)" }
    if ($WhatIfPreference) { Write-Host 'Preview only. No MECM, content or permission changes.'; return }
    $sequenceApps = [ordered]@{}
    foreach ($release in $releases) {
        # Read MECM again: a release before this one may have created a shared framework.
        $plan = New-PublishPlan $release -Quiet
        if ($plan.Problems.Count) { throw ($plan.Problems -join "`n") }
        $main = $plan.Main; $groupName = $plan.GroupName; $group = $plan.Group; $plans = $plan.Plans
        $licenseFile = $release.License
        $models = @()
        $changed = @()
        foreach ($p in $plans) {
            if ($p.Reuse) { continue }
            $extra = if ($p.Spec -and !$p.Older) { $p.Spec.ExtraFiles }
            if (Copy-VerifiedContent $p.Location $p.Package $p.License $release.Receipt.LicenseHash $extra -Refresh:$UpdateExisting) { $changed += $p.Name }
        }
        $groupIcon = $null
        foreach ($p in $plans) {
            $name = $p.Name
            $id = $p.Package.Identity
            $old = Get-ManagedObject $name
            if ($old.ModelName -ne $p.App.ModelName -or $old.CI_ID -ne $p.App.CI_ID) { throw "MECM identity changed for $name" }
            # "Allow this application to be installed from the Install Application task sequence action without
            # being deployed". OSD needs it. An application that is already there gets it only when asked for.
            if ($old -and "$($old.SDMPackageXML)" -notmatch '<AutoInstall>true</AutoInstall>' -and ($TaskSequenceName -or ($UpdateExisting -and !$p.Reuse))) {
                $null = Set-CMApplication -Name $name -AutoInstall $true -ErrorAction Stop
                Write-Host "  Allowed in task sequences: $name"
                $old = Get-ManagedObject $name
            }
            if ($p.Reuse) { $models += $old.ModelName; continue }
            $new = !$old
            if ($new) {
                $kind = if ($p.Package.IsFramework) { '[Framework]' } else { '[Application]' }
                $null = New-CMApplication -Name $name -Publisher $id.Publisher -SoftwareVersion $id.Version -AutoInstall $true -Description "[WindowsStoreOfflineToolkit:v3] $kind Offline Windows Store Package ($($id.Architecture)) for $Arch devices" -ErrorAction Stop
                $createdNow += $name
                $old = Get-ManagedObject $name
                if (!$old) { throw "Could not verify creation of $name." }
            } else {
                Assert-AppChange $old $p.Package $name ([bool]$p.Spec)
            }
            $upgrade = [version]$old.SoftwareVersion -lt [version]$id.Version
            $nativeName = "$name - Native AppX"
            $unfinished = !$new -and !@(Get-CMDeploymentType -ApplicationName $name -ErrorAction Stop).Count
            if ($unfinished) { Write-Warning "$name has no deployment type yet. Finishing it." }
            if ($p.Spec) {
                $hasNative = !$new -and (Get-CMDeploymentType -ApplicationName $name -ErrorAction Stop).Technology -eq 'Windows8App'
                # Published before v1.0.2: detection doesn't check for the license record yet.
                $oldDetection = !$new -and !$unfinished -and $p.License -and [string]$old.SDMPackageXML -notlike '*LicenseSupplied*'
                if ($oldDetection -and !$UpdateExisting) {
                    Write-Warning "$name also counts an unlicensed copy as installed. Run again with -UpdateExisting to correct its detection."
                }
                # Published before v1.1.0: no uninstall command yet.
                $noUninstall = !$new -and !$unfinished -and $UpdateExisting -and $p.Spec.UninstallCommand -and [string]$old.SDMPackageXML -notlike '*Remove-StoreApp.ps1*'
                $moved = !$new -and !$unfinished -and !$p.Older -and @(Get-ContentSources $old) -notcontains $p.Location
                if ($new -or $unfinished -or $upgrade -or $hasNative -or $moved -or $noUninstall -or ($oldDetection -and $UpdateExisting)) {
                    Set-FrameworkMinVersionDeploymentType -ApplicationName $name -Spec $p.Spec
                    $changed += $name
                }
            } else {
                if ($new -or $unfinished) {
                    $null = Add-CMAppxDeploymentType -ApplicationName $name -ContentLocation $p.Path -DeploymentTypeName $nativeName -ErrorAction Stop
                } elseif ($upgrade) {
                    $dt = Get-CMDeploymentType -ApplicationName $name -ErrorAction Stop
                    $null = Set-CMWindowsAppxDeploymentType -ApplicationName $name -DeploymentTypeName $dt.LocalizedDisplayName -ContentLocation $p.Path -Force -ErrorAction Stop
                    $after = Get-CMDeploymentType -ApplicationName $name -ErrorAction Stop
                    if ($after.LocalizedDisplayName -ne $nativeName) {
                        $null = Set-CMWindowsAppxDeploymentType -ApplicationName $name -DeploymentTypeName $after.LocalizedDisplayName -NewDeploymentTypeName $nativeName -ErrorAction Stop
                    }
                    $changed += $name
                }
                if (!(Set-CMAppxProvisionForAllUsers -ApplicationName $name)) { throw "Could not establish device provisioning for $name." }
            }
            if ($upgrade) { Set-CMApplication -Name $name -SoftwareVersion $id.Version -ErrorAction Stop }
            $current = Get-ManagedObject $name
            if (!$current -or $current.ModelName -ne $old.ModelName -or [version]$current.SoftwareVersion -ne [version]$id.Version) {
                throw "Could not verify version or identity for $name"
            }
            $types = @(Get-CMDeploymentType -ApplicationName $name -ErrorAction Stop)
            if ($types.Count -ne 1 -or ($p.Spec -and $types[0].LocalizedDisplayName -ne $p.Spec.DeploymentTypeName) -or
                (!$p.Spec -and $types[0].Technology -ne 'Windows8App')) { throw "Unexpected deployment type for $name." }
            $sources = @(Get-ContentSources $current)
            if ($sources -notcontains $p.Location) { throw "MECM source location does not match the verified folder for $name." }
            if ($p.License -and $current.SDMPackageXML -notlike "*-LicensePath*$($p.License.Name)*") {
                throw "License command missing for $name."
            }
            $models += $current.ModelName
            $icon = Get-AppxPackageIcon -PackagePath $p.Package.File.FullName
            if ($icon) {
                Set-CMApplication -Name $name -IconLocationFile $icon -ErrorAction Stop
                if (!$p.Package.IsFramework) { $groupIcon = $icon }
            }
            Set-MECMConsoleFolder -RootType Application -FolderHierarchy (@($ConsoleRootFolder)+$p.Folders) -InputObject $current -SiteCode $SiteCode -SiteServer $SiteServer
        }
        $names = @($plans | ForEach-Object Name)
        if (!$group) {
            $null = New-CMApplicationGroup -Name $groupName -AddApplication $names -SoftwareVersion $main.Version -Description "[WindowsStoreOfflineToolkit:v3] Offline deployment group for $($main.PackageName) and required dependencies" -ErrorAction Stop
        }
        $saved = Get-ManagedObject $groupName -Group
        if (!$saved -or ($group -and $group.ModelName -ne $saved.ModelName)) { throw 'Could not verify application group identity.' }
        Assert-GroupOrder $saved $models
        if ($groupIcon) { Set-CMApplicationGroup -Name $groupName -IconLocationFile $groupIcon -ErrorAction Stop }
        Set-MECMConsoleFolder -RootType ApplicationGroup -FolderHierarchy @($ConsoleRootFolder,$main.PackageName,"v.$($main.Version)") -InputObject $saved -SiteCode $SiteCode -SiteServer $SiteServer
        Write-Host "Verified application group membership and order for $groupName"
        $sequenceApps[$main.PackageName] = $names
        if ($DistributeContent) {
            $target = if ($DPGroupName) { @{DistributionPointGroupName=$DPGroupName} } else { @{DistributionPointName=$SiteServer} }
            $notSent = @()
            foreach ($name in $names) {
                # Content that is new here can still be old on another distribution point.
                $update = $changed -contains $name -and $createdNow -notcontains $name
                try { Start-CMContentDistribution -ApplicationName $name @target -ErrorAction Stop }
                catch {
                    if ($_.Exception.Message -notmatch 'already been distributed') { throw }
                    # An earlier run may have changed the content without sending it, so always update.
                    $update = $true
                }
                if ($update -and !(Update-AppContent $name)) { $notSent += $name }
            }
            if ($notSent) { throw "MECM did not take the changed content of $($notSent -join ', '). Use Update Content on the deployment type in the console before deployment." }
            # The group has no content of its own. Its applications carry it.
            Write-Host 'Distribution requested or already configured. Verify Content Status before deployment.'
        } elseif ($changed.Count) { Write-Warning 'Content changed. Update the distribution points before deployment, or run this again with -DistributeContent.' }
    }
    if ($TaskSequenceName) {
        # The Install Application step cannot take an Application Group, so every application gets its own step.
        # A framework that several apps need is there once per app. Its later steps find it installed and do nothing.
        $sequenceFolders = @(foreach ($main in $sequenceApps.Keys) {
            $steps = @(foreach ($name in $sequenceApps[$main]) {
                New-CMTSStepInstallApplication -Name (Get-StepName "Install $name") -Application (Get-CMApplication -Name $name -ErrorAction Stop) -RetryCount 2 -ErrorAction Stop
            })
            New-CMTaskSequenceGroup -Name (Get-StepName $main) -Step $steps -ErrorAction Stop
        })
        $sequence = New-CMTaskSequence -CustomTaskSequence -Name $TaskSequenceName -Description '[WindowsStoreOfflineToolkit:v3] Microsoft Store apps, one folder per app' -ErrorAction Stop
        try { Add-CMTaskSequenceStep -TaskSequenceName $TaskSequenceName -Step $sequenceFolders -ErrorAction Stop }
        catch {
            # Without its steps it is useless, and it would block the next run.
            $reason = $_.Exception.Message
            Remove-CMTaskSequence -InputObject $sequence -Force -ErrorAction Stop
            throw "The task sequence steps could not be added, so the empty task sequence was removed. The applications and groups are published. $reason"
        }
        Write-Host "Task sequence '$TaskSequenceName' created. Call it with a Run Task Sequence step after Setup Windows and ConfigMgr. The content has to be on the distribution points."
    }
} finally { Pop-Location }
