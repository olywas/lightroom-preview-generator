# Preview Generator for Lightroom Classic

[Polski](README.md) · **English** · Preview build 0.1.1 for Windows x64 and Lightroom Classic 15

Preview Generator creates WebP previews of a complete folder. It records the current selection and star ratings separately. Files stay on the drive you choose. You can work offline without a website account.

## Add the plug-in without an installer

1. Keep the complete, prebuilt `PreviewGenerator.lrplugin` folder in a permanent location. It should include both `Info.lua` and `bin\PreviewGeneratorWorker.exe`. The Lua source folder alone does not include the generator.
2. In Lightroom Classic choose **File → Plug-in Manager → Add**. Select the **entire folder** named `PreviewGenerator.lrplugin`. Leave it in place so Lightroom can continue to load it. A download link is only for obtaining the files.
3. Go to **Library → Plug-in Extras → Preview Generator – Generate previews**.

Use one installation method. When updating a manually added plug-in, keep the same plug-in path.

## Install with the EXE

1. Close Lightroom Classic and wait for any active generation to finish.
2. Run `PreviewGenerator-Setup-0.1.1-x64.exe`. The installer includes the plug-in, generator and codecs. This preview build is unsigned. If Windows blocks it, leave your security settings in place.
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

## Updates and recovery

Choose **Check for updates** in the distributed 0.1.1 build. Daily checks while using the plug-in are optional. Confirm the download to get the installer verified against a signed manifest. Close Lightroom Classic and run the downloaded EXE. For a manually added plug-in, choose its existing folder. Local source builds default to offline mode. If PowerShell policy blocks the check, use the publisher’s download link. [Publisher configuration](updates/README.en.md)

On reinstall, the previous version remains next to the active plug-in as `PreviewGenerator-….previous`. To restore it, close Lightroom, move the active plug-in folder outside Modules and rename the chosen backup to `PreviewGenerator.lrplugin`. To stop automatic loading, simply move the active plug-in folder outside Modules. Leave your photo folders untouched.
