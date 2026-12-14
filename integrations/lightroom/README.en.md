# Preview Generator for Lightroom Classic

[Polski](README.md) · **English** · Preview build 0.1.2 for Windows x64 and Lightroom Classic 15

Preview Generator creates WebP previews of a complete folder. It records the current selection and star ratings separately. Files stay on the drive you choose. You can work offline without a website account.

## Add the plug-in without an installer

1. Keep the complete, prebuilt `PreviewGenerator.lrplugin` folder in a permanent location. It should include both `Info.lua` and `bin\PreviewGeneratorWorker.exe`. The Lua source folder alone does not include the generator.
2. In Lightroom Classic choose **File → Plug-in Manager → Add**. Select the **entire folder** named `PreviewGenerator.lrplugin`. Leave it in place so Lightroom can continue to load it. A download link is only for obtaining the files.
3. Go to **Library → Plug-in Extras → Preview Generator – Generate previews**.

Use one installation method. When updating a manually added plug-in, keep the same plug-in path.

## Install with the EXE

1. Close Lightroom Classic and wait for any active generation to finish.
2. Run `PreviewGenerator-Setup-0.1.2-x64.exe`. The installer includes the plug-in, generator and codecs. This preview build is unsigned. If Windows blocks it, leave your security settings in place.
3. Open Lightroom Classic and go to **Library → Plug-in Extras → Preview Generator – Generate previews**.

Setup installs the plug-in for the current user at `%APPDATA%\Adobe\Lightroom\Modules\PreviewGenerator.lrplugin`. If the menu is missing, open **File → Plug-in Manager** and check whether Preview Generator is enabled. If it is missing, click **Add** and select the entire `PreviewGenerator.lrplugin` folder. [Adobe instructions](https://helpx.adobe.com/lightroom-classic/desktop/export-photos/export-presets-settings-plug-ins.html)

## First session

Start with copies of a few photos. This build has been tested with a real installer and generator and a simulated catalog. Testing inside Lightroom Classic is still pending.

1. In Library, select the keepers from **one folder**. Select originals and leave out virtual copies. After AI culling, select exactly the photos you kept. Preview Generator records the current selection. It cannot infer how you chose the photos.
2. Open **Preview Generator – Generate previews**. Check the original count, selection, rated photos and destination.
3. Choose **Generate WebP previews**. By default the first run creates a hidden `.previews-local` folder alongside the originals. Use **Change save location** to pick another parent folder, such as a local destination for photos on a NAS. Use a separate location per session. Choose the same parent folder on future runs.
4. Click **Run**, then **Open folder**. Keep the WebP files, manifest and `lightroom-selection.json` together. For older sessions, the plug-in recognizes the existing `.kadrproof-previews` layout with images in `webp`.

For example, if the folder contains 3,000 supported originals and you select 1,000 in Lightroom, a successful run creates 3,000 previews with 1,000 entries marked as selected. Preview Generator reads RAW and JPEG files directly from the folder, including originals outside the catalog. It skips subfolders. New sets use quality 80 and a maximum long edge of 1,600 px. Existing sets keep their original quality. Previews are for choosing frames and do not include Lightroom Develop edits.

## Change ratings or selection

| Goal | Command |
| --- | --- |
| Add files or retry a failed run | **Generate WebP previews** reuses valid previews and keeps the saved selection for unchanged originals. |
| Update star ratings | **Refresh Lightroom ratings** verifies the set and updates metadata without re-encoding images. |
| Save a different selection | Select the complete new set, choose **Replace saved selection** and confirm. Preview Generator also checks previews and creates missing ones. |

In the index, `selected` records membership in the saved selection. A `rating` of 1–5 indicates stars, zero means unrated, and `null` means no rating information was available. A five-star photo can be outside the selection. The plug-in warns when it cannot read the rest of the folder's catalog ratings. Originals and XMP sidecars are left untouched.

**Before sharing** check which photos the gallery will display. The selection is local in this build. The JSON file alone does not hide any images from clients. Preview Generator does not create website sessions or upload photos.

## Troubleshooting

- If decoding fails, copy the file names from the result window. Check access to originals, free space and the NAS connection. Fix the issue and run generation again. An incomplete run does not publish a new selection.
- If a set is damaged or belongs to another session, select a new, empty parent folder. Keep the old files.
- When reporting a problem, include the error code and incident ID. If available, use **Show report** to locate the diagnostic file. Check its contents before sharing.

## Upgrading from 0.1.1

If you see LR_UPDATE_CLIENT, [download 0.1.2](https://github.com/olywas/lightroom-preview-generator/releases/download/v0.1.2/PreviewGenerator-Setup-0.1.2-x64.exe) manually. Close any previous installer. Check the current location in Plug-in Manager, finish generating previews and close Lightroom Classic.

Choose **the same folder** ending in `PreviewGenerator.lrplugin` in the installer. A different location can create a second copy of a manually added plug-in. If the installer reports an active process, wait for it to close and click **Retry**. **Cancel** exits setup. Reopen Lightroom and check the version in Plug-in Manager.

## Future updates

Choose **Check for updates**. Daily checks while using the plug-in are optional. The public 0.1.2 build checks for updates without running PowerShell scripts. Confirm to download the installer verified against a signed manifest. Close Lightroom and run the downloaded EXE manually. Local source builds default to offline mode. [Publisher configuration](updates/README.en.md)

## Removal and recovery

- **Installed via EXE from version 0.1.2**. Close Lightroom, then choose **Preview Generator → Uninstall** in Windows Installed apps. Modified files, personal files and older backups stay on disk.
- **Manually added folder**. Remove the entry in Plug-in Manager and move the folder outside Modules after closing Lightroom. Adding a folder manually creates no Windows uninstall entry.
- **Restoring 0.1.1**. Verify that the previous `PreviewGenerator-….previous` backup is available next to the plug-in. Uninstall the current 0.1.2 through Windows to clear its registration first. Place a copy of the previous version in a separate empty directory as `PreviewGenerator.lrplugin` and add it manually. Preserve any remaining files.
