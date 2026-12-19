# Preview Generator for Lightroom Classic

[Polski](README.md) · **English** · 1.8.18 for Windows x64 and Lightroom Classic 15

Preview Generator creates WebP previews of a complete folder. One JSON file records selections, star ratings and flags. RAW, JPEG and XMP files stay untouched. You can work offline.

[Download 1.8.18 for Windows](https://github.com/olywas/lightroom-preview-generator/releases/download/v1.8.18/PreviewGenerator-Setup-1.8.18-x64.exe) · [All releases](https://github.com/olywas/lightroom-preview-generator/releases)

## Install or upgrade to 1.8.18

Use **PreviewGenerator-Setup-1.8.18-x64.exe** to install, upgrade or repair the plug-in. It supports a direct upgrade from the original HayFoto 0.1.0 and Preview Generator 0.1.1 and 0.1.2 releases.

1. Start the installer. Check the detected folder and version. If you added the plug-in manually, choose the same folder shown in **File → Plug-in Manager**.
2. Choose **Update**. The same version offers **Repair**. A new installation offers **Install**. For later signed updates, choose **Library → Plug-in Extras → Preview Generator – Check for updates → Update**. The window downloads and verifies the package after that one confirmation.
3. When prompted, save your work, allow preview generation to finish and close Lightroom Classic. Leave the installer open. It resumes automatically. You can cancel before files are replaced. Once it confirms success, reopen Lightroom Classic and check the version in Plug-in Manager.

If a swap is interrupted, run the same installer again. For an interrupted in-app update, you can also use the recovery program described below. Keep the backup beside the plug-in and the code and incident ID from the window. If the release has changed, check for updates again. The EXE installer has no Authenticode signature. Automatic updates use CMS-signed packages.

## Previews alongside originals

Select a photo from the source folder and press **Ctrl+Shift+E**. Choose **Export To → Preview Generator** or the **Podglądy WebP** preset. Check the photo count and WebP quality. Click **Export**.

When only ratings change, repeat the export with the same WebP folder name. The plug-in refreshes `.previews-local/manifest-00000000000000000001.json` for the whole folder. Current WebPs stay untouched.

Setup upgrades the unmodified factory preset and keeps custom preset files. Older copy presets now create previews for the entire source folder.

The generator processes every supported photo in one folder, including those outside the Lightroom catalog. Leave **WebP folder** at `.previews-local` or choose a name such as `.previews-local-studio`. Changing the name creates a separate set.

### Checking counts after Assisted Culling

**Photos on disk** counts supported RAW and JPEG files directly in the folder. **Details** breaks down files, folders, XMP and other extensions. Windows may hide some items. **In catalog** counts original photos matched to that folder. **Starred** counts matched photos rated from one to five stars. The current export selection and the Lightroom reject flag have separate counts.

**AI source → Auto from catalog** is the default. When the folder scan is complete and Lightroom contains only some of its supported photos, the plug-in marks every matching original in the catalog as an AI pick, including unrated photos and photos outside the current selection. Each remaining photo gets `ai: false`. Lightroom's reject flag remains a separate field. If Lightroom contains all supported originals in the folder, the plug-in keeps previous AI marks for unchanged originals. The older **Not specified** setting now opens as **Auto from catalog**.

If you imported only some photos for a reason other than AI culling, choose **Keep existing marks** to turn off automatic marking. **AI shortlist imported** treats all photos cataloged from this folder as keepers. **Use pick flags** uses the Lightroom pick flags. With **Keep existing marks**, the AI counter can display a dash while the index retains earlier marks for unchanged originals.

For example, a folder has 998 supported photos and the catalog contains 707 keepers from culling. Of these, 334 have stars and one is currently selected for export. With those counts, **Auto from catalog** marks 707 as AI picks and the at-source export prepares 998 WebP previews.

On network storage, let copying finish and click **Refresh** to recalculate the counts. If you see `LR_EXPORT_FOLDER_PATH_MISMATCH`, make sure Lightroom and the original files use the same drive letter or the same network path. After changing only ratings, click **Export** with the same WebP folder. The plug-in updates the JSON and reuses the existing previews. Choose **Keep existing marks** if you also want to retain the previous AI classification.

In the index, `files.<original>.preview` points to the physical WebP file. `display_names.<original>` is a label, such as `IMG_0001.CR3__AI__3gw.webp`. Labels use `AI`, `POZA_AI` (outside the AI picks) or `AI_NIEZNANE` (unknown) and can also reflect the reject flag and rating. Changing stars updates the JSON label while the existing file keeps its physical name.

After export, click **Open folder** to view the contents of the WebP folder in File Explorer, even when the folder is hidden. If the drive stops responding, check your connection and paste the displayed path into File Explorer’s address bar (**Ctrl+L**, **Ctrl+V**, **Enter**). You do not need to export again.

### Reading the result

The first row shows total previews, newly created and up-to-date files, WebP quality and the number verified. The second row uses the saved index.

- **AI shortlist** includes retained AI marks. **Starred** counts photos rated from 1 to 5.
- **Flagged** counts white pick flags. **Rejected** counts black reject flags. Selecting a photo for export does not set a flag.
- **Unmarked** counts each photo with none of these four marks on record, including photos outside the catalog. Other groups can overlap. A dash means no data was available for a category. Zero means no matching mark was found in the available data.

The index stores pick (1), reject (−1) or no flag (0) in `lightroom.files.<filename>.flag`. A missing field or `null` means the flag is unknown. Export again to refresh marks without re-encoding current WebP files.

On repeat exports, an unchanged photo in the catalog keeps its last known flag if Lightroom temporarily omits the flag status. Removing the flag explicitly saves `0`. Photos outside the catalog have `flag: null`. A replacement original does not inherit the previous flag. Star ratings (`rating`) and export selection (`selected`) are stored separately. Only the optional flag-based AI source uses picks to determine the shortlist.

### Folder check

Check **Save to** before the first export. There is no earlier index for that set yet. If the catalog, folder or photo list changes after the dialog scan, reopen **Export** and click **Refresh**.

If the source lacks current confirmation, the plug-in identifies the folder again using the complete photo list from the current export session. It continues when that list matches the active Lightroom catalog and one folder of originals. If they differ, the plug-in stops the export and gives you an error code to report.

When regenerating an existing set, the plug-in shows the path, counts and up to three names each for added, missing or changed originals. Choose **Update previews** only if you expect the changes. Otherwise choose **Cancel** and check the originals. If no unchanged originals match or the index points to a different photo’s WebP, the plug-in stops. Keep the old set and choose a separate folder for a different session.

The check uses names and available file attributes, including sizes, timestamps and file IDs. It does not need to read every byte of the RAW files. Exports without a dialog use the list provided by Lightroom and a current scan of the folder.

## Add the plug-in without an installer

1. Keep the complete, prebuilt `PreviewGenerator.lrplugin` folder in a permanent location. It should include both `Info.lua` and `bin\PreviewGeneratorWorker.exe`. The Lua source folder alone does not include the generator.
2. In Lightroom Classic choose **File → Plug-in Manager → Add**. Select the **entire folder** named `PreviewGenerator.lrplugin`. Leave it in place so Lightroom can continue to load it. A download link is only for obtaining the files.
3. For the sidebar preset, close Lightroom and copy `ExportPresets\Oryginały RAW + WebP.lrtemplate` from the plug-in into `%APPDATA%\Adobe\Lightroom\Export Presets\Preview Generator`. Keep any existing preset. Lightroom displays the new preset as **Podglądy WebP**. You can also choose the export destination directly.

Use one installation method. When updating a manually added plug-in, keep the same plug-in path.

## Install with the EXE

1. Close Lightroom Classic and wait for any active generation to finish.
2. Run `PreviewGenerator-Setup-1.8.18-x64.exe`. It includes the plug-in, generator and codecs. Setup and the updater require .NET Framework 4.8.
3. Open **File → Export**. Setup installs the preset in your Windows profile.

Setup installs the plug-in for the current user at `%APPDATA%\Adobe\Lightroom\Modules\PreviewGenerator.lrplugin`. If the menu is missing, open **File → Plug-in Manager** and check whether Preview Generator is enabled. If it is missing, click **Add** and select the entire `PreviewGenerator.lrplugin` folder. [Adobe instructions](https://helpx.adobe.com/lightroom-classic/desktop/export-photos/export-presets-settings-plug-ins.html)

## Reading the index

Open `manifest-00000000000000000001.json` in a UTF-8 editor and search for the full file name, such as `HAY_0027.CR3`. Each section orders the records by original name.

- `summary` gives counts. In `lightroom.files`, check `rating` (0–5), `ai`, `flag` and `selected` (the Lightroom selection). A value of `null` means unknown.
- The top-level `files` section lists the physical WebP under `preview`. The labels under `display_names` can change with ratings.
- At quality 80 a new preview for `HAY_0027.CR3` ends in `-1600-80-0027.webp`. 1600 is the long-edge limit in pixels. Search for `*0027.webp` in Explorer. Files with the same number have different prefixes. Existing previews retain their paths. Originals without numbers retain technical names.

Edit ratings in Lightroom. Changing paths, checksums or source identifiers by hand can invalidate the set. Re-exporting may replace manual rating edits. Large indexes reduce indentation to stay within the gallery reader’s 8 MiB limit.

## Previews for a complete folder

Start with copies of a few photos. The generator has been tested with a simulated catalog. Testing inside Lightroom Classic is still pending.

1. In Library, select the keepers from **one folder**. Select originals and leave out virtual copies. After AI culling, select exactly the photos you kept. Preview Generator records the current selection. It cannot infer how you chose the photos.
2. Open **Preview Generator – Generate previews**. Check the original count, selection, rated photos and destination.
3. Choose **Generate WebP previews**. Previews are stored in the hidden `.previews-local` folder alongside the originals.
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
- If a set is damaged or belongs to another session, keep the old files and enter a new WebP folder name in Export, such as `.previews-local-new`.
- When reporting a problem, include the error code and incident ID. Use **Show report**, when available, to locate the report for that job. See also [how to save a combined diagnostic report](#local-diagnostics).

## Upgrading older releases and recovering a swap

- If the detected version is correct, choose **Update** once. If you already have the plug-in and see **Install**, use **Browse** to select its existing directory as shown in Plug-in Manager. Close any older installer before starting 1.8.18.
- The 0.1.0 folder was named **HayFoto.lrplugin**. Setup detects it beside the suggested **PreviewGenerator.lrplugin** destination. If both exist, check the active path in Lightroom. Setup keeps the two copies separate.
- Setup checks the previous plug-in, moves the directory to a sibling **PreviewGenerator-….previous** folder and verifies the backup before installing the new files. Select **Open backup** after the upgrade. This backup covers the plug-in only. Photos, the Lightroom catalog and external presets are outside its scope.
- If the swap was interrupted, close Lightroom, run the same installer again and use the proposed path. Setup restores the previous plug-in and resumes the upgrade or verifies the completed swap. If files changed and verification fails, keep both folders, the recovery journal and the error code and incident ID.
- In the standard Modules directory, setup restores missing Windows registration and the export preset. Manually added copies elsewhere remain portable. If the renamed plug-in is missing, use **File → Plug-in Manager → Add** to select **PreviewGenerator.lrplugin**. Select **Preview Generator** under **Export To**. The preset is also available in the **ExportPresets** directory.

## Future updates

Open **Library → Plug-in Extras → Preview Generator – Check for updates (1.8.18)**. The menu shows the loaded version. A successful check also shows the version available on the public GitHub channel. For `LR_UPDATE_VERSION_MISMATCH`, restart Lightroom and check the plug-in path in Plug-in Manager. A connection error leaves the online version unknown. Copy the code and incident ID and open the report when available.

Checks no longer require Lightroom to write a request file. The worker still needs an accessible temporary directory to respond and to process preview jobs. You can retry failed checks on the same day.

### Update window

Choose **Library → Plug-in Extras → Preview Generator – Check for updates (1.8.18)**. If a newer release is available, choose **Update**. The Windows window shows bytes downloaded, signature verification, extraction and installation. The optional daily check only notifies you.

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

### Generation time

The generator automatically selects 1 to 6 workers to prepare photos, based on the processor and available memory. Final checks run separately on up to 4 files at a time. Writes remain ordered. If an embedded preview is unavailable, the generator processes one full sensor image at a time to limit memory use.

Creating a new WebP reads the entire source file. Network throughput can limit speed on shared drives. Export to the same subfolder after changing ratings or flags to reuse current WebP files.

In the job report, check `counts.decode_workers` and `counts.verify_workers`. Under `phases`, `run_job.elapsed_ms` measures elapsed worker time. `verify_sources` and `verify_webp` break down the final checks. `read_source` and `generate_webp` sum time across threads and can exceed the elapsed job time.

### Investigating errors

When Lightroom passes an empty list during an export at source, the plug-in can recheck the selection from the confirmed export dialog once within two minutes. If the selection changed, a filter is detected or confirmation is missing, reopen Export, verify the folder and wait for the counters.

The report separates the latest Lightroom and worker errors. It includes a Polish explanation and recovery hint, export counts, collision settings and the Lightroom version when available. It records path length, depth, non-ASCII characters and drive or UNC format. A drive letter may also represent a network share. When possible, SDK exceptions include a category and script line number. Raw exception text and directory names are omitted.

1. Open **File → Plug-in Manager → Preview Generator → Diagnostics → Save diagnostic report**.
2. File Explorer selects `%LOCALAPPDATA%\PreviewGenerator\Reports\diagnostics-ID.json`. The single report includes recent errors, Windows error codes, operation timings and the latest available job status, including cancellation requests.
3. Include the error code and incident ID from the error dialog when reporting a problem. Review the file and share it manually. The report contains no photos, photo names or photo paths. The plug-in does not send it automatically.

The generator keeps up to six of its reports, each at most 4 MiB. To keep a report for later, copy it outside the `Reports` folder.

### Missing previews

When exporting alongside originals, the generator checks the file size, checksum and full WebP decode. It compares the verified count with the planned photo count. Previews must fit within 6 MiB and 1600 pixels on the longest edge.

If the final check reports `LR_OUTPUT_UNVERIFIED`, copy the original filenames shown when available. Check folder access and repeat the same export. Keep the existing previews and index so the generator can reuse good images.

If the local check passes but a photo is missing online, try the larger view after sync. Record the frame number and time. The export only checks local files and cannot verify later downloads from the website.

### Reading the report

1. Find `last_export` and match its `event_id` with the plug-in message. The status is `completed`, `failed`, `cancelled` or `without_result`. The last status means the available logs have no final outcome. The export may still be running or the logs may be incomplete.
2. Read `last_incident` for the latest export failure and the suggested next step. It can describe an earlier attempt. Find its `code` and `cause_code` in the [Polish index of codes and events](../../docs/DIAGNOSTYKA.md). For write errors, check the file's `role`, the `operation`, the `reason`, the number of `attempts` and `wait_ms` when present. `os_code` is a Windows error number and `lua_errno` comes from a Lua file operation.
3. If progress stalls, compare `last_marker`, `slowest_check` and the gap between `gap_from` and `gap_to`. The gap covers time between records, including time without a measurement. `slowest_check.duration_ms` measures the reported check itself. If writing the worker's reply failed, `transport_code` or a local `transport-ID.json` record may explain why.

`statistics.exports` counts each export ID once. `failure_groups` lists up to ten observed causes and `source_recoveries` counts successful source rechecks. `native_io` counts recorded file-operation failures, so one export can contribute several entries. The statistics cover the retained records.

**If progress stalls.** If Lightroom is still responding, you can save a report while the job runs. To stop the job, use Lightroom's cancel control. The plug-in shows when it is still waiting for the worker to stop. During a job, the worker tries to update `running-ID.json` every two seconds and writes `job-ID.json` at completion. The last saved snapshot may remain after a crash. Check its timestamp.

If Lightroom is unresponsive, open `%LOCALAPPDATA%\PreviewGenerator\Logs` directly in File Explorer. You can also use **Open logs** in Export or **Show diagnostics folder** in Plug-in Manager and Library → Plug-in Extras. Match `running-ID.json` or `job-ID.json` with `lightroom-….jsonl` using the timestamp and incident ID. Profile redirection can put the two kinds of logs in different folders.

**Write errors**

- `LR_DESTINATION_LOCKED` (Win32 32 or 33). Close the index or preview if it is open and wait for other jobs that use the same set. Then retry generation. The worker retries short-lived locks. A persistent lock can still stop the write.
- `LR_DESTINATION_ACCESS_DENIED` (Win32 5). This can also occur while a file is open, for example when replacing an index on a network share. Close the file and retry. If the error returns, check whether your current account can create and rename a separate test file in the destination folder.
- `LR_DESTINATION_FULL` or `LR_DESTINATION_WRITE_FAILED`. Check free space, the share quota, the drive connection and whether you can write to the destination. Keep the existing photos and previews.

The worker keeps up to 256 local records of 16 KiB each, and Lightroom keeps up to four log segments of 64 KiB each. For `LR_WORKER_TEMP_PATH_WRITE_FAILED`, check access and free space in the Windows temporary folder. Keep the report, error code and incident ID.
