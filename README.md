![MECM with Shawn — Deploy Microsoft Store apps offline with WinGet and MECM](.github/winget-store-download.png)

[![Official Method — WinGet](https://img.shields.io/badge/Official%20Method-WinGet-238636.svg)](#which-method-should-i-use)
[![PowerShell](https://img.shields.io/badge/PowerShell-5.1%20%7C%207%2B-blue.svg)](https://github.com/PowerShell/PowerShell)
[![Platform](https://img.shields.io/badge/Platform-Windows%2010%20%7C%20Windows%2011-0078D6.svg)](https://www.microsoft.com/windows)
[![MECM / SCCM](https://img.shields.io/badge/Deployment-MECM%20%2F%20SCCM%20%7C%20Intune-238636.svg)](https://learn.microsoft.com/mem/configmgr/)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

This PowerShell toolkit uses `winget download` to collect Microsoft Store apps, dependencies and offline licenses on a connected Windows PC. Deploy them to offline clients with Microsoft Configuration Manager (MECM).

## Which method should I use?

Start with **WinGet** for most deployments. Choose **FE3** if you need a specific release ring, multiple package versions, or a package-only download without signing in.

| Feature | [WinGet toolkit](https://github.com/MECMwithShawn/WinGet-Store-Offline-MECM#readme) | [FE3 toolkit](https://github.com/MECMwithShawn/Windows-Store-Offline-Environments#readme) |
| --- | --- | --- |
| Download method | Microsoft’s [official WinGet command](https://learn.microsoft.com/en-us/windows/package-manager/winget/download) with the `msstore` source | Custom client for the Store catalog and Windows Update FE3 |
| Sign-in | The default workflow requires Microsoft Entra sign-in | No sign-in for packages alone |
| Offline license | Requested by default. Use `-SkipLicense` to omit it. | Optional. Use `-WithLicense` to request it through WinGet. |
| Package selection | Store product ID and architecture | Also supports `-Ring`, `-AllVersions` and `-MainPackageOnly` |
| Offline deployment | MECM application groups and distribution points | Same MECM workflow |

Both toolkits require an authorized Microsoft Entra account to obtain an [offline license](https://github.com/MECMwithShawn/Windows-Store-Offline-Environments#store-licenses-offline-launch). Check the publisher’s distribution terms and test the app on a disconnected PC. Some apps install without a license file but won’t launch offline.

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

- **Defaults** include the offline license. The old `-WithLicense` switch still works. Use `-SkipLicense` only if your rights and the app permit deployment without the XML. It omits the license request and cannot grant distribution rights.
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

- `-UpdateExisting` allows upgrades of toolkit-owned applications. Downgrades and unmarked name collisions stop the run. `-ConvertDeploymentType` separately authorizes conversion of a single native deployment type to the script type. Review affected deployments first.
- `-All` publishes every release in the `StoreDownloads` folder of the current directory. The downloader writes to `C:\StoreDownloads`, so run `-All` from the folder that holds your copy. Supply approved hashes as an array to `-ManifestHash`. If an app is there in several versions, only the newest one is published.
- A framework that is already newer in MECM stays as it is, and the new application uses it.
- Write `-ContentShare` the same way each time, for example always with the full server name. If an application has its content at another path, the publisher stops and shows both. `-UpdateExisting` moves a framework or licensed app to the new path.
- `-DistributeContent -DPGroupName 'Pilot DPs'` requests distribution, and updates content that was distributed before. Without `-DPGroupName`, give the distribution point's full server name in `-SiteServer`. Verify **Monitoring → Distribution Status → Content Status** before deploying to a pilot collection. Confirm installation and launch using a clean offline profile.
- `Remove-MECMStoreApp.ps1 -All -RemoveStagedContent` is blocked. Targeted file cleanup requires a single exact main app, its verified release, the original share and confirmed removal. Shared frameworks and other release folders stay in place. Preview with `-WhatIf` first.

- MECM keeps the old name of a renamed group reserved until that group is deleted. If the publisher needs such a name, it stops and names the group that holds it. Choose another name with `-AppGroupName`.
- `Remove-MECMStoreApp.ps1 -All` also selects objects made by [the FE3 toolkit](https://github.com/MECMwithShawn/Windows-Store-Offline-Environments#readme), because both use the same marker. On a site with both, use `-AppName` with the exact application name. Groups that contain the application are removed with it. Patterns need a `*`. `-Force` skips every prompt, for unattended runs.

## On the clients

- **PowerShell execution policy.** Frameworks and licensed apps use an unsigned PowerShell detection script. In the client settings, set **Computer Agent → PowerShell execution policy** to **Bypass**. Otherwise detection can fail even though the app installed. If your policy requires signed scripts, sign the detection scripts instead.
- **Log.** Frameworks and licensed apps are installed by [Install-StoreApp.ps1](Install-StoreApp.ps1), which writes `C:\Windows\Logs\StoreAppsOffline\<PackageName>.log` (frameworks add the architecture to the name). An app published without a license uses MECM's native Windows app type, so look in `AppEnforce.log` for it.
- **Exit codes.** `0` means installed, or this version or a newer one is already there. For a licensed app the record of its license has to be there too: a newer copy without it gives `11`. `3010` means a restart is needed. The other codes are explained at the top of `Install-StoreApp.ps1`, and the log gives the reason in words.
- **Applications published by v1.0.2 or earlier** stay as they are. Run the publisher again with `-UpdateExisting` to give them the install script, its log and the longer run time, then update the distribution points (or add `-DistributeContent`).

## Coming from the FE3 toolkit

The earlier MECM with Shawn videos use the [FE3 toolkit](https://github.com/MECMwithShawn/Windows-Store-Offline-Environments#readme). If you’re switching to WinGet, review the [download differences](#which-method-should-i-use) and the [changelog](CHANGELOG.md). The MECM publishing, distribution and pilot steps stay the same.

For the manual console method, the full operating procedure (SOP) and lessons learned, see the FE3 toolkit’s [deployment guide](https://github.com/MECMwithShawn/Windows-Store-Offline-Environments/blob/master/MECM-Store-App-Deployment-Guide.md), [SOP](https://github.com/MECMwithShawn/Windows-Store-Offline-Environments/blob/master/docs/SOP-MECM-Store-App-Deployment.md) and [lessons learned](https://github.com/MECMwithShawn/Windows-Store-Offline-Environments/blob/master/Lessons-Learned.md).

## Tools in this Repository

| Tool / Guide | Description |
|---|---|
| [`Download-StoreApp.ps1`](Download-StoreApp.ps1) | Collects a signed release, dependencies and requested license using WinGet. |
| [`Publish-MECMStoreApp.ps1`](Publish-MECMStoreApp.ps1) | Automates creating native MECM applications with "Provision for all users", stages content to UNC, and builds sequenced **Application Groups**. |
| [`Install-StoreApp.ps1`](Install-StoreApp.ps1) | Runs on the client. The publisher copies it next to each framework and licensed app. Checks the package and its requirements, installs it for all users and writes a log. |
| [`Remove-MECMStoreApp.ps1`](Remove-MECMStoreApp.ps1) | Cleanup utility for testing: removes toolkit-owned Application Groups, Applications, Console Folders, and optional staged UNC content. |
| [`Remove-StoreApp.ps1`](Remove-StoreApp.ps1) | Client-side removal for **MECM Run Scripts**: removes one Store app (exact package name) for all users and deprovisions it. Refuses frameworks, Windows system packages, packages other apps depend on, and apps Windows flags NonRemovable unless `-ForceProtected Yes` is passed. |
| [`Remove-AppInstaller.ps1`](Remove-AppInstaller.ps1) | Client-side forced removal of App Installer (winget) for **MECM Run Scripts**, for Windows builds that flag it NonRemovable. Uses an unsupported method - read the script header first. |

---

## Offline tests

Run `pwsh -NoProfile -File ./tests/Offline.Tests.ps1` with PowerShell 7. The tests use synthetic packages and mock WinGet. On Linux they also simulate publishing to an MECM site and installing on a client. No live site is needed.

## Video companion guides

The `PackageManifest.ps1` hash helper lives in [docs/video-guides](docs/video-guides/README.md), along with the companion notes for the MECM with Shawn WinGet series.

## License

MIT - see [LICENSE](LICENSE).
