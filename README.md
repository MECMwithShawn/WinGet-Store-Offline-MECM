![MECM with Shawn — Deploy Microsoft Store apps offline with WinGet and MECM](.github/winget-store-download.png)

[![Official Method — WinGet](https://img.shields.io/badge/Official%20Method-WinGet-238636.svg)](#why-winget)
[![PowerShell](https://img.shields.io/badge/PowerShell-5.1%20%7C%207%2B-blue.svg)](https://github.com/PowerShell/PowerShell)
[![Platform](https://img.shields.io/badge/Platform-Windows%2010%20%7C%20Windows%2011-0078D6.svg)](https://www.microsoft.com/windows)
[![MECM / SCCM](https://img.shields.io/badge/Deployment-MECM%20%2F%20SCCM%20%7C%20Intune-238636.svg)](https://learn.microsoft.com/mem/configmgr/)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

This PowerShell toolkit uses `winget download` to collect Microsoft Store apps, dependencies and offline licenses on a connected Windows PC. Deploy them to offline clients with Microsoft Configuration Manager (MECM).

## Why WinGet?

`winget download` is Microsoft's [official way](https://learn.microsoft.com/en-us/windows/package-manager/winget/download) to get Microsoft Store packages for offline use.

- **Sign-in.** It needs a Microsoft Entra account. The offline license also needs one of the roles listed below.
- **Offline license.** Requested by default. Use `-SkipLicense` to leave it out. Some apps install without a license file but won't launch offline.
- **Deployment.** MECM application groups for PCs that are in use, or a [task sequence for OSD](#install-apps-during-osd).

Check the publisher's distribution terms, and test the app on a disconnected PC.

## Get the app on a connected Windows 11 PC

Use [WinGet 1.8 or later](https://learn.microsoft.com/en-us/windows/package-manager/winget/download) from App Installer. [Microsoft's offline distribution guidance](https://techcommunity.microsoft.com/blog/intunecustomersuccess/downloading-microsoft-store-apps-using-windows-package-manager/4208020) explains that the publisher must allow organizational offline distribution of the packaged app. Check your agreement and device scope before distributing it. Free pricing alone does not establish permission.

The following is the standalone Microsoft command for the Journal example. It illustrates what WinGet does. **For the MECM workflow below, run the wrapper once instead.** The wrapper adds the receipt and verification files the publisher needs.

```powershell
winget --version
winget search "Microsoft Journal" --source msstore
winget download --id 9N318R854RHH --exact --source msstore --architecture x64 --download-directory .\Journal
```

Review the agreements and sign in when prompted. To generate the offline license, Microsoft lists the Entra **License Administrator**, **User Administrator** or **Global Administrator** role. If the publisher disallows offline distribution, stop and ask about an enterprise installer. The toolkit does not retry through anonymous Windows Update requests.

## Prepare a verified release

Keep the repository together, including [StorePackage.ps1](StorePackage.ps1), [Install-StoreApp.ps1](Install-StoreApp.ps1) and [PackageManifest.ps1](docs/video-guides/PackageManifest.ps1). Run from the toolkit directory.

```powershell
$result = .\Download-StoreApp.ps1 -Id 9N318R854RHH -Arch x64
$result | Format-List Directory, ManifestHash
```

The downloader passes one exact product ID to WinGet. Run it with no `-Id` to type an app name and pick from numbered Store matches (the name search uses the Store's public search endpoint; the download itself always goes through WinGet). Use an ID in automation. WinGet retrieves the app, dependencies and offline license in one operation. The script checks signatures, reads the package manifests and checks the XML filename against the requested product. Check the displayed identity, publisher and app terms yourself. These technical checks cannot establish a license entitlement.

- **Defaults** include the offline license. The old `-WithLicense` switch still works. Use `-SkipLicense` only if your rights and the app permit deployment without the XML. The script warns when the app needs one; see [the offline license guide](docs/offline-license.md) for the reason and a list of apps. It omits the license request and cannot grant distribution rights.
- **Output** goes to `C:\StoreDownloads\<ProductID>-<arch>\<version>` (change with `-OutDir`; keep it short, Windows paths stop at 260 characters). Each flat release contains the package files, requested license, `StoreRelease.json` and `manifest-sha256.csv`. Supported desktop targets are x64, x86 and arm64, one per download.
- **Refresh** with `-Force` only after reviewing a changed release. A failed download leaves the verified folder in place. A successful replacement retains the previous version under a separate backup path. Protect offline license files and keep backups out of source control.

## Publish on the disconnected side

Transfer the entire version folder by your approved process. Send the **manifest hash separately through a trusted channel**. Never recreate the manifest from the received copy. Provision a dedicated UNC folder for the site and publishing account. The publisher cannot create shares or grant access.

```powershell
$dir = Read-Host 'Full path to the received version folder'
$trusted = Read-Host 'Trusted SHA-256 from the connected computer'
$share = Read-Host 'Existing dedicated UNC subfolder'
$publish = @{ PackagePath = $dir; ManifestHash = $trusted; ContentShare = $share; Arch = 'x64' }
.\Publish-MECMStoreApp.ps1 @publish -WhatIf
# Review the proposed order, license and paths before running the next command.
.\Publish-MECMStoreApp.ps1 @publish
```

The preview checks the input and prints the local plan. It does not query the site. A real run requires the Configuration Manager console and the trusted hash for each release. The publisher checks the existing application and group identities, versions and deployment types of every release before staging, and reports all problems together. Nothing is changed until they are solved. It compares file hashes even for same-size files and stops on a conflicting version folder. Read back the group in the console before deploying.

- `-UpdateExisting` allows upgrades of toolkit-owned applications. Downgrades and unmarked name collisions stop the run. `-ConvertDeploymentType` separately authorizes conversion of a single native deployment type to the script type. Apps that v1.0.5 or earlier published without a license have the native type and need it once. Review affected deployments first.
- `-All` publishes every release in the `StoreDownloads` folder of the current directory. The downloader writes to `C:\StoreDownloads`, so run `-All` from the folder that holds your copy. Supply approved hashes as an array to `-ManifestHash`. If an app is there in several versions, only the newest one is published.
- A framework that is already newer in MECM stays as it is, and the new application uses it.
- Write `-ContentShare` the same way each time, for example always with the full server name. If an application has its content at another path, the publisher stops and shows both. `-UpdateExisting` moves the application to the new path.
- `-DistributeContent -DPGroupName 'Pilot DPs'` requests distribution, and updates content that was distributed before. Without `-DPGroupName`, give the distribution point's full server name in `-SiteServer`. Verify **Monitoring → Distribution Status → Content Status** before deploying to a pilot collection. Confirm installation and launch using a clean offline profile.
- `Remove-MECMStoreApp.ps1 -All -RemoveStagedContent` is blocked. Targeted file cleanup requires a single exact main app, its verified release, the original share and confirmed removal. Shared frameworks and other release folders stay in place. Preview with `-WhatIf` first.

- MECM keeps the old name of a renamed group reserved until that group is deleted. If the publisher needs such a name, it stops and names the group that holds it. Choose another name with `-AppGroupName`.
- `Remove-MECMStoreApp.ps1 -All` selects everything with this toolkit's marker, also objects made by earlier MECM with Shawn toolkits. To remove one application, use `-AppName` with the exact application name. Groups that contain the application are removed with it. Patterns need a `*`. `-Force` skips every prompt, for unattended runs.

## Why script deployment types

MECM has its own deployment type for Windows app packages. This toolkit uses a **script** deployment type for every app and framework instead:

| | Native Windows app type | Script type (this toolkit) |
| --- | --- | --- |
| Install during OSD | No. The [Install Application step](https://learn.microsoft.com/en-us/mem/configmgr/osd/understand/task-sequence-steps#BKMK_InstallApplication) accepts only Windows Installer and script types, so the app arrives after OSD, through a deployment to a collection. | Yes |
| PC already has a newer framework | Looks for the exact version. If only a newer one is there, the install can fail with `0x800700B7`, and the application group stops. | The same version or a newer one counts as installed |
| Offline license file | Cannot supply one | Installs with the license |
| Log | `AppEnforce.log` | `AppEnforce.log`, plus a log in plain words for each package |

The native type is fine for a simple deployment to PCs that are already in use, if you create it by hand in the console.

## Install apps during OSD

The Install Application step does not accept application groups, so each application needs its own step, frameworks first. The publisher can build that for you:

```powershell
.\Publish-MECMStoreApp.ps1 @publish -DistributeContent -DPGroupName 'All DPs' -TaskSequenceName 'Microsoft Store Apps'
```

This publishes as usual and creates a task sequence with one folder per app. In each folder there is one step per framework, then the app. In your OSD task sequence, add a **Run Task Sequence** step that calls it, after **Setup Windows and ConfigMgr**.

- `smsts.log` shows which step failed, and you can disable one app without touching the others.
- A framework that two apps need is there twice. The second step finds it installed and does nothing.
- Use `-All` to put several apps in one task sequence. An existing task sequence is never changed.
- To add the steps yourself, publish without `-TaskSequenceName`. New applications already have **Allow this application to be installed from the Install Application task sequence action without being deployed** turned on. `-UpdateExisting` turns it on for older ones.
- If a step fails with `DownloadFailed` and `0x80004005`, check the boundary groups. A PC that has not joined the domain yet does not match an Active Directory site boundary, so use an IP range.
- The apps are installed for all users, and each user gets them at sign-in. Test on one PC first, and open the app there without a network connection.

## On the clients

- **PowerShell execution policy.** The applications use an unsigned PowerShell detection script. In the client settings, set **Computer Agent → PowerShell execution policy** to **Bypass**. Otherwise detection can fail even though the app installed. If your policy requires signed scripts, sign the detection scripts instead.
- **Log.** [Install-StoreApp.ps1](Install-StoreApp.ps1) installs every package and writes `C:\Windows\Logs\StoreAppsOffline\<PackageName>.log` (frameworks add the architecture to the name).
- **Uninstall.** Apps can be uninstalled from Software Center or with an Uninstall deployment, which runs [Remove-StoreApp.ps1](Remove-StoreApp.ps1). Frameworks stay, because other apps can need them.
- **Exit codes.** `0` means installed, or this version or a newer one is already there. For a licensed app the record of its license has to be there too: a newer copy without it gives `11`. `3010` means a restart is needed. The other codes are explained at the top of `Install-StoreApp.ps1`, and the log gives the reason in words.
- **Applications published by an earlier release** keep working as they are. Run the publisher again with `-UpdateExisting` to give them the current install script, the uninstall command and the OSD setting, then update the distribution points (or add `-DistributeContent`).

## Tools in this Repository

| Tool / Guide | Description |
|---|---|
| [`Download-StoreApp.ps1`](Download-StoreApp.ps1) | Collects a signed release, dependencies and requested license using WinGet. |
| [`Publish-MECMStoreApp.ps1`](Publish-MECMStoreApp.ps1) | Creates MECM applications that install for all users, stages content to UNC, and builds sequenced **Application Groups** and an optional task sequence for OSD. |
| [`Install-StoreApp.ps1`](Install-StoreApp.ps1) | Runs on the client. The publisher copies it next to each package. Checks the package and its requirements, installs it for all users and writes a log. |
| [`Remove-MECMStoreApp.ps1`](Remove-MECMStoreApp.ps1) | Cleanup utility for testing: removes toolkit-owned Application Groups, Applications, Console Folders, and optional staged UNC content. |
| [`Remove-StoreApp.ps1`](Remove-StoreApp.ps1) | Client-side removal, used as the uninstall command of each app and for **MECM Run Scripts**: removes one Store app (exact package name) for all users and deprovisions it. Refuses frameworks, Windows system packages, packages other apps depend on, and apps Windows flags NonRemovable unless `-ForceProtected Yes` is passed. |
| [`Remove-AppInstaller.ps1`](Remove-AppInstaller.ps1) | Client-side forced removal of App Installer (winget) for **MECM Run Scripts**, for Windows builds that flag it NonRemovable. Uses an unsupported method - read the script header first. |

---

## Offline tests

Run `pwsh -NoProfile -File ./tests/Offline.Tests.ps1` with PowerShell 7. The tests use synthetic packages and mock WinGet. On Linux they also simulate publishing to an MECM site and installing on a client. No live site is needed.

## Video companion guides

The `PackageManifest.ps1` hash helper lives in [docs/video-guides](docs/video-guides/README.md), along with the companion notes for the MECM with Shawn WinGet series.

## License

MIT - see [LICENSE](LICENSE).
