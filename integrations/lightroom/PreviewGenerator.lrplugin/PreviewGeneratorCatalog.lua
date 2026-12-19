local LrApplication = import 'LrApplication'
local LrFileUtils = import 'LrFileUtils'
local LrPathUtils = import 'LrPathUtils'
local LrStringUtils = import 'LrStringUtils'
local LrTasks = import 'LrTasks'

local Catalog = {}
local folderPathMismatch = 'LR_EXPORT_FOLDER_PATH_MISMATCH'
local incompleteCatalogMetadata = 'LR_EXPORT_STATS_CATALOG_METADATA_INCOMPLETE'
local supported = {}
-- Keep this list aligned with integrations/kadrproof/src/codec.rs. The worker validates the files again.
for extension in ([=[
    jpg jpeg x3f 3fr arq arw bay cap cr2 cr3 crw dc2 dcr dng erf fff ia iiq k25 kc2 kdc
    mdc mef mos mrw nef nrw orf pef pxn qtk raf raw rdc rw2 rwl sr2 srf srw sti
]=]):gmatch('%S+') do
    supported[extension] = true
end

function Catalog.supportedFile(name)
    return supported[LrPathUtils.extension(name):lower()]
end

function Catalog.pathKey(path)
    return LrStringUtils.lower((path:gsub('/', '\\'):gsub('\\+$', '')))
end

local function isSubfolder(parentKey, folderKey)
    return parentKey:sub(1, #folderKey + 1) == folderKey .. '\\'
end

local function validName(name)
    return name and name ~= '' and not name:find('[%z\1-\31:/\\]')
end

function Catalog.photoPath(path)
    if type(path) ~= 'string' or not LrPathUtils.isAbsolute(path) then return nil end
    local parent, name = LrPathUtils.parent(path), LrPathUtils.leafName(path)
    if not parent or parent == '' or not validName(name) then return nil end
    return parent, name
end

function Catalog.photoRating(item)
    local rating = item.rating
    if rating == nil then return 0 end
    if type(rating) == 'number' and rating >= 0 and rating <= 5 and rating % 1 == 0 then return rating end
end

local function photoFlag(item)
    local flag = item.pickStatus
    if flag == 1 or flag == -1 or flag == 0 then return flag end
end

local metadataKeys = { 'path', 'rating', 'isVirtualCopy', 'pickStatus' }

local function scanFolder(folder, yieldDuringScan, verifyEntries)
    local scan = { count = 0, unsupported = 0, names = {}, paths = {} }
    if verifyEntries then scan.filePaths = {} end
    for path in LrFileUtils.files(folder) do
        if verifyEntries then scan.filePaths[path] = true end
        local name = LrPathUtils.leafName(path)
        if Catalog.supportedFile(name) then
            local key = LrStringUtils.lower(name)
            if scan.names[key] then scan.duplicate = true end
            local original = { name = name }
            scan.names[key] = original
            if validName(name) then scan.paths[path] = original end
            scan.count = scan.count + 1
        else
            scan.unsupported = scan.unsupported + 1
        end
        if yieldDuringScan and (scan.count + scan.unsupported) % 256 == 0 then LrTasks.yield() end
    end
    return scan
end

local function entryForPath(scan, path, folderKey)
    local original = scan.paths[path]
    if original then return original, true end
    local parent, name = Catalog.photoPath(path)
    if not parent then return nil, false end
    local parentKey = Catalog.pathKey(parent)
    if parentKey ~= folderKey then return nil, true, parentKey end
    return scan.names[LrStringUtils.lower(name)], true
end

local function folderRatings(catalog, folder, folderKey, scan, selectionMetadata)
    local catalogFolder = catalog.getFolderByPath and catalog:getFolderByPath(folder)
    local photos = catalogFolder and catalogFolder.getPhotos and catalogFolder:getPhotos(false)
    if not photos then return nil end

    local remaining = {}
    for _, photo in ipairs(photos) do
        if not selectionMetadata[photo] then remaining[#remaining + 1] = photo end
    end
    if #remaining == 0 then return {}, 0, 'complete' end

    local metadata = catalog:batchGetRawMetadata(remaining, metadataKeys)
    if type(metadata) ~= 'table' then return nil end
    local available, status = {}, 'complete'
    local rated = 0
    for _, photo in ipairs(remaining) do
        local item = metadata[photo]
        if type(item) ~= 'table' or type(item.isVirtualCopy) ~= 'boolean' then
            status = 'partial'
        elseif not item.isVirtualCopy then
            local original, valid = entryForPath(scan, item.path, folderKey)
            if not valid then
                status = 'partial'
            elseif original and not original.included then
                local rating = Catalog.photoRating(item)
                if rating then
                    original.included = true
                    if rating > 0 then rated = rated + 1 end
                    available[#available + 1] = {
                        name = original.name, rating = rating, selected = false, flag = photoFlag(item),
                    }
                else
                    status = 'partial'
                end
            end
        end
    end
    return available, rated, status
end

function Catalog.collect()
    local catalog = LrApplication.activeCatalog()
    local active = catalog:getTargetPhoto()
    -- With no active photo the SDK can return the whole filmstrip as the target set.
    if not active then return nil, 'LR_SELECTION_EMPTY' end
    local selection = catalog:getTargetPhotos()
    if #selection == 0 then return nil, 'LR_SELECTION_EMPTY' end
    if catalog:getTargetPhoto() ~= active then return nil, 'LR_SELECTION_CHANGED' end

    local metadata = catalog:batchGetRawMetadata(selection, metadataKeys)
    local folder, folderKey
    local names, records = {}, {}
    local rated = 0
    local includesActive = false
    for _, photo in ipairs(selection) do
        if photo == active then includesActive = true end
        local item = metadata[photo]
        if not item or type(item.isVirtualCopy) ~= 'boolean' then return nil, 'LR_SELECTION_READ_FAILED' end
        if item.isVirtualCopy then return nil, 'LR_SELECTION_VIRTUAL_COPY' end
        local parent, name = Catalog.photoPath(item.path)
        if not parent then return nil, 'LR_SELECTION_INVALID_PATH' end
        local key = Catalog.pathKey(parent)
        if folderKey and key ~= folderKey then return nil, 'LR_SELECTION_MIXED_FOLDERS' end
        folder, folderKey = folder or parent, key
        if not Catalog.supportedFile(name) then return nil, 'LR_SELECTION_SOURCE_UNSUPPORTED' end

        local nameKey = LrStringUtils.lower(name)
        if names[nameKey] then return nil, 'LR_SELECTION_DUPLICATE_NAME' end
        names[nameKey] = true

        local rating = Catalog.photoRating(item)
        if not rating then return nil, 'LR_SELECTION_INVALID_RATING' end
        if rating > 0 then rated = rated + 1 end
        records[#records + 1] = { key = nameKey, rating = rating, selected = true, flag = photoFlag(item) }
    end
    if not includesActive or catalog:getTargetPhoto() ~= active then return nil, 'LR_SELECTION_CHANGED' end
    if LrFileUtils.exists(folder) ~= 'directory' then return nil, 'LR_SELECTION_FOLDER_UNAVAILABLE' end

    local scanned, scan = LrTasks.pcall(scanFolder, folder)
    if not scanned then return nil, 'LR_SELECTION_FOLDER_SCAN_FAILED' end
    if scan.duplicate then return nil, 'LR_SELECTION_DUPLICATE_NAME' end
    for _, record in ipairs(records) do
        local original = scan.names[record.key]
        if not original then return nil, 'LR_SELECTION_SOURCE_MISSING' end
        original.included = true
        record.name = original.name
        record.key = nil
    end

    local selectedCount = #records
    local folderRatingsStatus = 'complete'
    if selectedCount < scan.count then
        local read, extra, extraRated, status = LrTasks.pcall(folderRatings, catalog, folder, folderKey, scan, metadata)
        folderRatingsStatus = 'unavailable'
        if read and extra then
            for _, record in ipairs(extra) do records[#records + 1] = record end
            rated = rated + extraRated
            folderRatingsStatus = status
        end
    end

    return {
        folder = folder,
        originalCount = scan.count,
        unsupportedCount = scan.unsupported,
        selectedCount = selectedCount,
        rated = rated,
        folderRatingsStatus = folderRatingsStatus,
        photos = records,
    }
end

local diskCountKeys = { 'rawCount', 'jpegCount', 'xmpCount', 'otherCount' }

local function scanExportFiles(folder)
    if LrFileUtils.exists(folder) ~= 'directory' then return nil, 'LR_EXPORT_STATS_FOLDER_UNAVAILABLE' end
    local scan = { exact = {}, folded = {}, otherExtensions = {}, filePaths = {}, fileCount = 0 }
    for _, key in ipairs(diskCountKeys) do scan[key] = 0 end
    local scanned = 0
    for path in LrFileUtils.files(folder) do
        if scan.filePaths[path] then
            scan.duplicateFile = true
        else
            scan.filePaths[path] = true
            scan.fileCount = scan.fileCount + 1
            local name = LrPathUtils.leafName(path)
            local extension = LrPathUtils.extension(name):lower()
            if supported[extension] then
                local key = (extension == 'jpg' or extension == 'jpeg') and 'jpegCount' or 'rawCount'
                scan[key] = scan[key] + 1
                local original = {}
                local folded = LrStringUtils.lower(name)
                scan.exact[name] = original
                if scan.folded[folded] == nil then
                    scan.folded[folded] = original
                else
                    scan.folded[folded] = false -- A case-insensitive lookup would be ambiguous.
                end
            elseif extension == 'xmp' then
                scan.xmpCount = scan.xmpCount + 1
            else
                scan.otherCount = scan.otherCount + 1
                scan.otherExtensions[extension] = (scan.otherExtensions[extension] or 0) + 1
            end
        end
        scanned = scanned + 1
        if scanned % 256 == 0 then LrTasks.yield() end
    end
    return scan
end

local function countFolderEntries(folder, scan)
    local seen, matchedFiles, folders, entries = {}, 0, 0, 0
    local complete = not scan.duplicateFile
    for path in LrFileUtils.directoryEntries(folder) do
        if seen[path] then
            complete = false
        else
            seen[path] = true
            if scan.filePaths[path] then
                matchedFiles = matchedFiles + 1
            elseif LrFileUtils.exists(path) == 'directory' then
                folders = folders + 1
            else
                -- The listing may have changed between scans. Unmatched files are not folders.
                complete = false
            end
        end
        entries = entries + 1
        if entries % 256 == 0 then LrTasks.yield() end
    end
    return folders, complete and matchedFiles == scan.fileCount
end

local function scanExportFolder(folder)
    local scan, code = scanExportFiles(folder)
    if not scan then return nil, code end
    local observed, folderCount, complete = LrTasks.pcall(countFolderEntries, folder, scan)
    scan.filePaths = nil
    local available, kind = LrTasks.pcall(LrFileUtils.exists, folder)
    if not available or kind ~= 'directory' then return nil, 'LR_EXPORT_STATS_FOLDER_UNAVAILABLE' end
    scan.folderCount = observed and folderCount or 0
    if not observed then
        scan.entryError = 'LR_EXPORT_STATS_ENTRIES_SCAN_FAILED'
    elseif not complete then
        scan.entryError = 'LR_EXPORT_STATS_ENTRIES_CHANGED'
        scan.diskError = scan.entryError
    end
    return scan
end

local function selectionSources(stats, selection, metadata)
    local folders, knownFolders, records = {}, {}, {}
    local missingPath = false
    for _, photo in ipairs(selection) do
        local item = metadata[photo]
        if type(item) ~= 'table' then item = {} end
        local rating = Catalog.photoRating(item)
        local parent, name = Catalog.photoPath(item.path)
        local key
        if parent then
            key = Catalog.pathKey(parent)
            if not knownFolders[key] then
                folders[#folders + 1] = { path = parent, key = key }
                stats.folders[#stats.folders + 1] = parent
                knownFolders[key] = true
            end
        else
            missingPath = true
        end
        if rating == nil or not parent or type(item.isVirtualCopy) ~= 'boolean' then
            stats.selectionError = 'LR_EXPORT_STATS_SELECTION_METADATA_INCOMPLETE'
        end
        if item.pickStatus == -1 then
            stats.selectedRejectedCount = stats.selectedRejectedCount + 1
        elseif item.pickStatus ~= 0 and item.pickStatus ~= 1 then
            stats.unknownFlags = true
        end
        if rating and rating > 0 then stats.selectedRatedCount = stats.selectedRatedCount + 1 end
        if item.isVirtualCopy == true then
            stats.selectedVirtualCount = stats.selectedVirtualCount + 1
        elseif item.isVirtualCopy ~= false or not name or not Catalog.supportedFile(name) then
            stats.selectedUnknownCount = stats.selectedUnknownCount + 1
        end
        records[#records + 1] = { item = item, name = name, key = key }
    end
    return folders, records, missingPath
end

local function countCatalogOriginal(stats, scan, item, name, coverage, listed)
    if type(item) ~= 'table' or type(item.isVirtualCopy) ~= 'boolean' then return incompleteCatalogMetadata end
    if item.isVirtualCopy then return end
    if not name then return incompleteCatalogMetadata end
    local original = scan.exact[name] or scan.folded[LrStringUtils.lower(name)]
    if original == nil then
        if Catalog.supportedFile(name) then return 'LR_EXPORT_STATS_CATALOG_FILE_MISSING' end
        return
    end
    if original == false then return incompleteCatalogMetadata end

    if listed then original.listed = true end
    if not original.inCatalog then
        original.inCatalog = true
        stats.catalogCount = stats.catalogCount + 1
    end
    local flag = photoFlag(item)
    if flag ~= nil and original.flag == nil then
        coverage.knownFlag = true
        original.flag = flag
        if flag == 1 then stats.pickedCount = stats.pickedCount + 1 end
        if flag == -1 then stats.rejectedCount = stats.rejectedCount + 1 end
    end
    local rating = Catalog.photoRating(item)
    if rating and original.rating == nil then
        coverage.knownRating = true
        original.rating = rating
        if rating > 0 then
            stats.ratings[rating] = stats.ratings[rating] + 1
            stats.ratedCount = stats.ratedCount + 1
        end
    end
    coverage.missingFlag = coverage.missingFlag or flag == nil or flag ~= original.flag
    coverage.missingRating = coverage.missingRating or rating == nil or rating ~= original.rating
end

local function exportFolderPhotos(catalog, path)
    local folder = catalog:getFolderByPath(path)
    if not folder then return end
    if type(folder.getPath) == 'function' then
        local actual = folder:getPath()
        if type(actual) ~= 'string' or not LrPathUtils.isAbsolute(actual) or Catalog.pathKey(actual) ~= Catalog.pathKey(path) then
            return nil, folderPathMismatch
        end
    end
    return folder:getPhotos(false)
end

local function keepCatalogError(current, observed)
    if observed == folderPathMismatch then return observed end
    return current or observed
end

local function countFolderCatalog(stats, catalog, folder, scan, cached, coverage)
    local read, photos, folderError = LrTasks.pcall(exportFolderPhotos, catalog, folder.path)
    if not read or type(photos) ~= 'table' then
        return false, folderError or 'LR_EXPORT_STATS_CATALOG_FOLDER_FAILED'
    end
    local remaining = {}
    for _, photo in ipairs(photos) do
        if cached[photo] == nil then
            cached[photo] = false
            remaining[#remaining + 1] = photo
        end
    end
    if #remaining > 0 then
        local loaded, metadata = LrTasks.pcall(catalog.batchGetRawMetadata, catalog, remaining, metadataKeys)
        if not loaded or type(metadata) ~= 'table' then return false, 'LR_EXPORT_STATS_CATALOG_METADATA_FAILED' end
        for _, photo in ipairs(remaining) do cached[photo] = metadata[photo] or false end
    end
    local code
    for _, photo in ipairs(photos) do
        local item = cached[photo]
        if type(item) ~= 'table' then
            code = keepCatalogError(code, incompleteCatalogMetadata)
        elseif item.isVirtualCopy ~= true then
            local parent, name = Catalog.photoPath(item.path)
            local parentKey = parent and Catalog.pathKey(parent)
            if not parentKey or parentKey == folder.key then
                code = keepCatalogError(code, countCatalogOriginal(stats, scan, item, name, coverage, true))
            elseif not isSubfolder(parentKey, folder.key) then
                code = folderPathMismatch
            end
        end
    end
    return true, code
end

local function statsStatus(hasData, complete)
    if complete then return 'complete' end
    return hasData and 'partial' or 'unavailable'
end

local function collectExportStats()
    local catalog = LrApplication.activeCatalog()
    local active = catalog:getTargetPhoto()
    if not active then return nil, 'LR_SELECTION_EMPTY' end
    local selection = catalog:getTargetPhotos()
    if type(selection) ~= 'table' then return nil, 'LR_EXPORT_STATS_SELECTION_READ_FAILED' end
    if #selection == 0 then return nil, 'LR_SELECTION_EMPTY' end
    local cached = {}
    for _, photo in ipairs(selection) do cached[photo] = false end
    if cached[active] == nil or catalog:getTargetPhoto() ~= active then return nil, 'LR_SELECTION_CHANGED' end
    local metadata = catalog:batchGetRawMetadata(selection, metadataKeys)
    if catalog:getTargetPhoto() ~= active then return nil, 'LR_SELECTION_CHANGED' end
    if type(metadata) ~= 'table' then return nil, 'LR_EXPORT_STATS_SELECTION_READ_FAILED' end
    for _, photo in ipairs(selection) do cached[photo] = metadata[photo] or false end

    local stats = {
        folders = {}, otherExtensions = {}, ratings = { 0, 0, 0, 0, 0 },
        rawCount = 0, jpegCount = 0, xmpCount = 0, otherCount = 0, folderCount = 0, catalogCount = 0,
        pickedCount = 0, rejectedCount = 0, ratedCount = 0,
        selectedCount = #selection, selectedRejectedCount = 0, selectedRatedCount = 0, selectedVirtualCount = 0, selectedUnknownCount = 0,
    }
    local folders, records, missingPath = selectionSources(stats, selection, metadata)
    local scans, scanned = {}, 0
    for _, folder in ipairs(folders) do
        local ok, scan, code = LrTasks.pcall(scanExportFolder, folder.path)
        if ok and scan then
            scans[folder.key] = scan
            scanned = scanned + 1
            stats.folderCount = stats.folderCount + scan.folderCount
            stats.entryError = stats.entryError or scan.entryError
            stats.diskError = stats.diskError or scan.diskError
            for _, key in ipairs(diskCountKeys) do stats[key] = stats[key] + scan[key] end
            for extension, count in pairs(scan.otherExtensions) do
                stats.otherExtensions[extension] = (stats.otherExtensions[extension] or 0) + count
            end
        else
            stats.diskError = stats.diskError or (ok and code or 'LR_EXPORT_STATS_FOLDER_SCAN_FAILED')
        end
    end
    stats.originalCount = stats.rawCount + stats.jpegCount
    stats.fileCount = stats.originalCount + stats.xmpCount + stats.otherCount
    stats.entryCount = stats.fileCount + stats.folderCount
    stats.diskStatus = statsStatus(scanned > 0, not missingPath and scanned == #folders and not stats.diskError)
    stats.entryStatus = statsStatus(scanned > 0, stats.diskStatus == 'complete' and stats.entryError == nil)
    stats.selectionStatus = stats.selectionError and 'partial' or 'complete'

    -- Selected rows still provide a lower bound if the full folder metadata cannot be read.
    local coverage = {}
    for _, record in ipairs(records) do
        local scan = scans[record.key]
        if scan then
            local issue = countCatalogOriginal(stats, scan, record.item, record.name, coverage)
            stats.catalogError = keepCatalogError(stats.catalogError, issue)
        end
    end
    local catalogFoldersRead = 0
    for _, folder in ipairs(folders) do
        local scan = scans[folder.key]
        if scan then
            local read, code = countFolderCatalog(stats, catalog, folder, scan, cached, coverage)
            if read then catalogFoldersRead = catalogFoldersRead + 1 end
            stats.catalogError = keepCatalogError(stats.catalogError, code)
        end
    end
    local catalogData = catalogFoldersRead > 0 or stats.catalogCount > 0
    local membershipComplete = stats.diskStatus == 'complete' and stats.catalogError == nil
    stats.membershipStatus = statsStatus(catalogData, membershipComplete)
    stats.ratingsStatus = statsStatus(coverage.knownRating, membershipComplete and not coverage.missingRating)
    stats.flagsStatus = statsStatus(coverage.knownFlag, membershipComplete and not coverage.missingFlag)
    if coverage.missingRating or coverage.missingFlag then
        stats.catalogError = stats.catalogError or incompleteCatalogMetadata
    end
    stats.catalogStatus = statsStatus(catalogData, membershipComplete and stats.catalogError == nil)
    -- Retain identities only in this dialog's private Lua state. Never persist
    -- paths or Lightroom objects in the preset, telemetry or job diagnostics.
    local snapshot
    if #folders == 1 and membershipComplete and stats.selectionStatus == 'complete'
        and stats.selectedVirtualCount == 0 and stats.selectedUnknownCount == 0 then
        snapshot = { catalog = catalog, active = active, count = #selection, folder = folders[1].path,
            originalCount = stats.originalCount, paths = {}, members = {} }
        for _, photo in ipairs(selection) do
            snapshot.paths[photo] = Catalog.pathKey(metadata[photo].path)
        end
        for name, original in pairs(scans[folders[1].key].exact) do
            snapshot.members[name] = original.listed == true
        end
    end
    return stats, nil, snapshot
end

-- Call from a Lightroom task. Diagnostics here are independent of Catalog.collect and export renditions.
function Catalog.exportStats()
    local ok, stats, code, snapshot = LrTasks.pcall(collectExportStats)
    if ok then return stats, code, snapshot end
    return nil, 'LR_EXPORT_STATS_SELECTION_READ_FAILED'
end

-- Cross-check live selection against a dialog inventory or a freshly read one.
function Catalog.verifySourceSelection(catalog, snapshot, counts)
    if not snapshot or not Catalog.isCurrentCatalog(catalog, snapshot) then
        return nil, 'LR_EXPORT_SOURCE_UNVERIFIED', 'LR_EXPORT_SOURCE_CATALOG_MISMATCH'
    end
    local active = catalog:getTargetPhoto()
    if not active then return nil, 'LR_EXPORT_SOURCE_NO_ACTIVE' end
    -- When there is no active photo getTargetPhotos can return the entire filmstrip.
    local selected = catalog:getTargetPhotos()
    if type(selected) ~= 'table' then return nil, 'LR_SELECTION_READ_FAILED' end
    counts.activeSelectedCount = #selected
    if active ~= snapshot.active then
        return nil, 'LR_SELECTION_CHANGED', 'LR_EXPORT_SOURCE_ACTIVE_PHOTO_CHANGED'
    end
    if #selected ~= snapshot.count then
        return nil, 'LR_SELECTION_CHANGED', 'LR_EXPORT_SOURCE_SELECTION_COUNT_CHANGED'
    end
    if catalog:getTargetPhoto() ~= active then
        return nil, 'LR_SELECTION_CHANGED', 'LR_EXPORT_SOURCE_ACTIVE_PHOTO_CHANGED'
    end
    local seen = {}
    for _, photo in ipairs(selected) do
        if seen[photo] or not snapshot.paths[photo] then
            return nil, 'LR_SELECTION_CHANGED', 'LR_EXPORT_SOURCE_SELECTION_MEMBERS_CHANGED'
        end
        seen[photo] = true
    end
    if not seen[active] then return nil, 'LR_SELECTION_CHANGED', 'LR_EXPORT_SOURCE_SELECTION_MEMBERS_CHANGED' end
    return selected
end

function Catalog.isCurrentCatalog(catalog, snapshot)
    return catalog ~= nil and (not snapshot or snapshot.catalog == catalog) and LrApplication.activeCatalog() == catalog
end

-- Older presets store "unknown" even when the user has never chosen a source.
-- "keep" is an explicit choice and must survive subsequent exports.
function Catalog.aiMode(value)
    if value == nil or value == 'unknown' then return 'auto' end
    return value
end

function Catalog.partialImport(matched, total)
    return matched > 0 and matched < total
end

local function scanFolderForExport(folder, verifyEntries)
    if LrFileUtils.exists(folder) ~= 'directory' then return nil, 'LR_SELECTION_FOLDER_UNAVAILABLE' end
    local scan = scanFolder(folder, true, verifyEntries)
    if verifyEntries then
        scan.fileCount = scan.count + scan.unsupported
        local ok, _, complete = LrTasks.pcall(countFolderEntries, folder, scan)
        if not ok then return nil, 'LR_EXPORT_STATS_ENTRIES_SCAN_FAILED' end
        if not complete then return nil, 'LR_EXPORT_STATS_ENTRIES_CHANGED' end
        scan.filePaths = nil
        if LrFileUtils.exists(folder) ~= 'directory' then return nil, 'LR_SELECTION_FOLDER_UNAVAILABLE' end
    end
    return scan
end

local function exportPhotoMetadata(catalog, folder, selection, selected, selectedMetadata)
    local photos, code = exportFolderPhotos(catalog, folder)
    if type(photos) ~= 'table' then return nil, code end
    local ordered, known, remaining, listed = {}, {}, {}, {}
    for _, photo in ipairs(selection) do
        ordered[#ordered + 1], known[photo] = photo, true
        if not selectedMetadata then remaining[#remaining + 1] = photo end
    end
    for _, photo in ipairs(photos) do
        listed[photo] = true
        if not known[photo] then
            ordered[#ordered + 1], known[photo] = photo, true
            remaining[#remaining + 1] = photo
        end
    end
    local metadata = #remaining == 0 and {} or catalog:batchGetRawMetadata(remaining, metadataKeys)
    if type(metadata) ~= 'table' then return nil end
    local entries = {}
    for _, photo in ipairs(ordered) do
        local item = selectedMetadata and selected[photo] and selectedMetadata[photo] or metadata[photo]
        if type(item) ~= 'table' or type(item.isVirtualCopy) ~= 'boolean' then return nil end
        entries[#entries + 1] = { item = item, selected = selected[photo] == true, listed = listed[photo] == true }
    end
    return entries
end

local function applyExportMetadata(scan, folderKey, entries, auto)
    local matched = 0
    for _, entry in ipairs(entries) do
        local item, selected = entry.item, entry.selected
        if item.isVirtualCopy then
            if selected then return nil, 'LR_SELECTION_VIRTUAL_COPY' end
        else
            local original, valid, parentKey = entryForPath(scan, item.path, folderKey)
            if not valid then return nil, 'LR_SELECTION_INVALID_PATH' end
            if not original and selected then
                if parentKey then return nil, 'LR_SELECTION_MIXED_FOLDERS' end
                local name = LrPathUtils.leafName(item.path)
                if not Catalog.supportedFile(name) then return nil, 'LR_SELECTION_SOURCE_UNSUPPORTED' end
                return nil, 'LR_SELECTION_SOURCE_MISSING'
            end
            if parentKey and not isSubfolder(parentKey, folderKey) then return nil, folderPathMismatch end
            if auto and not original and not parentKey and Catalog.supportedFile(LrPathUtils.leafName(item.path)) then
                return nil, 'LR_EXPORT_STATS_CATALOG_FILE_MISSING'
            end
            if original then
                if original.selected and selected then return nil, 'LR_SELECTION_DUPLICATE_NAME' end
                local rating = Catalog.photoRating(item)
                if rating == nil then return nil, 'LR_SELECTION_INVALID_RATING' end
                local flag = photoFlag(item)
                if (original.rating ~= nil and original.rating ~= rating)
                    or (original.flag ~= nil and flag ~= nil and original.flag ~= flag) then
                    return nil, 'LR_EXPORT_FOLDER_METADATA_FAILED'
                end
                if original.rating == nil then matched = matched + 1 end
                original.rating, original.selected = rating, original.selected or selected
                original.flag = original.flag or flag
                original.listed = original.listed or entry.listed
            end
        end
    end
    return matched
end

-- The caller supplies the verified selection. Optional metadata is from that same plan.
function Catalog.folderExport(catalog, sourceFolder, selectedPhotos, aiSource, selectedMetadata, snapshot)
    if type(selectedPhotos) ~= 'table' or #selectedPhotos == 0 then return nil, 'LR_SELECTION_EMPTY' end
    if type(sourceFolder) ~= 'string' or not LrPathUtils.isAbsolute(sourceFolder) then
        return nil, 'LR_SELECTION_INVALID_PATH'
    end
    local selected = {}
    for _, photo in ipairs(selectedPhotos) do
        if selected[photo] then return nil, 'LR_SELECTION_DUPLICATE_NAME' end
        selected[photo] = true
    end
    local auto = Catalog.aiMode(aiSource) == 'auto'
    local scanned, scan, scanError = LrTasks.pcall(scanFolderForExport, sourceFolder, auto)
    if not scanned then return nil, 'LR_SELECTION_FOLDER_SCAN_FAILED' end
    if not scan then return nil, scanError end
    if scan.duplicate then return nil, 'LR_SELECTION_DUPLICATE_NAME' end
    if snapshot then
        if scan.count ~= snapshot.originalCount then
            return nil, 'LR_EXPORT_SOURCE_CHANGED', 'LR_EXPORT_SOURCE_DISK_COUNT_CHANGED'
        end
        for _, original in pairs(scan.names) do
            if snapshot.members[original.name] == nil then
                return nil, 'LR_EXPORT_SOURCE_CHANGED', 'LR_EXPORT_SOURCE_DISK_MEMBERS_CHANGED'
            end
        end
    end

    local read, entries, metadataCode = LrTasks.pcall(exportPhotoMetadata, catalog, sourceFolder, selectedPhotos, selected, selectedMetadata)
    if not read or not entries then return nil, metadataCode or 'LR_EXPORT_FOLDER_METADATA_FAILED' end
    local matched, metadataError = applyExportMetadata(scan, Catalog.pathKey(sourceFolder), entries, auto)
    if not matched then return nil, metadataError end
    local inferImport = auto and Catalog.partialImport(matched, scan.count)

    local keys = {}
    for key in pairs(scan.names) do keys[#keys + 1] = key end
    table.sort(keys)
    local records = {}
    for _, key in ipairs(keys) do
        local original = scan.names[key]
        if not validName(original.name) then return nil, 'LR_SELECTION_INVALID_PATH' end
        local listed = original.listed == true
        if (snapshot and snapshot.members[original.name] ~= listed) or (original.selected and not listed) then
            return nil, 'LR_EXPORT_SOURCE_CHANGED', 'LR_EXPORT_SOURCE_CATALOG_MEMBERS_CHANGED'
        end
        original.listed = nil
        original.selected = original.selected == true
        if inferImport then
            -- A matched original has a rating of 0..5, including unrated photos.
            -- Explicit false clears a former match without inventing a reject flag.
            original.ai = original.rating ~= nil
        elseif aiSource == 'flags' and (original.flag == 1 or original.flag == -1) then
            original.ai = original.flag == 1
        elseif aiSource == 'import' and original.rating ~= nil then
            original.ai = true
        end
        records[#records + 1] = original
    end
    local source = 'preserved'
    if inferImport then
        source = 'partial_import'
    elseif aiSource == 'flags' then
        source = 'flags'
    elseif aiSource == 'import' then
        source = 'catalog_import'
    end
    return records, nil, source
end

return Catalog
