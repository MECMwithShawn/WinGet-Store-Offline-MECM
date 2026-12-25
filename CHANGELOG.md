# Changelog

All notable changes to the WinGet Store Offline MECM toolkit.

---

## v1.1.3

### docs

- [Offline license guide](docs/offline-license.md): the app list now comes from opening the apps on offline PCs without any license, and it shows that the result depends on the app version.
- It quotes Microsoft's description of `appLicensing`. The v1.1.2 text said that no such page was found, which was wrong.
- New section: Terminal and PowerShell without an account.

## v1.1.2

### Download-StoreApp.ps1

- With `-SkipLicense`, the script reads the app's manifest and warns when the app doesn't declare `appLicensing`. Expect such an app not to open offline, unless the PC already has a license for it.

### Publish-MECMStoreApp.ps1

- The same warning when a release without a license is published.
- Applications get the app's own logo from the package, up to 512 pixels. Before, some got a small icon, or the icon of a program with the same name on the server.

### docs

- New [offline license guide](docs/offline-license.md): what is in the file, which apps need it, which account can download it, and an app list.

## v1.1.1

### Install-StoreApp.ps1

- Apps installed during OSD now stay. Windows dropped them at the first sign-in after Windows setup (event 809 in the AppXDeploymentServer log), because they were provisioned without `-Regions all`. On Windows Server the parameter is left out, because only Windows client supports it.
- To update apps published with an earlier version, run Publish-MECMStoreApp.ps1 again with `-UpdateExisting -DistributeContent`.

### Publish-MECMStoreApp.ps1

- Changed content now reaches the distribution points when MECM refuses the normal update ("The application has changed, please refresh it"). If that fails too, the run stops and names the applications.
- An empty distribution point group in `-DPGroupName` now stops the run before any change. Before, nothing was sent and no error was shown.
- `-ConsoleRootFolder` now also applies to application groups when a "Windows Store Applications" or "Windows Store Apps" folder exists.

## v1.1.0

### Publish-MECMStoreApp.ps1

- Every app now gets a script deployment type, also without a license. The Install Application step of an OSD task sequence accepts it, and a newer version on the PC counts as installed. Before, apps without a license got MECM's native type, which cannot be used in OSD.
- `-TaskSequenceName` creates a task sequence for OSD with one folder per app, and in it one step per framework and then the app.
- New applications are allowed in the Install Application step without being deployed. `-UpdateExisting` turns this on for older ones.
- Apps have an uninstall command. It runs `Remove-StoreApp.ps1`, which is now part of their content.
- A license can be added later for the same version, with `-UpdateExisting`. Publishing without it over a licensed application is refused.
- With `-All`, different files for the same framework, also when only the name differs, are reported before any change.
- Apps that an earlier release published without a license have the native type. Add `-ConvertDeploymentType` once to change them.

### Remove-MECMStoreApp.ps1

- Stops before any change if a task sequence installs a selected application.
- A preview with `-WhatIf` no longer lists unrelated "Set Alias" lines.

### README

- Explains why the toolkit uses script deployment types, and how to install apps during OSD.

## v1.0.5

Fixes from an independent review of v1.0.4.

### Publish-MECMStoreApp.ps1

- An app can be published when MECM already has a newer version of one of its frameworks. The newer framework stays as it is. Before, the publisher refused, and `-All` could stop after the first app.
- If an application has its content at another path than `-ContentShare` gives, the publisher stops before any change and shows both paths. Before, it failed later, or created the old folder again without the install script.
- `-DistributeContent` always updates content that was distributed before. Before, a change made by an earlier run was not sent.
- `-DistributeContent` checks the distribution point or group first and lists what the site has. The default, `localhost`, is usually not the name of a distribution point.
- A release for another architecture no longer replaces an application of the same name.
- Different files in an existing content folder, such as a newer license, are reported before any change.
- `-All` publishes only the newest version of each app, and names the folder it searches if it is missing.

### Download-StoreApp.ps1

- If the version is already there with a license and you ask for it without one, or the other way round, the script stops and points to `-Force`. Before, it returned the wrong one.

### Remove-MECMStoreApp.ps1

- An empty `-AppName` or `-FrameworkName` stops the script. Before, an empty `-AppName` opened the menu.
- In the menu, Enter alone cancels. Before, it selected everything. Type `A` for that.
- `-Force` now skips every prompt, so unattended runs work. Add `-Confirm` to be asked for each object.
- The menu option for empty console folders works.
- All piped names are used, not only the last one.

### Client scripts and README

- `Remove-StoreApp.ps1` clears the license record even when the app is already gone, and `Remove-AppInstaller.ps1` clears it too.
- README: exit code `11` for a newer copy without a license record, where `-All` looks, and how to name a distribution point.
- The tests now also cover several releases in one run, native applications, distribution and the client removal scripts.

## v1.0.4

- `Remove-MECMStoreApp.ps1 -AppName` and `-FrameworkName` now select exact names. Before, they also selected everything that contained the name, such as a renamed copy "Old - Microsoft.Paint" for `Microsoft.Paint`. To select by pattern, use `*` or `?`. If nothing matches, the script lists similar names without selecting them.
- The interactive menu also selects exact names. Before, it split typed names at spaces, so a group name could select many other items. Separate names with commas.
- Removing an application no longer fails with "Cannot convert 'System.String[]'". Before, the script stopped at the first application, after it had already removed the groups.

## v1.0.3

- Frameworks and licensed apps are now installed by `Install-StoreApp.ps1` instead of a one-line command. It checks the package and its requirements first, writes a log to `C:\Windows\Logs\StoreAppsOffline`, and returns clear exit codes.
- If Windows already has a newer framework and refuses the older one, that now counts as installed. Before, the application group stopped there.
- Installs may take longer: 60 minutes for apps and 30 for frameworks, instead of 15.
- `Publish-MECMStoreApp.ps1` removes the "downloaded from the internet" mark from the staged copies after checking their hashes.
- `Publish-MECMStoreApp.ps1` checks every release in MECM before it changes anything, and reports all problems together. It also finds a group name that MECM still reserves for a renamed group.
- `Download-StoreApp.ps1` prints the full manifest SHA-256. The table cut it off in a narrow window.
- `Remove-MECMStoreApp.ps1 -RemoveStagedContent` knows the new content folders, `v.<version>.script`.
- Applications from v1.0.2 stay as they are until you run the publisher with `-UpdateExisting`.
- README: client setting for unsigned detection scripts, logs and exit codes.

## v1.0.2

- `Publish-MECMStoreApp.ps1`: a licensed app now counts as installed only if the install supplied its license. Before, a copy installed without the license was detected as Installed, so MECM never added the license. The install writes a record under `HKLM:\SOFTWARE\StoreAppsOffline\<PackageName>`, and detection checks it. The record shows that a license was supplied, not that it is valid.
- Existing applications keep their old detection until you run the publisher again with `-UpdateExisting`. Clients that already have the app then need the install to run once more to write the record.
- `Publish-MECMStoreApp.ps1`: copying to the content share retries when a file is briefly held open, and a cleanup problem no longer hides the original error.
- `Publish-MECMStoreApp.ps1 -DistributeContent` no longer ends with an error about `ApplicationGroupName`. It distributes each application; the group has no content of its own.
- `Publish-MECMStoreApp.ps1`: apps whose EXE has no icon, such as Microsoft Journal, now get the logo from their package instead of Windows' generic program icon.
- `Publish-MECMStoreApp.ps1`: if a run stops after creating an application but before adding its deployment type, running it again finishes that application.
- `Remove-StoreApp.ps1` clears the record when it removes the app.

## v1.0.1

- `Download-StoreApp.ps1`: apps that ship only a Universal package, such as Microsoft Journal, no longer fail with `0x8A150082` ("No applicable Microsoft Store package found"). The script no longer filters by platform. If an app has several platform packages, it keeps the desktop one, or else the Universal one.
- README: the standalone Journal command no longer uses `--platform Windows.Desktop`, which excluded Journal.

## v1.0

The connected download now uses WinGet (`winget download` from the msstore source). It needs WinGet 1.8+ and a Microsoft Entra account with the Global Administrator, User Administrator or License Administrator role.

### Download-StoreApp.ps1

- Name searches show numbered Store matches ("Pick a number").
- WinGet's agreement prompt shows before you answer.
- Default output is `C:\StoreDownloads\<ProductID>-<arch>\<version>`. Temporary folders are short, and a long `-OutDir` stops early with a clear message. Long paths failed with `0x8A150008` when WinGet renamed downloaded files.
- Downloading an app that is already present verifies and keeps the existing release instead of failing on the new license's hash. Use `-Force` to replace it.
- The offline license is requested by default. `-WithLicense` still works; `-SkipLicense` downloads packages only.

### Publishing

- The connected computer uses WinGet for packages, dependencies and the requested offline license. No anonymous fallback or automatic acceptance of agreements.
- Keep the shared helper and manifest script with the toolkit. The publisher requires the download receipt, separately trusted manifest hash and an existing dedicated source directory.
- Read declared package dependencies, verify group order, block ambiguous applications and downgrades, and require explicit conversion of native deployment types.
- Retain previous downloads on failure and check file hashes during staging. No share creation or permission changes.
- Block bulk file removal and propagate inventory, verification and distribution errors.

### Offline Store licenses

- `Download-StoreApp.ps1` saves the app's offline Store license
  (`<ProductId>_License.xml`) with `winget download -s msstore`.
- `Publish-MECMStoreApp.ps1`: when a `*_License.xml` is in the package folder, the
  main app gets the script deployment type (`Add-AppxProvisionedPackage
  -LicensePath`, "this version or newer" detection) instead of the native AppX
  type, and the license is staged to the content share. Rerunning on an existing
  app at the same version converts it. With no license the run warns, and the
  summary has a `StoreLicense` column.
- Fixes Microsoft Journal failing to launch offline with `0x803FB017`. Tested on a
  disconnected Windows 11 client through MECM. Devices that already have the
  unlicensed copy still detect it as installed: remove it there first.
- Only the primary app gets the license; the summary shows `NOT APPLIED` when a
  license was found but the app kept its old deployment type (version mismatch
  without `-UpdateExisting`).

### Fixes

- `-DistributeContent` no longer errors when content is already on the
  distribution point. Applications whose deployment type changed in the run get
  `Update-CMDistributionPoint` instead.
