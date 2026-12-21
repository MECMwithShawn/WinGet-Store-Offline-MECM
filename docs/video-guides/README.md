# MECM with Shawn video companions

Notes for the two-part YouTube series on the official WinGet method:

| Video | Covers |
|---|---|
| Part 1: Download Microsoft Store Apps for Offline Deployment | `Download-StoreApp.ps1` on a connected PC, with the offline license |
| Part 2: Deploy Microsoft Store Apps with Offline Licenses Using MECM/SCCM | `Publish-MECMStoreApp.ps1` and a disconnected client |

Guides and commands for each part are added when the video is published.

[PackageManifest.ps1](PackageManifest.ps1) writes and checks `manifest-sha256.csv`. The download and publish scripts run it automatically, so keep it in this directory with the rest of the toolkit.

The guides for the earlier FE3 videos are in [Windows-Store-Offline-Environments](https://github.com/MECMwithShawn/Windows-Store-Offline-Environments/tree/master/docs/video-guides).
