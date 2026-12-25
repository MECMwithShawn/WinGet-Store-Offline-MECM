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

Windows checks for a license when a Store app opens, even if the app is free. An app can opt out by declaring the restricted capability `appLicensing` in its `AppxManifest.xml`.

| App | Declares `appLicensing` | Offline with no license on the PC *(lab)* |
|---|---|---|
| Windows Terminal, PowerShell | Yes | Opens |
| Microsoft Journal, Company Portal, Paint | No | Doesn't open |

- **Declared:** the Store log says "Skipping license manager because app has capability". A Terminal developer wrote that they added it to ["expressly prevent licensing checks"](https://github.com/microsoft/terminal/issues/19774#issuecomment-3791392443). It is not a guarantee: in January 2026, [Terminal still failed to open](https://github.com/microsoft/terminal/issues/19764) for some users.
- **Not declared:** get the license. We found no Microsoft page that promises this rule. It matched all five apps we tested.

**A quick test can fool you.** Windows ships its own license for some built-in apps. Paint opens without your license file on a normal Windows 11 PC, because Windows already has one. With that license removed, Paint stopped opening *(lab)*. A PC that once had a license for an app can also keep it after you uninstall the app.

So download the license with every app. If you use `-SkipLicense`, `Download-StoreApp.ps1` reads the manifest and warns when the app doesn't declare `appLicensing`. `Publish-MECMStoreApp.ps1` gives the same warning.

## Which account you need

Every Store download with WinGet needs a Microsoft Entra sign-in. The admin role is only needed for the license file: a test user without any role could download Journal with `--skip-license` *(lab)*.

| | Entra account | License Administrator, User Administrator or Global Administrator role |
|---|---|---|
| App and license | Yes | Yes |
| App only (`-SkipLicense`), for apps that declare `appLicensing` | Yes | No |

## App list

Read from the manifests of the versions installed on a Windows 11 PC on December 24, 2026. A later version can change this, so go by what the script says about your download.

**Declare `appLicensing`:** Windows Terminal 1.25, PowerShell 7.7, Notepad, Calculator, Snipping Tool, Camera, Clock, Sound Recorder, Xbox, App Installer, Microsoft Store.

**Don't declare it, so get the license:** Microsoft Journal, Paint, Company Portal, Photos, Media Player, Sticky Notes, Microsoft To Do, Clipchamp, Phone Link, Power Automate, Solitaire, Weather, News, Get Help, Feedback Hub, and the HEIF, HEVC, AV1, VP9, WebP and Raw extensions.

We tested Terminal, PowerShell, Journal, Paint and Company Portal without a license; only the first two opened. The others are sorted by their manifest only (Company Portal's comes from the Store catalog). The list doesn't say whether WinGet may download an app; some publishers don't allow it.

## Common questions

**Who can download it?** An Entra account with the License Administrator, User Administrator or Global Administrator role. License Administrator has the fewest rights. A personal Microsoft account doesn't work: [WinGet needs Entra](https://learn.microsoft.com/en-us/windows/package-manager/winget/download).

**Does each PC need its own file?** No. The file names no PC, and it has no lease or device ID in it.

**Does a new app version need a new file?** The license names the product, not a version. This toolkit requests a license with each release anyway, so that each release folder is complete.

**Does it expire on the PC?** Journal still opened offline with the PC's clock set one and five years ahead *(lab)*. `LeaseRequired` is `False`, and there is no end date in the file.

**May I use a trial or test tenant?** Not for production. Windows doesn't check who owns the PC, so it would work, but working isn't the same as being allowed. Microsoft's [trial agreement](https://www.microsoft.com/en-us/microsoft-365/legal/docid20) says trial licenses can't be transferred, and that licensed software must be deleted when a trial ends without a purchase. Check the terms of your own subscription.

**May I use it for another organization's PCs?** Have that organization download its own. The file carries your tenant ID.
