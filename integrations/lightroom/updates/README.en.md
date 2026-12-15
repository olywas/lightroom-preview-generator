# Preview Generator updates for Lightroom Classic

[Polski](README.md)

## Shared setup window in 1.8.0

CMS and offline builds use the same Windows Forms interface. Distribute only the universal EXE from the release directory. A -Local- build embeds a machine-specific folder suggestion. Keep it private. An offline build does not use a feed. Legacy publishing configurations with a different provider retain their earlier installer.

- First installation verifies the embedded NSIS engine and calls it with /S /FRESH while the shared window displays its status. Exit 13 allows retry after rollback. Exit 14 requires a preset check after partial success. Exit 15 means that an existing preset was preserved.
- Manual upgrades verify the embedded payload. In-app upgrades check the CMS signature, pinned publisher and approved release. Both use the same backup and swap logic. Portable copies remain portable. Cancellation is disabled during replacement.
- For an interrupted manual swap, reopen the same installer. For an interrupted in-app update, run the recovery executable from the status folder. Recovery waits for Lightroom to exit. If the approved release changed, check for updates and confirm again.

Run TestSetupHost to validate destinations, versions, extraction, busy states and engine errors. TestSetupPackage accepts a finished EXE, an older staged plug-in directory, the new staged directory and optionally the expected suggested path. Run it in an isolated test folder while Lightroom is closed. It verifies cancellation, automatic resume after a short-lived test process exits, upgrade, backup integrity and repair on a copy. Run tests/setup.ps1 for the isolated NSIS scenarios.

## Native updater window in 1.7.0

The updater waits for a successful window handshake before downloading a package. TestAutomaticFlow runs two synthetic releases with a test transport and a simulated window. TestUpdateWindow exercises the form on a separate inactive desktop. TestPortableApply interrupts a swap and checks recovery. TestVisibleUpdate covers cancellation, progress and host repair. TestUpdate checks HTTP, CMS and version handling. The build script lists the required sources and references.

## Automatic channel since 1.6.0

1. Build on Windows with `-ChannelConfig`. Set `automaticPluginUpdate` to true, `deliveryMode` to `download`, an HTTPS `feedUrl` ending in `/latest.p7m`, trusted manifest pins and an empty installer signer list. This only enables the separately signed plug-in package. No downloaded EXE runs. The offline source template has no channel.
2. Use the exact staged folder printed by the build. Run `Native/TestAutomaticFlow.ps1 -PluginRoot <stage> -TestFolder <scratch>` in Windows PowerShell 5.1. Two synthetic releases must install in sequence. Check setup and uninstall in isolation.
3. Run `Publisher/New-PortableUpdate.ps1 -PluginRoot <stage> -InstallerPath <setup> -ManifestSigner <cert> -OutputDirectory <out>`. Pass its `Bundle` to `Publisher/New-ReleaseManifest.ps1` with `-PortableBundle`, `-DownloadOnly` and the same certificate. The signed manifest binds the version, lengths and SHA-256 digests of both artifacts.
4. Publish the EXE and `PreviewGenerator-Update-<version>.p7m` first. Verify both downloads anonymously at the configured origin. Publish `latest.p7m` last. A Git tag alone does not update the channel. Never publish a personalized transition executable. It embeds a local path. Keep the previous version and never reuse a released number.

## Legacy download channel

For `deliveryMode=download` with an empty `installerSignerSha256` list, the build packages `Release.json` and `PreviewGeneratorUpdate.exe` under `bin/updates`. The [Windows client](Native/PreviewGeneratorUpdate.cs) runs on .NET Framework 4.8 x64. It verifies the signed manifest and checks the installer downloaded after confirmation. The user closes Lightroom Classic and runs the installer manually. Checking and downloading updates requires no PowerShell scripts.

## Alternative script client

Install the three files from [Client](Client) under `bin/updates`. With an empty channel and empty certificate pin lists in `Release.json`, both commands return `UNCONFIGURED` offline and create no update directory.

## Worker integration

Run Windows PowerShell 5.1 x64 by its absolute system path and use the absolute path to the installed script. Honor the device's script execution policy.

```powershell
& "$env:WINDIR/System32/WindowsPowerShell/v1.0/powershell.exe" -NoLogo -NoProfile -NonInteractive -File "$updateScript" -Mode check -Lang en
& "$env:WINDIR/System32/WindowsPowerShell/v1.0/powershell.exe" -NoLogo -NoProfile -NonInteractive -File "$updateScript" -Mode install -Lang en -Release "$approvedRelease"
```

Read `status`, `code` and `message` from the UTF-8 JSON line. On `UPDATE`, hold the 64-character `release` from that response and pass it to the installation command after the user confirms. The response also includes the signed `version` and adds the publisher's translated release changes to `message` when available. Installation verifies the manifest again and refuses a changed release with instructions to check again. `ERROR` responses include an `id` and place it with the error code in the copyable message. The worker handles failures to invoke PowerShell and time limits for the overall operation.

`OK` with `LR_UPDATE_INSTALLER_STARTED` confirms that the interactive wizard started. `OK` with `LR_UPDATE_DOWNLOADED` confirms that the verified installer was saved and returns its absolute folder in `output`. The user closes Lightroom Classic and starts the installer from that folder. The install command can also return `CURRENT` or `UNCONFIGURED` if the version was installed in the meantime or the channel was disabled. Allow for PowerShell startup and Windows signature verification in addition to the download budgets of 12 seconds for the manifest and 120 seconds for the installer. Individual reads are limited to 5 seconds after connecting over HTTPS or receiving the first GitHub CLI bytes.

When opening the wizard automatically, the client uses the update script's location to find the active plug-in folder. It checks the existing `PreviewGenerator.lrplugin` directory, the exact `PreviewGenerator.owner` marker, and the full path for reparse points. It passes the verified path in the final, unquoted `/D=` argument, including paths that contain spaces. A failed path check ends installation with `LR_UPDATE_INSTALL_LOCATION`. [NSIS installer options](https://nsis.sourceforge.io/Docs/Chapter3.html#3.2.1).

## Publisher workflow

1. Set the target build's `installedVersion` in the release copy of `Client/Release.json`. Choose a fixed HTTPS `feedUrl` ending in `/latest.p7m` or a `githubRepository` in `owner/repo` form, for example `olywas/lightroom-preview-generator`. Leave the other field absent or null. Add one to four approved lowercase SHA-256 DER certificate pins to each of `manifestSignerSha256` and `installerSignerSha256`. For an offline build leave both channel fields absent or null and both lists empty.
2. Build the Windows x64 package as `PreviewGenerator-Setup-0.1.1-x64.exe` for version 0.1.1. The NSIS resources must set `ProductName = Preview Generator`, `ProductVersion = 0.1.1` and fixed file version `0.1.1.0`. Bump the version for changed installer bytes.
3. Sign the finished EXE with an embedded Authenticode SHA-256 signature and timestamp. Verify it with `signtool verify /pa /v <installer.exe>`. [Microsoft SignTool](https://learn.microsoft.com/en-us/windows/win32/seccrypto/signtool).
4. Run [New-ReleaseManifest.ps1](Publisher/New-ReleaseManifest.ps1) in Windows PowerShell 5.1 with the EXE, its signer pin, the manifest signing certificate with a publisher-accessible private key, and an existing output directory. See the [publisher command](README.md#przygotowanie-podpisanego-wydania). The generator verifies the signed EXE and package metadata, signs and verifies a fresh `latest.p7m`, and returns both pins and the release fingerprint. Supply both `-ChangesPl` and `-ChangesEn` to include signed release changes. Each language takes one line of up to 500 characters.
5. On the HTTPS channel, upload the EXE first, then replace `latest.p7m` in the same directory. For GitHub Releases, attach both files to one release and publish it as the latest stable release. Keep a valid manifest available. A renewed manifest may reference the same version and identical EXE bytes.
6. Verify check, confirmation, closing Lightroom Classic, actual update and plug-in restart on clean Windows before enabling the channel. To rotate signing certificates, distribute a client containing the current and next fingerprints in advance.

## HTTPS channel with manual installation

In the release copy of `Release.json`, use `deliveryMode: download`, a direct HTTPS `feedUrl` ending in `/latest.p7m`, and a trusted CMS certificate pin in `manifestSignerSha256`. You may leave `installerSignerSha256` empty or omit it. If you provide Authenticode pins, the client also requires a valid EXE signature. Windows accesses the channel without signing in. Anyone with the link can access a secret Gist, so use it only for distribution files. [Sharing Gists](https://docs.github.com/en/get-started/writing-on-github/editing-and-sharing-content-with-gists/creating-gists).

Generate a CMS manifest with the signed `deliveryMode: download` policy by passing `-DownloadOnly`. Use `-ValidDays` for up to 180 days within the certificate validity period. The generator verifies the PE format, product, version, file size, and hash. Serve the exact bytes for both files at stable URLs in the same directory. The HTTPS channel expects direct responses without redirects.

```powershell
.\Publisher\New-ReleaseManifest.ps1 -Version '0.1.1' `
    -InstallerPath $installer -ManifestCertificate $manifestCert `
    -OutputDirectory $releaseDirectory -DownloadOnly -ValidDays 180
```

After confirmation, the client rechecks the CMS and downloads the installer to `%LOCALAPPDATA%\PreviewGeneratorUpdates\downloads`. The file receives its EXE name after verification of the hash, version, and file type and after Windows Mark of the Web (`ZoneId=3`) has been applied. The user starts the EXE manually. [The `Zone.Identifier` stream in Windows PowerShell](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.management/set-content?view=powershell-5.1#-stream).

## Access to private GitHub Releases

Install the official x64 GitHub CLI to the standard `Program Files\GitHub CLI\gh.exe` location. Windows must recognize the file's GitHub signature. Run `gh auth login --hostname github.com` from the same Windows account that runs Lightroom Classic, using a GitHub account with repository access. Use the default GitHub CLI configuration. [GitHub CLI](https://cli.github.com/), [Authentication](https://cli.github.com/manual/gh_auth_login).

The client requests only the expected asset names from the latest stable `github.com` release with `gh release download`. GitHub CLI handles authentication and delivery. The client passes the repository and asset name and verifies the downloaded byte stream. GitHub CLI keeps the account credentials. GitHub may provide the CLI with a temporary delivery URL. [GitHub CLI release downloads](https://cli.github.com/manual/gh_release_download), [GitHub Releases asset delivery](https://docs.github.com/en/rest/releases/assets#get-a-release-asset).

## Verification and local files

The `feedUrl` channel uses a fixed TLS 1.2 origin with no redirects, credentials, proxy, or query parameters. Manifest size is limited to 64 KiB and installers to 160 MiB. The validity limit is 31 days for standard manifests and 180 days for download-only manifests. Before opening the wizard automatically, the client requires a matching manifest fingerprint, exact file name and length, matching full SHA-256 digest, a Windows-valid embedded Authenticode signature with a pinned signer, and matching product and version resources.

The client remembers the highest verified version and its package digest under `%LOCALAPPDATA%\PreviewGeneratorUpdates`. A file lock serializes update operations. The staged installer remains there after launch and a later update operation removes managed files that Windows allows it to delete.

The [offline test](README.md#test-offline) generates synthetic CMS signatures in PowerShell 7 and exercises the client and publisher on Windows PowerShell 5.1. It covers install paths, signed manifests and validity, manual download verification and Mark of the Web, and binary streaming through an offline GitHub CLI substitute. Verify actual certificates, network channels, and the wizard in a release test.
