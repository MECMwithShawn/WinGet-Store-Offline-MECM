# Dot-sourced by Offline.Tests.ps1 after Publisher.ps1, and uses its simulated site. Several releases in one run,
# native applications, distribution, the cleanup options and the two client removal scripts.
$mode = 'ok'
function Reset-Site { $mecm.Apps.Clear(); $mecm.Groups.Clear(); $mecm.Sent=@(); $mecm.Resent=@(); $mecm.Writes=0; $mecm.Sequences.Clear() }
function New-Share { $p = "$temp/$([guid]::NewGuid().ToString('N'))"; $null = [IO.Directory]::CreateDirectory($p); $p }
function New-Release($Folder,$App,$Version,$LibraryVersion,$Bundle,$Architecture='x64') {
    $null = [IO.Directory]::CreateDirectory($Folder)
    $list = @(,@('Example.Library','true',$LibraryVersion,'')) + ,@($App,'false',$Version,"<PackageDependency Name=`"Example.Library`" Publisher=`"CN=Fixture`" MinVersion=`"1.0.0.0`"/>")
    foreach ($x in $list) {
        $build = New-Share
        [IO.File]::WriteAllText("$build/AppxManifest.xml","<Package><Identity Publisher=`"CN=Fixture`" Name=`"$($x[0])`" Version=`"$($x[2])`" ProcessorArchitecture=`"$Architecture`"/><Properties><Framework>$($x[1])</Framework></Properties><Dependencies>$($x[3])</Dependencies></Package>")
        # A framework of one version is the same file in every download.
        $file = "$temp/built_$($x[0])_$($x[2])_$Architecture.msix"
        if (![IO.File]::Exists($file)) { [IO.Compression.ZipFile]::CreateFromDirectory($build,$file) }
        [IO.File]::Copy($file,"$Folder/$($x[0])_$($x[2]).msix")
    }
    [ordered]@{ProductId='9N318R854RHH';Package=$App;Version=$Version;Publisher='CN=Fixture';Arch=$Architecture;LicenseHash=$null;LicenseRequested=$false} | ConvertTo-Json | Set-Content "$Folder/StoreRelease.json"
    $null = & "$root/docs/video-guides/PackageManifest.ps1" -Mode Create -Directory $Folder
    @{PackagePath=$Folder;ManifestHash=(Get-StoreHash "$Folder/manifest-sha256.csv")}
}
function Add-CMAppxDeploymentType { [CmdletBinding()]param($ApplicationName,$ContentLocation,$DeploymentTypeName)
    $mecm.Writes++; $a = $mecm.Apps[$ApplicationName]
    $a.Types = @([pscustomobject]@{LocalizedDisplayName=$DeploymentTypeName;Technology='Windows8App';ContentLocation=(Split-Path $ContentLocation)}); Update-MockXml $a }
function Set-CMWindowsAppxDeploymentType { [CmdletBinding()]param($ApplicationName,$DeploymentTypeName,$ContentLocation,$NewDeploymentTypeName,[switch]$Force)
    $mecm.Writes++; $a = $mecm.Apps[$ApplicationName]
    # MECM names the type after the package again when its content changes.
    if ($ContentLocation) { $a.Types[0].ContentLocation = Split-Path $ContentLocation; $a.Types[0].LocalizedDisplayName = 'Renamed by MECM' }
    if ($NewDeploymentTypeName) { $a.Types[0].LocalizedDisplayName = $NewDeploymentTypeName }
    Update-MockXml $a }
$text = [IO.File]::ReadAllText("$site/Test.ps1")
$call = '(Set-CMAppxProvisionForAllUsers -ApplicationName $name)'
if (!$text.Contains($call)) { throw "Not found: $call" }
[IO.File]::WriteAllText("$site/Test.ps1",$text.Replace($call,'$true'))
function Publish-Mock($Options,$Extra=@{}) { try { $script:publishText = & "$site/Test.ps1" @Options @Extra *>&1 | Out-String; 'done' } catch { $_.Exception.Message } }

# 1. Applications without a license: publish, repeat, upgrade
Reset-Site; $s = New-Share; $rel = "$temp/rel"
$one1 = New-Release "$rel/one1" Example.One 1.0.0.0 2.0.0.0; $one2 = New-Release "$rel/one2" Example.One 2.0.0.0 2.0.0.0
Assert-Check ((Publish-Mock $one1 @{ContentShare=$s}) -eq 'done' -and $mecm.Apps['Example.One'].Types[0].Technology -eq 'Script' -and $mecm.Apps['Example.One'].Types[0].InstallCommand -match '-SkipLicense$' -and $mecm.Apps['Example.One'].Types[0].ContentLocation -like '*v.1.0.0.0.nolicense.script') 'An app without a license is published with the script type too'
$before = $mecm.Writes
Assert-Check ((Publish-Mock $one1 @{ContentShare=$s}) -eq 'done' -and $mecm.Writes -eq $before) 'and repeating that changes nothing'
Assert-Check ((Publish-Mock $one2 @{ContentShare=$s}) -match 'Nothing was changed[\s\S]*requires -UpdateExisting' -and $mecm.Writes -eq $before) 'An upgrade has to be asked for'
Assert-Check ((Publish-Mock $one2 @{ContentShare=$s;UpdateExisting=$true}) -eq 'done' -and $mecm.Apps['Example.One'].SoftwareVersion -eq '2.0.0.0' -and $mecm.Apps['Example.One'].Types[0].LocalizedDisplayName -eq 'Example.One - Script (version or newer)') 'and then replaces the version and keeps the name of the type'
Assert-Check ((Publish-Mock $one1 @{ContentShare=$s;UpdateExisting=$true}) -match 'Refusing downgrade') 'An app is never downgraded'
Assert-Check ((Publish-Mock $one2 @{ContentShare=(New-Share)}) -match 'Nothing was changed[\s\S]*Write -ContentShare the way it was before') 'An app with its content on another share is reported first'

# Published by v1.0.5 with the native type
function Set-Native($Name,$Location) { $a = $mecm.Apps[$Name]; $a.AutoInstall = $false; $a.Types = @([pscustomobject]@{LocalizedDisplayName="$Name - Native AppX";Technology='Windows8App';ContentLocation=$Location}); Update-MockXml $a }
function Remove-CMDeploymentType { [CmdletBinding()]param($ApplicationName,$DeploymentTypeName,[switch]$Force) $mecm.Writes++; $a = $mecm.Apps[$ApplicationName]; $a.Types = @($a.Types | Where-Object { $_.LocalizedDisplayName -ne $DeploymentTypeName }); Update-MockXml $a }
$saveType = ${function:Set-MockType}
# Next to a native type the script type is added, not swapped in.
function Set-MockType($Bound) { $a = $mecm.Apps[$Bound.ApplicationName]; $keep = @($a.Types | Where-Object { $_ -and $_.Technology -eq 'Windows8App' }); & $saveType $Bound; if ($keep) { $a.Types = $keep + $a.Types; Update-MockXml $a } }
Set-Native 'Example.One' "$s/Example.One/v.2.0.0.0"; $before = $mecm.Writes
Assert-Check ((Publish-Mock $one2 @{ContentShare=$s;UpdateExisting=$true}) -match 'Nothing was changed[\s\S]*requires -ConvertDeploymentType' -and $mecm.Writes -eq $before) 'A native application is converted only when asked for'
Assert-Check ((Publish-Mock $one2 @{ContentShare=$s;ConvertDeploymentType=$true;TaskSequenceName='Apps'}) -eq 'done' -and $mecm.Apps['Example.One'].Types.Count -eq 1 -and $mecm.Apps['Example.One'].Types[0].Technology -eq 'Script' -and $mecm.Apps['Example.One'].AutoInstall) 'and is then ready for a task sequence'
${function:Set-MockType} = $saveType

# A license added later, for the same version
Reset-Site; $s = New-Share; $full = @{PackagePath=$d;ManifestHash=$r.ManifestHash}
# The same files without the license.
$folder = "$rel/bare"; $null = [IO.Directory]::CreateDirectory($folder); Get-ChildItem $d -Filter *.??px | Copy-Item -Destination $folder; Get-ChildItem $d -Filter *.msix | Copy-Item -Destination $folder
$receipt = Get-Content "$d/StoreRelease.json" -Raw | ConvertFrom-Json; $receipt.LicenseHash = $null; $receipt.LicenseRequested = $false; $receipt | ConvertTo-Json | Set-Content "$folder/StoreRelease.json"
$null = & "$root/docs/video-guides/PackageManifest.ps1" -Mode Create -Directory $folder
$bare = @{PackagePath=$folder;ManifestHash=(Get-StoreHash "$folder/manifest-sha256.csv")}
Assert-Check ((Publish-Mock $bare @{ContentShare=$s}) -eq 'done' -and (Publish-Mock $full @{ContentShare=$s}) -match 'published without a license\. Add -UpdateExisting') 'Adding a license later has to be asked for'
Assert-Check ((Publish-Mock $full @{ContentShare=$s;UpdateExisting=$true}) -eq 'done' -and $mecm.Apps['Example.App'].Types[0].InstallCommand -match 'LicensePath' -and $mecm.Apps['Example.App'].Types[0].ScriptText -match 'LicenseSupplied') 'and then the same application installs with it'
Assert-Check ((Publish-Mock $bare @{ContentShare=$s;UpdateExisting=$true}) -match 'published with an offline license, and this release has none') 'A license is never dropped'

# 2. A framework that is newer in MECM serves an app that brings an older one
Reset-Site; $s = New-Share; $null = Publish-Mock $one2 @{ContentShare=$s}
$two = New-Release "$rel/two" Example.Two 1.0.0.0 1.5.0.0
$fwBefore = $mecm.Apps['Example.Library (x64)'] | ConvertTo-Json -Depth 4
Assert-Check ((Publish-Mock $two @{ContentShare=$s}) -eq 'done' -and $mecm.Groups['Example.Two 1.0.0.0 - Application Group']) 'An app with an older framework is published'
Assert-Check (($mecm.Apps['Example.Library (x64)'] | ConvertTo-Json -Depth 4) -eq $fwBefore -and ![IO.Directory]::Exists("$s/_Frameworks/Example.Library/v.1.5.0.0.x64.script") -and $publishText -match 'stays at 2\.0\.0\.0') 'and the newer framework stays as it is'
$mecm.Apps['Example.Library (x64)'].Types += $mecm.Apps['Example.Library (x64)'].Types[0]
Assert-Check ((Publish-Mock $two @{ContentShare=$s}) -match 'Review the deployment types for Example\.Library') 'unless somebody changed its deployment types'

# 3. -All
function New-Downloads($Releases) {
    $cwd = New-Share; $n = 0
    foreach ($x in $Releases) { $n++; $to = "$cwd/StoreDownloads/$("$n".PadLeft(12,'a'))-x64"; $null = [IO.Directory]::CreateDirectory($to); Copy-Item $x.PackagePath "$to/$((Get-Content "$($x.PackagePath)/StoreRelease.json" -Raw | ConvertFrom-Json).Version)" -Recurse }
    $cwd }
foreach ($order in @($one1,$two),@($two,$one1)) {
    Reset-Site; $s = New-Share; Push-Location (New-Downloads $order)
    $result = Publish-Mock @{All=$true;ManifestHash=@($order.ManifestHash);ContentShare=$s}
    Pop-Location
    Assert-Check ($result -eq 'done' -and $mecm.Groups.Count -eq 2 -and $mecm.Apps['Example.Library (x64)'].SoftwareVersion -eq '2.0.0.0') 'Two releases with different versions of a framework are published in either order'
}
Reset-Site; Push-Location (New-Downloads @($one2,$one1))
$result = Publish-Mock @{All=$true;ManifestHash=@($one2.ManifestHash,$one1.ManifestHash);ContentShare=$s}
Pop-Location
Assert-Check ($result -eq 'done' -and $mecm.Groups.Count -eq 1 -and $mecm.Apps['Example.One'].SoftwareVersion -eq '2.0.0.0' -and $publishText -match 'Skipping Example\.One 1\.0\.0\.0') 'Of two versions of one app only the newest is published'
# The same framework under another file name would not fit its shared content folder.
$odd = New-Release "$rel/odd" Example.Odd 1.0.0.0 2.0.0.0; [IO.File]::Move("$rel/odd/Example.Library_2.0.0.0.msix","$rel/odd/Library.msix"); [IO.File]::Delete("$rel/odd/manifest-sha256.csv")
$null = & "$root/docs/video-guides/PackageManifest.ps1" -Mode Create -Directory "$rel/odd"; $odd.ManifestHash = Get-StoreHash "$rel/odd/manifest-sha256.csv"
Reset-Site; Push-Location (New-Downloads @($one1,$odd))
Assert-Check ((Publish-Mock @{All=$true;ManifestHash=@($one1.ManifestHash,$odd.ManifestHash);ContentShare=$s}) -match 'hold different files for Example\.Library' -and !$mecm.Writes) 'Different files for one framework are reported before any change'
Pop-Location
Push-Location (New-Share)
Assert-Check ((Publish-Mock @{All=$true;ManifestHash=$one1.ManifestHash;ContentShare=$s}) -match 'There is no folder .*StoreDownloads') 'A missing StoreDownloads folder is named'
Pop-Location

# Task sequence for OSD
Reset-Site; $s = New-Share; $long = New-Release "$rel/long" Example.ALongApplicationNameThatBarelyFits.Name50 1.0.0.0 1.5.0.0; Push-Location (New-Downloads @($one2,$long))
$both = @{All=$true;ManifestHash=@($one2.ManifestHash,$long.ManifestHash);ContentShare=$s;TaskSequenceName='Store apps'}
$result = Publish-Mock $both; $ts = $mecm.Sequences['Store apps']
Assert-Check ($result -eq 'done' -and $ts.Groups.Count -eq 2 -and ($ts.Groups | ForEach-Object { $_.Steps.Count }) -join ',' -eq '2,2') 'The task sequence has one folder per app, each with its framework and the app'
Assert-Check (($ts.Groups[0].Steps.App.LocalizedDisplayName -join ', ') -eq 'Example.Library (x64), Example.One' -and $ts.Groups[1].Steps[0].App.LocalizedDisplayName -eq 'Example.Library (x64)' -and !@($ts.Groups.Steps.Name | Where-Object Length -gt 50)) 'in install order, with names MECM accepts'
$before = $mecm.Writes
Assert-Check ((Publish-Mock $both) -match "Nothing was changed[\s\S]*'Store apps' already exists" -and $mecm.Writes -eq $before) 'An existing task sequence is never changed'
$mecm.FailSteps = $true
$both.TaskSequenceName = 'Second'
Assert-Check ((Publish-Mock $both) -match 'empty task sequence was removed' -and !$mecm.Sequences['Second']) 'A task sequence without its steps does not stay behind'
$mecm.FailSteps = $false
Pop-Location
Assert-Rejected { & "$site/Test.ps1" @one2 -ContentShare $s -TaskSequenceName x -FrameworkExactVersionOnly } 'cannot install native deployment types'
$a = $mecm.Apps['Example.One']; $a.AutoInstall = $false; Update-MockXml $a
Assert-Check ((Publish-Mock $one2 @{ContentShare=$s;TaskSequenceName='Third'}) -eq 'done' -and $a.AutoInstall) 'An application that is already there gets the setting it needs'
Set-Native 'Example.Library (x64)' "$s/x"
Assert-Check ((Publish-Mock $two @{ContentShare=$s;TaskSequenceName='Fourth'}) -match 'Nothing was changed[\s\S]*native deployment type, which a task sequence cannot install') 'A reused native framework is reported first'
$mecm.Answer=''
Assert-Rejected { & "$site/Cleanup.ps1" -AppName 'Example.One' -Force -KeepFolders *>$null } "Nothing was removed[\s\S]*'Store apps' installs Example\.One"
Assert-Check ($mecm.Apps['Example.One'] -and $mecm.Groups.Count -eq 2) 'Cleanup leaves an application that a task sequence installs'

# 4. The content has moved, or its share is written another way
Reset-Site; $s = New-Share; $other = New-Share
$lic = @{PackagePath=$d;ManifestHash=$r.ManifestHash}
$null = Publish-Mock $lic @{ContentShare=$s}; $before = $mecm.Writes
$result = Publish-Mock $lic @{ContentShare=$other}
Assert-Check ($result -match 'Nothing was changed' -and $result.Contains("$s/Example.App/v.1.2.3.4.script") -and $result.Contains("$other/Example.App/v.1.2.3.4.script") -and $mecm.Writes -eq $before -and !@(Get-ChildItem $other).Count) 'Another share is reported with both paths, and nothing is written'
[IO.Directory]::Delete($other); [IO.Directory]::Move($s,$other)
Assert-Check ((Publish-Mock $lic @{ContentShare=$other}) -match 'Nothing was changed' -and ![IO.Directory]::Exists($s)) 'Content that moved is not created again in the old place'
Assert-Check ((Publish-Mock $lic @{ContentShare=$other;UpdateExisting=$true}) -eq 'done' -and $mecm.Apps['Example.App'].Types[0].ContentLocation -eq "$other/Example.App/v.1.2.3.4.script") 'With -UpdateExisting the application follows its content'
$a = $mecm.Apps['Example.App']; $a.Types[0].ContentLocation = "$temp/gone/v.1.2.3.4"; Update-MockXml $a
Assert-Check ((Publish-Mock $lic @{ContentShare=$other}) -match 'content folder of Example\.App is gone' -and ![IO.Directory]::Exists("$temp/gone")) 'A missing folder of an earlier release is not created again either'

# 5. A second download of the same version has a new license
Reset-Site; $s = New-Share; $null = Publish-Mock $lic @{ContentShare=$s}; $before = $mecm.Writes
[IO.File]::WriteAllText("$s/Example.App/v.1.2.3.4.script/9N318R854RHH_License.xml",'<license other="1"/>')
Assert-Check ((Publish-Mock $lic @{ContentShare=$s;UpdateExisting=$true}) -match 'Nothing was changed[\s\S]*Staged SHA-256 mismatch for 9N318R854RHH_License\.xml' -and $mecm.Writes -eq $before) 'Another license in the content folder is reported before any change'

# 6. Distribution
Reset-Site; $s = New-Share
$result = Publish-Mock $lic @{ContentShare=$s;DistributeContent=$true}
Assert-Check ($result -match "no distribution point named 'localhost'" -and $result -match 'CM1\.test, CM2\.test' -and !$mecm.Writes) 'Without a distribution point the run stops first and lists what the site has'
Assert-Check ((Publish-Mock $lic @{ContentShare=$s;DistributeContent=$true;DPGroupName='Pilot*'}) -match "no distribution point group named 'Pilot\*'" -and !$mecm.Writes) 'A group name has to be exact'
Assert-Check ((Publish-Mock $lic @{ContentShare=$s;DistributeContent=$true;SiteServer='CM1.test'}) -eq 'done' -and $mecm.Sent.Count -eq 2 -and !$mecm.Resent.Count) 'New content is sent once'
[IO.File]::AppendAllText("$s/Example.App/v.1.2.3.4.script/Install-StoreApp.ps1",'# older')
Assert-Check ((Publish-Mock $lic @{ContentShare=$s;UpdateExisting=$true}) -eq 'done' -and $publishText -match 'Update the distribution points' -and !$mecm.Resent.Count) 'Changed content without -DistributeContent gives a warning'
Assert-Check ((Publish-Mock $lic @{ContentShare=$s;DistributeContent=$true;SiteServer='CM1.test'}) -eq 'done' -and $mecm.Resent -contains 'Example.App') 'and a later run with -DistributeContent sends it'
[IO.File]::AppendAllText("$s/Example.App/v.1.2.3.4.script/Install-StoreApp.ps1",'# older'); $mecm.Resent = @()
Assert-Check ((Publish-Mock $lic @{ContentShare=$s;UpdateExisting=$true;DistributeContent=$true;DPGroupName='Pilot DPs'}) -eq 'done' -and $mecm.Resent -contains 'Example.App') 'Changed content for a new target also reaches the old one'

# Seen on a real site: MECM refuses the update of some applications with only a warning, and keeps the old content.
[IO.File]::AppendAllText("$s/Example.App/v.1.2.3.4.script/Install-StoreApp.ps1",'# older'); $mecm.Resent = @(); $mecm.Refuse = @('Example.App')
$oldId = $mecm.Apps['Example.App'].Types[0].ContentId; $command = $mecm.Apps['Example.App'].Types[0].InstallCommand
$again = @{ContentShare=$s;UpdateExisting=$true;DistributeContent=$true;SiteServer='CM1.test'}
Assert-Check ((Publish-Mock $lic $again) -eq 'done' -and $mecm.Apps['Example.App'].Types[0].ContentId -ne $oldId -and $mecm.Apps['Example.App'].Types[0].InstallCommand -eq $command -and $mecm.Resent -notcontains 'Example.App') 'Content MECM refuses to update is sent by setting its folder again'
$mecm.KeepId = $true
Assert-Check ((Publish-Mock $lic $again) -match 'did not take the changed content of Example\.App\.') 'If that does not work either, the run stops and names the application'
$mecm.KeepId = $false; $mecm.Refuse = @()
Reset-Site; $s = New-Share
Assert-Check ((Publish-Mock $lic @{ContentShare=$s;DistributeContent=$true;DPGroupName='Empty DPs'}) -match "group 'Empty DPs' has no distribution points" -and !$mecm.Writes) 'An empty distribution point group stops the run before any change'

# The folder in -ConsoleRootFolder is used for application groups too, also when a default one exists.
. ([scriptblock]::Create(($ast.FindAll({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Set-MECMConsoleFolder'},$true)[0].Extent.Text)))
$mecm.Nodes = @([pscustomobject]@{Name='Windows Store Applications';ObjectType=224;ParentContainerNodeID=0;ContainerNodeID=5}); $mecm.Moves = @()
function Get-CimInstance { [CmdletBinding()]param($Namespace,$ClassName,$Filter)
    foreach ($n in $mecm.Nodes) { if ($Filter -match "ParentContainerNodeID = $($n.ParentContainerNodeID)\b" -and $Filter.Replace("\'","'").Contains("Name = '$($n.Name)'")) { $n } } }
function New-CimInstance { [CmdletBinding()]param($Namespace,$ClassName,$Property) $n = [pscustomobject](@{ContainerNodeID=10+$mecm.Nodes.Count}+$Property); $mecm.Nodes += $n; $n }
function Invoke-CimMethod { [CmdletBinding()]param($Namespace,$ClassName,$MethodName,$Arguments) $mecm.Moves += $Arguments.TargetContainerNodeID }
function Get-FolderOf($Id) { $n = $mecm.Nodes | Where-Object ContainerNodeID -eq $Id; if ($n) { "$(Get-FolderOf $n.ParentContainerNodeID)/$($n.Name)" } }
foreach ($folder in "Store's Apps",'Windows Store Applications') {
    Set-MECMConsoleFolder -RootType ApplicationGroup -FolderHierarchy $folder,'Example.App' -InputObject ([pscustomobject]@{ModelName='Scope/Group'}) -SiteCode TST
    Assert-Check ((Get-FolderOf $mecm.Moves[-1]) -eq "/$folder/Example.App") "Application groups go to the console folder '$folder'"
}
Remove-Item Function:Get-CimInstance,Function:New-CimInstance,Function:Invoke-CimMethod

# 7. One application name, two architectures
$x86 = New-Release "$rel/x86" Example.One 3.0.0.0 2.0.0.0 -Architecture x86
Reset-Site; $s = New-Share; $null = Publish-Mock $one1 @{ContentShare=$s}
Assert-Check ((Publish-Mock $x86 @{ContentShare=$s;Arch='x86';UpdateExisting=$true}) -match 'Nothing was changed[\s\S]*already published for x64 devices' -and $mecm.Apps['Example.One'].SoftwareVersion -eq '1.0.0.0') 'An x86 release does not replace the x64 application'
$mecm.Apps['Example.One'].LocalizedDescription = "$mark [Application] Offline Windows Store Package (x64)"
Assert-Check ((Publish-Mock $x86 @{ContentShare=$s;Arch='x86';UpdateExisting=$true}) -match 'already published for x64') 'nor one from an earlier release'
$null = Publish-Mock $lic @{ContentShare=$s}; $a = $mecm.Apps['Example.App']; $a.LocalizedDescription = "$mark [Application] Offline Windows Store Package (neutral)"
. ([scriptblock]::Create(($ast.FindAll({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-DeviceArch'},$true)[0].Extent.Text)))
Assert-Check ((Get-DeviceArch $a) -eq 'x64') 'For a bundle from an earlier release the architecture comes from its settings file'

# 8. The downloader keeps a release only in the license mode that was asked for
$out = "$temp/modes"; $kept = & $download -Id $id -OutDir $out -SkipLicense 6>$null
Assert-Rejected { & $download -Id $id -OutDir $out 6>$null } 'was downloaded without a license\. Use -Force'
Assert-Check ((& $download -Id $id -OutDir $out -SkipLicense 6>$null).ManifestHash -eq $kept.ManifestHash) 'The same license mode keeps the first download'
$null = & $download -Id $id -OutDir $out -Force 6>$null 3>$null
Assert-Check (@(Get-ChildItem $kept.Directory -Filter *_License.xml).Count -eq 1) '-Force replaces it with the licensed one'
Assert-Rejected { & $download -Id $id -OutDir $out -SkipLicense 6>$null } 'was downloaded with a license'

# 9. Cleanup: empty names, the menu, piped names and prompts
function Set-CleanupSite { Reset-Site; foreach ($n in 'Example.App','Unrelated.App','Third.App') { New-CMApplication -Name $n -SoftwareVersion 1.0.0.0 -Description "$mark [Application] x" } }
function Read-Host { $mecm.Prompts++; $mecm.Answer }
Set-CleanupSite; $mecm.Answer = ''; $mecm.Prompts = 0
foreach ($bad in @{AppName=''},@{AppName=$null},@{AppName='Example.App',' '},@{FrameworkName=''}) { Assert-Rejected { & "$site/Cleanup.ps1" @bad -Force -KeepFolders *>$null } 'name is empty' }
Assert-Rejected { @() | & "$site/Cleanup.ps1" -Force -KeepFolders *>$null } 'name is empty'
Assert-Check ($mecm.Apps.Count -eq 3 -and !$mecm.Prompts) 'An empty name removes nothing and opens no menu'
& "$site/Cleanup.ps1" -Force -KeepFolders *>$null
Assert-Check ($mecm.Apps.Count -eq 3 -and $mecm.Prompts -eq 1) 'Menu: Enter alone removes nothing'
'Example.App','Third.App' | & "$site/Cleanup.ps1" -Force -KeepFolders *>$null
Assert-Check (($mecm.Apps.Keys -join ',') -eq 'Unrelated.App') 'All piped names are used, and -Force asks nothing'
$mecm.Apps.Clear(); $mecm.Folders = @([pscustomobject]@{Name='Windows Store Applications';ContainerNodeID=5;ParentContainerNodeID=0}); $mecm.Answer = 'F'
$null = New-CMApplication -Name 'Example.App' -SoftwareVersion 1.0.0.0 -Description "$mark [Application] x"
function Get-CimInstance { [CmdletBinding()]param($Namespace,$ClassName,$Filter) if ($Filter -eq 'ObjectType = 6000') { $mecm.Folders } }
function Get-CMFolder { [CmdletBinding()]param([int]$Id) $mecm.Folders | Where-Object ContainerNodeID -eq $Id }
function Remove-CMFolder { [CmdletBinding()]param($InputObject,[switch]$Force) $mecm.Folders = @() }
& "$site/Cleanup.ps1" -Force *>$null
Assert-Check (!$mecm.Folders.Count -and $mecm.Apps.Count -eq 1) 'Menu: F removes empty folders and no application'
Remove-Item Function:Read-Host,Function:Get-CimInstance
# A separate process without anybody to answer, the way a scheduled run works.
[IO.File]::WriteAllText("$temp/prompt.ps1",@"
function Get-CMApplication { [pscustomobject]@{LocalizedDisplayName='Example.App';CI_ID=1;ModelName='Scope/1';SoftwareVersion='1.0.0.0';LocalizedDescription='$mark [Application] x';SDMPackageXML='<App/>'} }
function Get-CMApplicationGroup {}; function Get-CMApplicationDeployment {}; function Get-CMTaskSequence {}
function Remove-CMApplication { [CmdletBinding()]param(`$InputObject,[switch]`$Force) 'REMOVED' }
& '$site/Cleanup.ps1' -AppName Example.App -Force -KeepFolders
"@)
Assert-Check ((& ([Environment]::ProcessPath) -NoProfile -NonInteractive -File "$temp/prompt.ps1" 2>&1 | Out-String) -match 'REMOVED') '-Force works unattended'

# 10. Client removal scripts, on a simulated device. Each clears the license record.
$dev = @{ Packages=@(); Registry=@() }
function Test-Path { [CmdletBinding()]param([Parameter(Position=0)]$Path,$LiteralPath) $q = if ($LiteralPath) { $LiteralPath } else { $Path }; if ($q -like 'HKLM:*') { $q -in $dev.Registry } else { Microsoft.PowerShell.Management\Test-Path -LiteralPath $q } }
function Remove-Item { [CmdletBinding()]param([Parameter(Position=0)]$Path,$LiteralPath,[switch]$Recurse,[switch]$Force) $q = if ($LiteralPath) { $LiteralPath } else { $Path }; if ($q -like 'HKLM:*') { $dev.Registry = @($dev.Registry | Where-Object { $_ -ne $q }) } else { Microsoft.PowerShell.Management\Remove-Item -Path $q -Recurse:$Recurse -Force:$Force } }
function New-Item { [CmdletBinding()]param($Path,[switch]$Force) $dev.Registry += $Path }
function Get-ChildItem { [CmdletBinding()]param([Parameter(Position=0)]$Path) }
# Linux has no HKLM: drive to join paths on.
function Join-Path { param($Path,$ChildPath) "$Path\$ChildPath" }
function Get-AppxPackage { [CmdletBinding()]param([switch]$AllUsers,$Name,$PackageTypeFilter) if (!$PackageTypeFilter -or $PackageTypeFilter -eq 'Main') { $dev.Packages | Where-Object { !$Name -or $_.Name -eq $Name } } }
function Get-AppxProvisionedPackage { [CmdletBinding()]param([switch]$Online) $dev.Packages | ForEach-Object { [pscustomobject]@{DisplayName=$_.Name;PackageName=$_.PackageFullName} } }
function Remove-AppxProvisionedPackage { [CmdletBinding()]param([switch]$Online,$PackageName) }
function Remove-AppxPackage { [CmdletBinding()]param($Package,[switch]$AllUsers,$User) $dev.Packages = @($dev.Packages | Where-Object { $_.PackageFullName -ne $Package }) }
function Invoke-Removal($File,$Options=@{}) {
    # Exit codes come from 'exit'. SetShouldExit would end the test run.
    $src = [IO.File]::ReadAllText("$root/$File")
    foreach ($swap in @('[Security.Principal.WindowsIdentity]::GetCurrent()',"[pscustomobject]@{ Name = 'SYSTEM' }"),@('$Host.SetShouldExit($Code)','')) { if (!$src.Contains($swap[0])) { throw "Not found: $($swap[0])" }; $src = $src.Replace($swap[0],$swap[1]) }
    [IO.File]::WriteAllText("$temp/removal.ps1",$src); $lines = & "$temp/removal.ps1" @Options; "$LASTEXITCODE $(@($lines)[-1])" }
foreach ($case in @('Remove-StoreApp.ps1','Example.App',@{Name='Example.App'}),@('Remove-AppInstaller.ps1','Microsoft.DesktopAppInstaller',@{})) {
    $record = "HKLM:\SOFTWARE\StoreAppsOffline\$($case[1])"; $keep = 'HKLM:\SOFTWARE\StoreAppsOffline\Other.App'
    foreach ($present in $true,$false) {
        $dev.Registry = @($record,$keep)
        $dev.Packages = @(if ($present) { [pscustomobject]@{Name=$case[1];PackageFullName="$($case[1])_1.0.0.0_x64__test";NonRemovable=$false;SignatureKind='Store';IsFramework=$false;Dependencies=@();PackageUserInformation=@()} })
        $result = Invoke-Removal $case[0] $case[2]
        Assert-Check ($result -match '^0 SUCCESS' -and !$dev.Packages.Count -and ($dev.Registry -join ',') -eq $keep) "$($case[0]) clears the license record when the app is $(if ($present) { 'removed' } else { 'already gone' })"
    }
}
$dev.Packages = @([pscustomobject]@{Name='Example.App';PackageFullName='Example.App_1.0.0.0_x64__test';NonRemovable=$true;SignatureKind='Store';IsFramework=$false;Dependencies=@();PackageUserInformation=@()}); $dev.Registry = @($record)
Assert-Check ((Invoke-Removal 'Remove-StoreApp.ps1' @{Name='Example.App'}) -match '^2 REFUSED' -and $dev.Packages.Count -eq 1 -and $dev.Registry.Count -eq 1) 'A protected app is refused, and its record stays'
Microsoft.PowerShell.Management\Remove-Item Function:Test-Path,Function:New-Item,Function:Get-ChildItem,Function:Join-Path,Function:Get-AppxPackage,Function:Get-AppxProvisionedPackage,Function:Remove-Item
