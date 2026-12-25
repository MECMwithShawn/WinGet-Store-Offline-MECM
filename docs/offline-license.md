# The offline license file

`winget download` saves this file next to the app as `<ProductID>_License.xml`. Some apps, Microsoft Journal for example, install without it but won't open on a PC that is offline.

Findings marked *lab* come from licenses downloaded in December 2026 and tested on Windows 11 Enterprise.

## What is inside

| Field | What it holds |
|---|---|
| `ProductID`, `PFM` | The Store product ID and the package family name |
| `RequestorID` | The **Microsoft Entra tenant ID** of the account that downloaded it *(lab: matched the tenant ID)* |
| `LicenseID`, `ContentID` | The same in every download of that app by the same tenant *(lab)* |
| `LicenseInstanceID` | New for each download *(lab)* |
| `LicenseUsage`, `LicenseCategory`, `Binding_Type` | `Offline`, `Enterprise`, `Machine` |
| `IssuedDate`, `LastUpdateDate`, `BeginDate` | When it was issued. There is no end date |
| `SPLicenseBlock`, `Signature` | The signed license data. Don't edit the file |

It holds no user name, email address or PC name in readable form. It does identify your organization, so don't post it, and keep it out of source control.

## Which apps need it

Windows checks for a license when a Store app opens, even if the app is free. An app can opt out with the restricted capability `appLicensing` in its `AppxManifest.xml`. Microsoft's description: it ["allows apps to run without the need of a license"](https://learn.microsoft.com/en-us/windows/apps/package-and-deploy/app-capability-declarations#restricted-capabilities). The same page says that an app that declares it can't be submitted to the Store. We have only seen it in Microsoft's own apps.

**The test.** On two offline Windows 11 PCs we removed every Store app license, also the ones Windows ships, and opened the apps *(lab, December 25, 2026)*. PC 1 had the older app versions from the Windows 11 24H2 media, plus current versions of Journal, Paint, Terminal and PowerShell. PC 2 had current versions.

| | PC 1, mostly older versions | PC 2, current versions |
|---|---|---|
| Declares `appLicensing` | 2 of 2 opened | 10 of 10 opened |
| Doesn't declare it | 21 of 23 refused | 13 of 14 refused |

**Opened without a license:** Windows Terminal 1.25.3551, PowerShell 7.7.1, Notepad 11.2609, Calculator 11.2607, Snipping Tool 11.2610, Camera 2026.2610, Clock 1.1.197, Sound Recorder 1.1.136, Xbox 2701.1001, Microsoft Store 22611.1401.

**Refused without a license:** Microsoft Journal, Paint, Company Portal, Clipchamp, Media Player, Microsoft To Do, Phone Link, Photos, Power Automate, Solitaire, Sticky Notes, Weather, News, Get Help, Game Bar and Windows Security. Company Portal was tested separately. Journal was tested on PC 1 only, and Photos only in an older version.

**It depends on the version.** Calculator, Camera, Clock, Sound Recorder and Xbox refused in the older version and opened in the current one, because the newer packages declare `appLicensing`. So go by the package you downloaded, not by the app's name.

**Exceptions.** Feedback Hub opened in both versions and the older Microsoft Store opened too, although they don't declare it. We don't know why. And declaring it is not a guarantee: in January 2026, [Terminal failed to open](https://github.com/microsoft/terminal/issues/19764) for some users.

**A quick test can fool you.** Windows ships its own license for its built-in apps. Paint opens without your license file on a normal Windows 11 PC, because Windows already has one. With that license removed, Paint stopped opening *(lab)*. A PC that once had a license for an app can also keep it after you uninstall the app.

So download the license with every app. If you use `-SkipLicense`, `Download-StoreApp.ps1` reads the manifest and warns when the app doesn't declare `appLicensing`. `Publish-MECMStoreApp.ps1` gives the same warning.

To see what Windows decided on a PC, open the event log `Microsoft-Windows-Store/Operational` and look for event 8001:

| Text in the event | Meaning |
|---|---|
| "Invoking license manager because app not licensed" | No license on this PC |
| "Skipping license manager because app has capability" | The app declares `appLicensing`, so it opens anyway |

## Which account you need

The sign-in and the license are two separate things. Microsoft's download service asks for the sign-in, Windows checks the license when the app opens. That is why you also have to sign in for an app that needs no license.

[Microsoft's page](https://learn.microsoft.com/en-us/windows/package-manager/winget/download) requires Microsoft Entra ID for the package and for the license file. It doesn't give a reason. It asks for an admin role to "generate and retrieve" the license file, and says that `--skip-license` removes that requirement.

| Download | Entra account | License Administrator, User Administrator or Global Administrator role |
|---|---|---|
| App and license | Yes | Yes |
| App only (`-SkipLicense`) | Yes | No *(lab: a user without any role downloaded Journal)* |

## Without an account

Some apps are also in WinGet's own `winget` source. A download from there needs no sign-in *(lab: done as the local SYSTEM account, on a PC that is not joined to anything)*. We compared 48 Store packages with the `winget` source of December 21, 2026. **Three were in it as the same package: Windows Terminal, PowerShell and App Installer.** Notepad, Calculator, Snipping Tool, Paint, Journal and the others were not.

WinGet's files need some work before Windows installs them offline. For Terminal:

```powershell
$dir = 'C:\Temp\Terminal'
winget download --id Microsoft.WindowsTerminal --exact --source winget --architecture x64 --download-directory $dir
Get-Item "$dir\*.msix" | Rename-Item -NewName 'Microsoft.WindowsTerminal.msixbundle'
Expand-Archive -Path "$dir\Dependencies\*.zip" -DestinationPath "$dir\xaml"
Copy-Item "$dir\xaml\tools\AppX\x64\Release\Microsoft.UI.Xaml.2.8.appx" $dir
Get-AuthenticodeSignature "$dir\Microsoft.WindowsTerminal.msixbundle", "$dir\Microsoft.UI.Xaml.2.8.appx"
```

- **Rename it.** WinGet saves these bundles as `.msix`. With that name Windows reports the signature as `UnknownError`; as `.msixbundle` it is `Valid`.
- **The framework comes in a ZIP.** Take the x64 `.appx` out of it.

Copy both files to the same folder on the offline PC, and run this as administrator:

```powershell
Add-AppxProvisionedPackage -Online -PackagePath C:\Temp\Terminal\Microsoft.WindowsTerminal.msixbundle -DependencyPackagePath C:\Temp\Terminal\Microsoft.UI.Xaml.2.8.appx -SkipLicense -Regions all
```

PowerShell (`--id Microsoft.PowerShell`) works the same way, without a framework. Both installed and opened for a new user, offline and with no license on the PC *(lab, Terminal 1.25.3551.0 and PowerShell 7.7.1.0)*. App Installer (`--id Microsoft.AppInstaller`) also downloads without an account, but we didn't install that copy. Its frameworks come as two ZIP files and an EXE.

`Publish-MECMStoreApp.ps1` only takes folders made by `Download-StoreApp.ps1`, so these files are not for the toolkit.

## Common questions

**Who can download the license?** An Entra account with the License Administrator, User Administrator or Global Administrator role. License Administrator has the fewest rights. A personal Microsoft account doesn't work: [WinGet needs Entra](https://learn.microsoft.com/en-us/windows/package-manager/winget/download).

**Does each PC need its own file?** No. The file names no PC, and it has no lease or device ID in it.

**Does a new app version need a new file?** The license names the product, not a version. This toolkit requests a license with each release anyway, so that each release folder is complete.

**Does it expire on the PC?** Journal still opened offline with the PC's clock set one and five years ahead *(lab)*. `LeaseRequired` is `False`, and there is no end date in the file.

**May I use a trial or test tenant?** Not for production. Windows doesn't check who owns the PC, so it would work, but working isn't the same as being allowed. Microsoft's [trial agreement](https://www.microsoft.com/en-us/microsoft-365/legal/docid20) says trial licenses can't be transferred, and that licensed software must be deleted when a trial ends without a purchase. Check the terms of your own subscription.

**May I use it for another organization's PCs?** Have that organization download its own. The file carries your tenant ID.
