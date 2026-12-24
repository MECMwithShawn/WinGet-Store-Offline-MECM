# Dot-sourced by Offline.Tests.ps1. Publishes into a small simulated MECM site, then runs what was published on a
# simulated device. It proves the scripts' own logic, not what Windows or a real site does.
$mode = 'ok'
# One object, because $script: would mean the publisher's own scope inside these functions.
$mecm = @{ Apps=[ordered]@{}; Groups=[ordered]@{}; Sent=@(); Resent=@(); Writes=0; Content=0; KeepId=$false; Refuse=@(); Sequences=[ordered]@{} }
function Update-MockXml($a) { $q = '"'; $a.SDMPackageXML = "<App><AutoInstall>$("$($a.AutoInstall)".ToLower())</AutoInstall>$(foreach ($t in $a.Types) { "<Content ContentId=$($q)Content_$($t.ContentId)$q><Location>$($t.ContentLocation)</Location></Content><Text>$([Security.SecurityElement]::Escape("$($t.InstallCommand) $($t.UninstallCommand) $($t.ScriptText)"))</Text>" })</App>" }
function Get-CMApplication { [CmdletBinding()]param($Name) $mecm.Apps.Values | Where-Object { !$Name -or $_.LocalizedDisplayName -eq $Name } }
function New-CMApplication { [CmdletBinding()]param($Name,$Publisher,$SoftwareVersion,$AutoInstall,$Description)
    $mecm.Writes++; $n = $mecm.Apps.Count + 1
    $mecm.Apps[$Name] = [pscustomobject]@{LocalizedDisplayName=$Name;CI_ID=$n;ModelName="Scope/App$n";SoftwareVersion=$SoftwareVersion;LocalizedDescription=$Description;AutoInstall=[bool]$AutoInstall;SDMPackageXML='';Types=@()}; Update-MockXml $mecm.Apps[$Name] }
function Set-CMApplication { [CmdletBinding()]param($Name,$SoftwareVersion,$AutoInstall,$IconLocationFile) $mecm.Writes++; if ($SoftwareVersion) { $mecm.Apps[$Name].SoftwareVersion=$SoftwareVersion }; if ($null -ne $AutoInstall) { $mecm.Apps[$Name].AutoInstall=$AutoInstall; Update-MockXml $mecm.Apps[$Name] } }
function Get-CMDeploymentType { [CmdletBinding()]param($ApplicationName,$DeploymentTypeName) $mecm.Apps[$ApplicationName].Types | Where-Object { $_ -and (!$DeploymentTypeName -or $_.LocalizedDisplayName -eq $DeploymentTypeName) } }
function Set-MockType($Bound) {
    $mecm.Writes++
    if (![IO.Directory]::Exists($Bound.ContentLocation)) { throw 'No such content' }
    $a = $mecm.Apps[$Bound.ApplicationName]
    # Like the real cmdlet: what is not given stays, and the content gets a new ID. $mecm.KeepId is a site that ignores it.
    if ($a.Types.Count -and $Bound.Keys -notcontains 'InstallCommand') { if (!$mecm.KeepId) { $mecm.Content++; $a.Types[0].ContentId = $mecm.Content }; Update-MockXml $a; return }
    $mecm.Content++
    $a.Types = @([pscustomobject]@{ContentId=$mecm.Content;LocalizedDisplayName=$Bound.DeploymentTypeName;Technology='Script';ContentLocation=$Bound.ContentLocation;InstallCommand=$Bound.InstallCommand;UninstallCommand=$Bound.UninstallCommand;ScriptText=$Bound.ScriptText;Minutes=$Bound.MaximumRuntimeMins})
    Update-MockXml $a
}
# Same parameters as the real cmdlets, so an unsupported one fails here too.
function Add-CMScriptDeploymentType { [CmdletBinding()]param($ApplicationName,$DeploymentTypeName,$ContentLocation,$InstallCommand,$UninstallCommand,$ScriptLanguage,$ScriptText,$InstallationBehaviorType,$LogonRequirementType,$UserInteractionMode,$RebootBehavior,$MaximumRuntimeMins,$EstimatedRuntimeMins) Set-MockType $PSBoundParameters }
function Set-CMScriptDeploymentType { [CmdletBinding()]param($ApplicationName,$DeploymentTypeName,$ContentLocation,$InstallCommand,$UninstallCommand,$ScriptLanguage,$ScriptText,$RebootBehavior,$MaximumRuntimeMins,$EstimatedRuntimeMins) Set-MockType $PSBoundParameters }
function Get-CMApplicationGroup { [CmdletBinding()]param($Name) $mecm.Groups.Values | Where-Object { !$Name -or $_.LocalizedDisplayName -eq $Name } }
# Seen on a real site: every name a group ever had stays taken until the group is deleted.
function Invoke-CMWmiQuery { [CmdletBinding()]param($Query,$Option)
    if ($Query -notmatch "^SELECT \* FROM SMS_ApplicationGroup WHERE LocalizedDisplayName = '(.*)'$") { throw "Unexpected query $Query" }
    $n = $Matches[1].Replace("\'","'").Replace('\\','\'); $mecm.Groups.Values | Where-Object { $_.LocalizedDisplayName -eq $n -or $_.OldNames -contains $n } }
function New-CMApplicationGroup { [CmdletBinding()]param($Name,$AddApplication,$SoftwareVersion,$Description)
    if ($mecm.Groups.Values | Where-Object { $_.LocalizedDisplayName -eq $Name -or $_.OldNames -contains $Name }) { throw 'could not be added because the same name already exists' }
    $mecm.Writes++; $i=0
    $xml = "<GroupItems>$(foreach ($m in $AddApplication) { $i++; "<GroupItem Order='$i'><ObjectId AuthoringScopeId='Scope' LogicalName='$(($mecm.Apps[$m].ModelName -split '/')[1])'/></GroupItem>" })</GroupItems>"
    $mecm.Groups[$Name] = [pscustomobject]@{LocalizedDisplayName=$Name;CI_ID=99;ModelName="Scope/Group$($mecm.Groups.Count)";LocalizedDescription=$Description;SDMPackageXML=$xml;OldNames=@()} }
function Set-CMApplicationGroup { [CmdletBinding()]param($Name,$IconLocationFile) }
function Start-CMContentDistribution { [CmdletBinding()]param($ApplicationName,$DistributionPointName,$DistributionPointGroupName) $to = "$ApplicationName@$DistributionPointName$DistributionPointGroupName"; if ($to -in $mecm.Sent) { throw 'Content has already been distributed' }; $mecm.Sent += $to }
# As on a real site: a distribution point is found by its full name only, and 'localhost' finds nothing.
function Get-CMDistributionPoint { [CmdletBinding()]param([string]$SiteSystemServerName) foreach ($n in 'CM1.test','CM2.test') { if (!$SiteSystemServerName -or $n -eq $SiteSystemServerName) { [pscustomobject]@{NetworkOSPath="\\$n"} } } }
function Get-CMDistributionPointGroup { [CmdletBinding()]param([string]$Name) foreach ($g in @{Name='Pilot DPs';MemberCount=1},@{Name='Empty DPs';MemberCount=0}) { if ($g.Name -like $Name) { [pscustomobject]$g } } }
function Get-CMTaskSequence { [CmdletBinding()]param($Name,[switch]$Fast) $mecm.Sequences.Values | Where-Object { !$Name -or $_.Name -like $Name } }
function New-CMTaskSequence { [CmdletBinding()]param([switch]$CustomTaskSequence,$Name,$Description) $mecm.Writes++; $mecm.Sequences[$Name] = [pscustomobject]@{Name=$Name;Groups=@();References=@();Sequence=''}; $mecm.Sequences[$Name] }
function New-CMTSStepInstallApplication { [CmdletBinding()]param([ValidateLength(1,50)]$Name,$Application,[int]$RetryCount) if ($Application.Types[0].Technology -ne 'Script' -or !$Application.AutoInstall) { throw "MECM does not offer $($Application.LocalizedDisplayName) here" }; [pscustomobject]@{Name=$Name;App=$Application} }
function New-CMTaskSequenceGroup { [CmdletBinding()]param([ValidateLength(1,50)]$Name,$Step) [pscustomobject]@{Name=$Name;Steps=@($Step)} }
function Add-CMTaskSequenceStep { [CmdletBinding()]param($TaskSequenceName,$Step) if ($mecm.FailSteps) { throw 'mock step failure' }; $mecm.Sequences[$TaskSequenceName].Groups = @($Step); $mecm.Sequences[$TaskSequenceName].References = @($Step.Steps | ForEach-Object { [pscustomobject]@{Package=$_.App.ModelName} }) }
function Remove-CMTaskSequence { [CmdletBinding()]param($InputObject,[switch]$Force) $mecm.Sequences.Remove($InputObject.Name) }
function Update-CMDistributionPoint { [CmdletBinding()]param($ApplicationName,$DeploymentTypeName) if ($ApplicationName -in $mecm.Refuse) { Write-Warning 'The application has changed, please refresh it before refreshing the content_files' } else { $mecm.Resent += @($ApplicationName) } }

$share = "$temp/share2"; $null = [IO.Directory]::CreateDirectory($share)
$p2 = @{PackagePath=$d;ManifestHash=$r.ManifestHash;ContentShare=$share}
$lib = 'Example.Library (x64)'; $groupName = 'Example.App 1.2.3.4 - Application Group'

# 1. A group name MECM still holds stops the run before the first change, together with every other problem
$mecm.Groups['Old - x'] = [pscustomobject]@{LocalizedDisplayName='Old - x';CI_ID=1;ModelName='Scope/Old';LocalizedDescription='';SDMPackageXML='';OldNames=@($groupName)}
$mecm.Apps['Example.App'] = [pscustomobject]@{LocalizedDisplayName='Example.App';CI_ID=50;ModelName='Scope/Other';SoftwareVersion='1.2.3.4';LocalizedDescription='Someone else';SDMPackageXML='<App/>';Types=@()}
$message = try { & "$site/Test.ps1" @p2 6>$null; '' } catch { $_.Exception.Message }
Assert-Check ($message -match 'Nothing was changed' -and $message -match "now called 'Old - x'" -and $message -match 'unmarked MECM object Example\.App') 'A held group name and another problem are reported together'
Assert-Check ($mecm.Writes -eq 0 -and !@(Get-ChildItem $share).Count) 'and nothing was created or copied'
$mecm.Apps.Clear()

# 2. A new publish
& "$site/Test.ps1" @p2 -AppGroupName 'New name' -DistributeContent -SiteServer CM1.test 6>$null
$app = $mecm.Apps['Example.App']; $fw = $mecm.Apps[$lib]
Assert-Check ($mecm.Groups['New name'] -and $app.Types[0].Minutes -eq 60 -and $fw.Types[0].Minutes -eq 30) 'Another group name works, and installs get 60 and 30 minutes'
$files = (Get-ChildItem $app.Types[0].ContentLocation | Sort-Object Name).Name -join ' '
Assert-Check ($files -eq '9N318R854RHH_License.xml Install-StoreApp.ps1 Journal.msix Remove-StoreApp.ps1 StoreApp.json' -and $app.Types[0].ContentLocation -like '*v.1.2.3.4.script') 'The content holds the package, license, install and removal scripts and the settings'
Assert-Check ($app.AutoInstall -and $fw.AutoInstall -and $app.Types[0].UninstallCommand -match 'Remove-StoreApp\.ps1 -Name Example\.App$' -and !$fw.Types[0].UninstallCommand) 'Both are allowed in task sequences, and only the app can be uninstalled'
$before = $mecm.Writes; & "$site/Test.ps1" @p2 -AppGroupName 'New name' 6>$null
Assert-Check ($mecm.Writes -eq $before) 'A repeated run changes nothing'

# 3. What was published, on a simulated device
$kit = "$temp/device"; $null = [IO.Directory]::CreateDirectory("$kit/windows"); $env:windir = "$kit/windows"
$dev = @{ Provisioned=@(); Registered=@(); Registry=@{}; Used=@(); Regions=$null }
function ConvertTo-MockPackage($f) { $x=$f -split '_'; [pscustomobject]@{Name=$x[0];Version=$x[1];Architecture=$x[2];PublisherId=$x[4];PackageName=$f;PackageFullName=$f} }
function Get-AppxProvisionedPackage { [CmdletBinding()]param([switch]$Online) $dev.Provisioned | ForEach-Object { ConvertTo-MockPackage $_ } }
function Get-AppxPackage { [CmdletBinding()]param([switch]$AllUsers,$Name,$PackageTypeFilter) @($dev.Provisioned)+@($dev.Registered) | Where-Object { $_ } | ForEach-Object { ConvertTo-MockPackage $_ } | Where-Object { $_.Name -eq $Name -and ($PackageTypeFilter -eq 'Framework') -eq ($Name -like '*Library') } }
function Add-AppxProvisionedPackage { [CmdletBinding()]param([switch]$Online,$PackagePath,$LicensePath,[switch]$SkipLicense,$Regions)
    $x = Read-StorePackage (Get-Item $PackagePath) x64; $dev.Used += "$($x.Identity.PackageName):$(if ($LicensePath) { 'license' } else { 'skip' })"; $dev.Regions = $Regions
    if (@($dev.Registered) | Where-Object { $_ -like "$($x.Identity.PackageName)_*" -and [version]($_ -split '_')[1] -gt [version]$x.Identity.Version }) { throw (New-Object Runtime.InteropServices.COMException 'Add-AppxProvisionedPackage failed. Error code = 0xc1570118',0xC1570118) }
    $dev.Provisioned += "$($x.Identity.PackageName)_$($x.Identity.Version)_x64__$(Get-StorePublisherId $x.Identity.Publisher)"; [pscustomobject]@{RestartNeeded=$false} }
function Get-WinEvent { [CmdletBinding()]param($FilterHashtable,$MaxEvents) }
function Test-Path { [CmdletBinding()]param([Parameter(Position=0)]$Path,$LiteralPath) $q = if ($LiteralPath) { $LiteralPath } else { $Path }; if ($q -like 'HKLM:*') { $dev.Registry.ContainsKey($q) } else { Microsoft.PowerShell.Management\Test-Path -LiteralPath $q } }
function Get-ItemProperty { [CmdletBinding()]param($LiteralPath) if ($dev.Registry.ContainsKey($LiteralPath)) { [pscustomobject]$dev.Registry[$LiteralPath] } }
function New-ItemProperty { [CmdletBinding()]param($LiteralPath,$Name,$Value,$PropertyType,[switch]$Force) $dev.Registry[$LiteralPath][$Name]=$Value }
function New-Item { [CmdletBinding()]param($Path,$ItemType,[switch]$Force) if ($Path -like 'HKLM:*') { $dev.Registry[$Path]=@{} } else { Microsoft.PowerShell.Management\New-Item -Path $Path -ItemType $ItemType -Force:$Force } }
function Install-Mock($Name) {
    $t = $mecm.Apps[$Name].Types[0]
    if ($t.InstallCommand -notmatch '^powershell\.exe -NoProfile -ExecutionPolicy Bypass -File \.\\Install-StoreApp\.ps1 (-SkipLicense|-LicensePath "\.\\(.+)")$') { throw "Unexpected command $($t.InstallCommand)" }
    $a = if ($Matches[2]) { @{LicensePath=$Matches[2]} } else { @{SkipLicense=$true} }
    $src = [IO.File]::ReadAllText("$($t.ContentLocation)/Install-StoreApp.ps1")
    foreach ($swap in @('[Security.Principal.WindowsIdentity]::GetCurrent()',"[pscustomobject]@{ Name = 'SYSTEM' }"),
        @('([Security.Principal.WindowsPrincipal]$who).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)','$true'),
        @('[Environment]::OSVersion.Version',"[version]'10.0.26200.0'"), @('$PSScriptRoot',"'$($t.ContentLocation)'")) {
        if (!$src.Contains($swap[0])) { throw "Not found: $($swap[0])" }; $src = $src.Replace($swap[0],$swap[1]) }
    [IO.File]::WriteAllText("$kit/run.ps1",$src); $null = & "$kit/run.ps1" @a; $LASTEXITCODE }
function Test-Mock($Name) { (& ([scriptblock]::Create($mecm.Apps[$Name].Types[0].ScriptText))) -eq 'Installed' }
Assert-Check ((Install-Mock 'Example.App') -eq 12 -and !(Test-Mock 'Example.App')) 'Without its framework the app stops with exit code 12'
Assert-Check ((Install-Mock $lib) -eq 0 -and (Test-Mock $lib) -and (Install-Mock 'Example.App') -eq 0 -and (Test-Mock 'Example.App') -and $dev.Used -contains 'Example.App:license') 'Framework, then app with its license: both are detected'
Assert-Check ((Get-Content "$kit/windows/Logs/StoreAppsOffline/Example.App.log" -Raw) -match 'Provisioned: Example\.App_1\.2\.3\.4') 'The install is logged on the device'
# Windows drops an app without regions at the first sign-in after setup. Windows Server does not know the parameter.
$product = 'HKLM:\SYSTEM\CurrentControlSet\Control\ProductOptions'
$dev.Provisioned = @(); $dev.Registry = @{ $product=@{ProductType='WinNT'} }
Assert-Check ((Install-Mock $lib) -eq 0 -and $dev.Regions -eq 'all' -and (Install-Mock 'Example.App') -eq 0 -and $dev.Regions -eq 'all') 'On Windows client every package is provisioned for all regions'
$dev.Provisioned = @(); $dev.Registry = @{ $product=@{ProductType='ServerNT'} }
Assert-Check ((Install-Mock $lib) -eq 0 -and (Install-Mock 'Example.App') -eq 0 -and !$dev.Regions) 'On Windows Server the regions parameter is left out'
$dev.Registry.Clear()
Assert-Check (!(Test-Mock 'Example.App') -and (Install-Mock 'Example.App') -eq 0 -and (Test-Mock 'Example.App')) 'A copy without a license record is not detected, and the install repairs it'
$id13 = Get-StorePublisherId 'CN=Fixture'
$dev.Provisioned = @(); $dev.Registry = @{}; $dev.Registered = @("Example.Library_9.0.0.0_x64__$id13")
Assert-Check (!(Test-Mock $lib) -and (Install-Mock $lib) -eq 0 -and (Test-Mock $lib) -and (Install-Mock 'Example.App') -eq 0) 'A newer framework that Windows keeps counts as installed'
$dev.Registered = @()
Assert-Check (!(Test-Mock $lib)) 'but not once that newer framework is gone'
Assert-Check ((Get-StorePublisherId 'CN=Microsoft Corporation, O=Microsoft Corporation, L=Redmond, S=Washington, C=US') -eq '8wekyb3d8bbwe') 'Publisher ID of Microsoft'
Remove-Item Function:Test-Path,Function:Get-ItemProperty,Function:New-ItemProperty,Function:New-Item

# 4. Applications published by v1.0.2 stay as they are until -UpdateExisting
foreach ($a in $app,$fw) {
    $old = $a.Types[0].ContentLocation -replace '\.script$',''
    [IO.Directory]::Move($a.Types[0].ContentLocation,$old); foreach ($f in 'Install-StoreApp.ps1','StoreApp.json','Remove-StoreApp.ps1') { [IO.File]::Delete("$old/$f") }
    $a.Types[0].ContentLocation = $old; $a.Types[0].InstallCommand = 'powershell.exe -LicensePath 9N318R854RHH_License.xml'; Update-MockXml $a
}
$before = $mecm.Writes; $text = & "$site/Test.ps1" @p2 -AppGroupName 'New name' *>&1 | Out-String
Assert-Check ($mecm.Writes -eq $before -and $text -match 'published by an earlier release and stays as it is' -and $app.Types[0].ContentLocation -notlike '*.script') 'An application from v1.0.2 is left alone, with a hint'
$mecm.Resent = @(); & "$site/Test.ps1" @p2 -AppGroupName 'New name' -UpdateExisting -DistributeContent -SiteServer CM1.test 6>$null
Assert-Check ($app.Types[0].ContentLocation -like '*.script' -and $app.Types[0].InstallCommand -match 'Install-StoreApp' -and $app.ModelName -eq 'Scope/App2' -and $mecm.Resent -contains 'Example.App' -and $mecm.Resent -contains $lib) 'With -UpdateExisting the same application gets the new install script, and its content is sent again'
[IO.File]::AppendAllText("$($app.Types[0].ContentLocation)/Install-StoreApp.ps1",'# older')
Assert-Rejected { & "$site/Test.ps1" @p2 -AppGroupName 'New name' 6>$null } 'differs from this toolkit release'
$mecm.Resent = @(); & "$site/Test.ps1" @p2 -AppGroupName 'New name' -UpdateExisting -DistributeContent -SiteServer CM1.test 6>$null
Assert-Check ($mecm.Resent -contains 'Example.App' -and !((Get-Content "$($app.Types[0].ContentLocation)/Install-StoreApp.ps1" -Raw) -match '# older')) 'An older install script is replaced, and that content is sent again'

# An application from v1.0.5: no removal script, no uninstall command, not allowed in task sequences
[IO.File]::Delete("$($app.Types[0].ContentLocation)/Remove-StoreApp.ps1"); $app.Types[0].UninstallCommand = $null; $app.AutoInstall = $false; Update-MockXml $app
$before = $mecm.Writes
Assert-Rejected { & "$site/Test.ps1" @p2 -AppGroupName 'New name' 6>$null } 'Remove-StoreApp\.ps1 in .* differs from this toolkit release'
Assert-Check ($mecm.Writes -eq $before -and !$app.AutoInstall) 'and nothing was changed'
& "$site/Test.ps1" @p2 -AppGroupName 'New name' -UpdateExisting *>$null
Assert-Check ($app.AutoInstall -and $app.Types[0].UninstallCommand -and [IO.File]::Exists("$($app.Types[0].ContentLocation)/Remove-StoreApp.ps1")) 'With -UpdateExisting an application from v1.0.5 gets its uninstall command and the task sequence setting'

# 5. Targeted cleanup knows the extra files
# [string], as in the real cmdlets: a list of names is refused.
function Get-CMApplicationDeployment { [CmdletBinding()]param([string]$Name) }
function Remove-CMApplication { [CmdletBinding()]param($Name,$InputObject,$ModelName,$Id,[switch]$Force) $mecm.Apps.Remove('Example.App') }
$mecm.Groups.Clear(); $source = $app.Types[0].ContentLocation
& "$site/Cleanup.ps1" @p2 -AppName 'Example.App' -RemoveStagedContent -Force -KeepFolders -Confirm:$false *>$null
Assert-Check (![IO.Directory]::Exists($source) -and [IO.Directory]::Exists($fw.Types[0].ContentLocation)) 'Cleanup removes the app folder with its script and keeps the framework'

# 6. Cleanup selects exact names
$mecm.Apps.Clear(); $mecm.Groups.Clear(); $mark='[WindowsStoreOfflineToolkit:v3]'
foreach ($n in 'Example.App','Old - Example.App','Example.App.Extra') { $null = New-CMApplication -Name $n -SoftwareVersion 1.0.0.0 -Description "$mark [Application] x"; $null = New-CMApplicationGroup -Name "$n - Application Group" -AddApplication $n -Description "$mark x" }
foreach ($n in 'Example.Library (x64)','Example.Library.Extra (x64)') { $null = New-CMApplication -Name $n -SoftwareVersion 1.0.0.0 -Description "$mark [Framework] x" }
function Get-CMApplicationGroupDeployment { [CmdletBinding()]param([string]$Name) }
function Remove-CMApplicationGroup { [CmdletBinding()]param($InputObject,[switch]$Force) $mecm.Groups.Remove($InputObject.LocalizedDisplayName) }
function Remove-CMApplication { [CmdletBinding()]param($InputObject,[switch]$Force) $mecm.Apps.Remove($InputObject.LocalizedDisplayName) }
function Read-Host { $mecm.Answer }
function Get-Selection($Options) { $text = & "$site/Cleanup.ps1" @Options -KeepFolders -WhatIf *>&1 | Out-String; $script:cleanupText = $text; (@([regex]::Matches($text,'(?m)^\s+\[-\] (.+?)\s*$') | ForEach-Object { $_.Groups[1].Value }) | Sort-Object) -join '; ' }
Assert-Check ((Get-Selection @{AppName='example.app'}) -eq 'Example.App; Example.App - Application Group') 'An application name selects only that application and its group'
Assert-Check ((Get-Selection @{AppName='Old - Example.App'}) -eq 'Old - Example.App; Old - Example.App - Application Group') 'A name with spaces works'
Assert-Check ((Get-Selection @{AppName='Example'}) -eq '' -and $cleanupText -match "No toolkit application named 'Example'" -and $cleanupText -match 'Similar names, not selected') 'Part of a name selects nothing and lists similar names'
Assert-Check (((Get-Selection @{AppName='*Example.App'}) -split '; ').Count -eq 4) 'A pattern has to be asked for with *'
Assert-Check ((Get-Selection @{FrameworkName='Example.Library'}) -eq 'Example.Library (x64)' -and (Get-Selection @{FrameworkName='Example.Library (x64)'}) -eq 'Example.Library (x64)') 'A framework name works with and without the architecture'
$mecm.Answer = 'Old - Example.App - Application Group'
Assert-Check ((Get-Selection @{}) -eq 'Old - Example.App - Application Group') 'Menu: a typed group name selects only that group'
$mecm.Answer = 'A1 G2, Example.App.Extra'
Assert-Check ((Get-Selection @{}) -eq 'Example.App; Example.App - Application Group; Example.App.Extra; Example.App.Extra - Application Group; Old - Example.App - Application Group') 'Menu: numbers and names together'
$before = $mecm.Apps.Count
& "$site/Cleanup.ps1" -AppName 'Example' -Force -KeepFolders -Confirm:$false *>$null
Assert-Check ($mecm.Apps.Count -eq $before) 'Without a match nothing is removed'
& "$site/Cleanup.ps1" -AppName 'Example.App' -Force -KeepFolders -Confirm:$false *>$null
Assert-Check (($mecm.Apps.Keys -join '; ') -eq 'Old - Example.App; Example.App.Extra; Example.Library (x64); Example.Library.Extra (x64)' -and ($mecm.Groups.Keys -join '; ') -eq 'Old - Example.App - Application Group; Example.App.Extra - Application Group') 'Removing one application leaves every similar one'
Remove-Item Function:Read-Host
