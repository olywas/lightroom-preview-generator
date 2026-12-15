# Preview Generator for Lightroom Classic

[Polski](README.md) · **English** · 1.8.5 for Windows x64 and Lightroom Classic 15

Preview Generator creates WebP previews of exported photos or a complete folder. It records the current selection and star ratings separately. Files stay on the drive you choose. You can work offline without a website account.

[Download version 1.8.5 for Windows x64](https://github.com/olywas/lightroom-preview-generator/releases/tag/v1.8.5)

## Shared setup window in 1.8.5

Run **PreviewGenerator-Setup-1.8.5-x64.exe** from the release page to install, upgrade or repair the plug-in. It supports a direct upgrade from the original HayFoto 0.1.0 and Preview Generator 0.1.1 and 0.1.2 releases, even when their built-in updater fails.

On first use, the export destination defaults to **At source, no copies**. Check this setting if Lightroom restores an older choice. The bundled **Oryginały RAW + WebP** preset explicitly requests copies.

1. Start the 1.8.5 installer. Check the detected folder and version. If you added the plug-in manually, choose the same folder shown in **File → Plug-in Manager**. A new destination creates a separate installation.
2. Choose **Update**. The same version offers **Repair**. A new installation offers **Install**. For later signed updates, choose **Library → Plug-in Extras → Preview Generator – Check for updates → Update**. The window downloads and verifies the package after that one confirmation.
3. When prompted, save your work, allow preview generation to finish and close Lightroom Classic. Leave the installer open. It resumes automatically. You can cancel before files are replaced. Once it confirms success, reopen Lightroom Classic and check the version in Plug-in Manager.

If a swap is interrupted, run the same installer again. For an interrupted in-app update, you can also use the recovery program described below. Keep the backup beside the plug-in and the code and incident ID from the window. If the release has changed, check for updates again. This test installer has no Authenticode signature. Automatic updates use CMS-signed packages.

## Previews alongside originals

In Export, choose **Preview Generator → At source, no copies**. The generator processes every supported photo in one folder, including those outside the Lightroom catalog. Originals remain unchanged. Leave **WebP folder** at `.previews-local` or choose a name such as `.previews-local-studio`. Changing the name creates a separate set.

### Checking counts after Assisted Culling

**Photos on disk** counts supported RAW and JPEG files directly in the folder. **Details** breaks down files, folders, XMP and other extensions. Windows may hide some items. **In Lightroom** counts original photos matched to that folder. **Starred** counts matched photos rated from one to five stars. The current export selection and the Lightroom reject flag have separate counts.

**AI selection → Auto from catalog** is the default. When the folder scan is complete and Lightroom contains only some of its supported photos, the plug-in marks every matching original in the catalog as an AI pick, including unrated photos and photos outside the current selection. Each remaining photo gets `ai: false`. Lightroom's reject flag remains a separate field. If Lightroom contains all supported originals in the folder, the plug-in keeps previous AI marks for unchanged originals. The older **Not specified** setting now opens as **Auto from catalog**.

If you imported only some photos for a reason other than AI culling, choose **Keep existing marks** to turn off automatic marking. Choose **Only AI picks imported** to explicitly treat the photos cataloged from this folder as keepers, or **Flags set by AI culling** if the Lightroom pick and reject flags record the culling decisions. With **Keep existing marks**, the AI counter can display a dash while the index retains earlier marks for unchanged originals.

For example, a folder has 998 supported photos and the catalog contains 707 keepers from culling. Of these, 334 have stars and one is currently selected for export. With those counts, **Auto from catalog** marks 707 as AI picks and the at-source export prepares 998 WebP previews.

On network storage, let copying finish and click **Refresh** to recalculate the counts. If you see `LR_EXPORT_FOLDER_PATH_MISMATCH`, make sure Lightroom and the original files use the same drive letter or the same network path. After changing only ratings, click **Export** with the same WebP folder. The plug-in updates the JSON and reuses the existing previews. Choose **Keep existing marks** if you also want to retain the previous AI classification.

In the index, `files.<original>.preview` points to the physical WebP file. `display_names.<original>` is a label, such as `IMG_0001.CR3__AI__3gw.webp`. Labels use `AI`, `POZA_AI` (outside the AI picks) or `AI_NIEZNANE` (unknown) and can also reflect the reject flag and rating. Changing stars updates the JSON label while the existing file keeps its physical name.

## Add the plug-in without an installer

1. Keep the complete, prebuilt `PreviewGenerator.lrplugin` folder in a permanent location. It should include both `Info.lua` and `bin\PreviewGeneratorWorker.exe`. The Lua source folder alone does not include the generator.
2. In Lightroom Classic choose **File → Plug-in Manager → Add**. Select the **entire folder** named `PreviewGenerator.lrplugin`. Leave it in place so Lightroom can continue to load it. A download link is only for obtaining the files.
3. For the sidebar preset, close Lightroom and copy `ExportPresets\Oryginały RAW + WebP.lrtemplate` from the plug-in into `%APPDATA%\Adobe\Lightroom\Export Presets\Preview Generator`. Keep any existing preset. You can also choose the export destination directly.

Use one installation method. When updating a manually added plug-in, keep the same plug-in path.

## Install with the EXE

1. Close Lightroom Classic and wait for any active generation to finish.
2. Run `PreviewGenerator-Setup-1.8.5-x64.exe`. The installer includes the plug-in, generator and codecs. This preview build is unsigned. If Windows blocks it, leave your security settings in place.
3. Open **File → Export**. Setup installs the preset in your Windows profile.

Setup installs the plug-in for the current user at `%APPDATA%\Adobe\Lightroom\Modules\PreviewGenerator.lrplugin`. If the menu is missing, open **File → Plug-in Manager** and check whether Preview Generator is enabled. If it is missing, click **Add** and select the entire `PreviewGenerator.lrplugin` folder. [Adobe instructions](https://helpx.adobe.com/lightroom-classic/desktop/export-photos/export-presets-settings-plug-ins.html)

## Export originals and WebP previews

1. Start with a separate source folder containing four test RAW or JPEG files. Select two originals in Library. Open **File → Export** and choose **Export To → Preview Generator** at the top. Alternatively click the **Oryginały RAW + WebP** preset name, leaving the batch checkbox clear.
2. Choose **Entire folder + copies** for four WebP previews or **Selected + copies** for two. Both export two originals. **Entire folder + copies** includes rejected and uncatalogued photos. Check before sharing. Enable the rejection check to stop before copying if rejects occur in scope.
3. In **Entire folder + copies**, set **AI selection** based on how you imported the photos, as described above. **Auto from catalog** uses folder matches, while Lightroom copies the current selection.
4. Set WebP quality (1–100, default 80). Click **Export** and choose a new empty folder. Check the completion dialog. In Explorer turn on **View → Show → Hidden items**. Look for the WebP files and one JSON index under `.previews-local`. Lightroom may write its own XMP sidecars. Use **Retry WebP only** if preview generation failed after copying all originals.

In entire-folder exports `lightroom.files` records selection, ratings and known values of `flag` (1, 0, −1) and `ai`. Missing fields mean unknown. Selected-only exports store selection and ratings.

Virtual copies, conflicting file names and skipped photos prevent a partial selection from being published. If rendering started, keep any files already exported and select a fresh folder to retry.

## Previews for a complete folder

Start with copies of a few photos. The generator has been tested with a simulated catalog. Testing inside Lightroom Classic is still pending.

1. In Library, select the keepers from **one folder**. Select originals and leave out virtual copies. After AI culling, select exactly the photos you kept. Preview Generator records the current selection. It cannot infer how you chose the photos.
2. Open **Preview Generator – Generate previews**. Check the original count, selection, rated photos and destination.
3. Choose **Generate WebP previews**. By default the first run creates a hidden `.previews-local` folder alongside the originals. Use **Change save location** to pick another parent folder, such as a local destination for photos on a NAS. Use a separate location per session. Choose the same parent folder on future runs.
4. Click **Run**, then **Open folder**. Keep the WebP files with the single JSON manifest. Preserve separate metadata files in older sets. For older sessions, the plug-in recognizes the existing `.kadrproof-previews` layout with images in `webp`.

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

## Upgrading older releases and recovering a swap

- If the detected version is correct, choose **Update** once. If you already have the plug-in and see **Install**, use **Browse** to select its existing directory as shown in Plug-in Manager. Close any older installer before starting 1.8.5.
- The 0.1.0 folder was named **HayFoto.lrplugin**. Setup detects it beside the suggested **PreviewGenerator.lrplugin** destination. If both exist, check the active path in Lightroom. Setup keeps the two copies separate.
- Setup checks the previous plug-in, moves the directory to a sibling **PreviewGenerator-….previous** folder and verifies the backup before installing the new files. Select **Open backup** after the upgrade. This backup covers the plug-in only. Photos, the Lightroom catalog and external presets are outside its scope.
- If the swap was interrupted, close Lightroom, run the same installer again and use the proposed path. Setup restores the previous plug-in and resumes the upgrade or verifies the completed swap. If files changed and verification fails, keep both folders, the recovery journal and the error code and incident ID.
- In the standard Modules directory, setup restores missing Windows registration and the export preset. Manually added copies elsewhere remain portable. If the renamed plug-in is missing, use **File → Plug-in Manager → Add** to select **PreviewGenerator.lrplugin**. Select **Preview Generator** under **Export To**. The preset is also available in the **ExportPresets** directory.

## Future updates

Open **Library → Plug-in Extras → Preview Generator – Check for updates (1.8.5)**. The menu shows the loaded version. A successful check also shows the version available on the public GitHub channel. For `LR_UPDATE_VERSION_MISMATCH`, restart Lightroom and check the plug-in path in Plug-in Manager. A connection error leaves the online version unknown. Copy the code and incident ID and open the report when available.

Checks no longer require Lightroom to write a request file. The worker still needs an accessible temporary directory to respond and to process preview jobs. You can retry failed checks on the same day.

### Update window

Choose **Library → Plug-in Extras → Preview Generator – Check for updates (1.8.5)**. If a newer release is available, choose **Update**. The Windows window shows bytes downloaded, signature verification, extraction and installation. The optional daily check only notifies you.

When prompted, save your work and close Lightroom Classic. Let any preview jobs finish. The updater waits for up to 24 hours. You can cancel until the file swap starts. Reopen Lightroom after the success message. Windows can stay running.

- After a network error, choose **Retry**. If the swap fails, check whether the window confirms restoration. Keep the `PreviewGenerator-….previous` directory beside the plug-in.
- If the menu disappears after an interrupted swap, close Lightroom. Open `%LOCALAPPDATA%\PreviewGeneratorUpdates` in Explorer and double-click **PreviewGenerator-Recovery.exe**. It checks the interrupted swap journal and recovers files offline. If you were using a one-time transition tool, run that same tool again.
- If recovery cannot be confirmed, keep the backup and the error code and ID. The status folder contains `apply-status.json`, `apply.log` and `update-events.jsonl`. Review the local logs before sharing them.



## Removal and recovery

- **Installed via EXE from version 0.1.2**. Close Lightroom, then choose **Preview Generator → Uninstall** in Windows Installed apps. Modified files, personal files and older backups stay on disk.
- **Manually added folder**. Remove the entry in Plug-in Manager and move the folder outside Modules after closing Lightroom. Adding a folder manually creates no Windows uninstall entry.
- **Restoring 0.1.1**. Verify that the previous `PreviewGenerator-….previous` backup is available next to the plug-in. If Windows lists the plug-in as an installed app, uninstall it there to clear its registration first. Place a copy of the previous version in a separate empty directory as `PreviewGenerator.lrplugin` and add it manually. Preserve any remaining files.

Version 0.1.0 appears separately as **HayFoto**. For a manually added copy, select that entry only in Plug-in Manager and choose **Remove**. If the folder is already gone from Modules, restart Lightroom and check again.

## Local diagnostics

Click **Open logs** in Export or **Show diagnostics folder** in Plug-in Manager or Library → Plug-in Extras. On standard Windows profiles the folder is `%LOCALAPPDATA%\PreviewGenerator\Logs`. Match the incident ID and timestamp between `job-….json` and `lightroom-….jsonl`. Review and share manually. Logs are never submitted automatically. A redirected profile can separate the two locations.

The worker records phase timings, counts, errors and slow operations (at least two seconds), keeping up to 256 reports of 4 KiB each. Lightroom keeps up to four 64 KiB segments. An Adobe runtime test with a non-ASCII Windows TEMP path produced `LR_WORKER_TEMP_PATH_WRITE_FAILED`. Preserve the copies and report the incident ID and code.
