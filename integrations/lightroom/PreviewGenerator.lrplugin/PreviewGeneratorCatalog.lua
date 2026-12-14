local LrApplication = import 'LrApplication'
local LrFileUtils = import 'LrFileUtils'
local LrPathUtils = import 'LrPathUtils'
local LrStringUtils = import 'LrStringUtils'
local LrTasks = import 'LrTasks'

local Catalog = {}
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

local metadataKeys = { 'path', 'rating', 'isVirtualCopy' }

local function scanFolder(folder, yieldDuringScan)
    local scan = { count = 0, unsupported = 0, names = {}, paths = {} }
    for path in LrFileUtils.files(folder) do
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
    if Catalog.pathKey(parent) ~= folderKey then return nil, true end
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
                    available[#available + 1] = { name = original.name, rating = rating, selected = false }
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
        records[#records + 1] = { key = nameKey, rating = rating, selected = true }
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

local exportMetadataKeys = { 'path', 'rating', 'isVirtualCopy', 'pickStatus' }
local diskCountKeys = { 'rawCount', 'jpegCount', 'xmpCount', 'otherCount' }

local function scanExportFolder(folder)
    if LrFileUtils.exists(folder) ~= 'directory' then return nil, 'LR_EXPORT_STATS_FOLDER_UNAVAILABLE' end
    local scan = { exact = {}, folded = {}, otherExtensions = {} }
    for _, key in ipairs(diskCountKeys) do scan[key] = 0 end
    local filesSeen = 0
    for path in LrFileUtils.files(folder) do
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
        filesSeen = filesSeen + 1
        if filesSeen % 256 == 0 then LrTasks.yield() end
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

local function countCatalogOriginal(stats, scan, item, name)
    if type(item) ~= 'table' or type(item.isVirtualCopy) ~= 'boolean' then return false end
    if item.isVirtualCopy then return true end
    if not name then return false end
    local original = scan.exact[name] or scan.folded[LrStringUtils.lower(name)]
    if original == nil then return true end -- Offline or unsupported catalog entry.
    if original == false then return false end

    if not original.inCatalog then
        original.inCatalog = true
        stats.catalogCount = stats.catalogCount + 1
    end
    local flag = item.pickStatus
    local flagValid = flag == 1 or flag == -1 or flag == 0
    if flagValid and original.flag == nil then
        original.flag = flag
        if flag == 1 then stats.pickedCount = stats.pickedCount + 1 end
        if flag == -1 then stats.rejectedCount = stats.rejectedCount + 1 end
    end
    local rating = Catalog.photoRating(item)
    if rating and original.rating == nil then
        original.rating = rating
        if rating > 0 then
            stats.ratings[rating] = stats.ratings[rating] + 1
            stats.ratedCount = stats.ratedCount + 1
        end
    end
    return flagValid and flag == original.flag and rating ~= nil and rating == original.rating
end

local function exportFolderPhotos(catalog, path)
    local folder = catalog:getFolderByPath(path)
    if folder then return folder:getPhotos(false) end
end

local function countFolderCatalog(stats, catalog, folder, scan, processed)
    local read, photos = LrTasks.pcall(exportFolderPhotos, catalog, folder.path)
    if not read or type(photos) ~= 'table' then return false, 'LR_EXPORT_STATS_CATALOG_FOLDER_FAILED' end
    local remaining = {}
    for _, photo in ipairs(photos) do
        if not processed[photo] then
            processed[photo] = true
            remaining[#remaining + 1] = photo
        end
    end
    if #remaining == 0 then return true end

    local loaded, metadata = LrTasks.pcall(catalog.batchGetRawMetadata, catalog, remaining, exportMetadataKeys)
    if not loaded or type(metadata) ~= 'table' then return false, 'LR_EXPORT_STATS_CATALOG_METADATA_FAILED' end
    local code
    for _, photo in ipairs(remaining) do
        local item = metadata[photo]
        if type(item) == 'table' then
            local parent, name = Catalog.photoPath(item.path)
            if not parent or Catalog.pathKey(parent) == folder.key then
                if not countCatalogOriginal(stats, scan, item, name) then
                    code = 'LR_EXPORT_STATS_CATALOG_METADATA_INCOMPLETE'
                end
            end
        else
            code = 'LR_EXPORT_STATS_CATALOG_METADATA_INCOMPLETE'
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
    local processed = {}
    for _, photo in ipairs(selection) do processed[photo] = true end
    if not processed[active] or catalog:getTargetPhoto() ~= active then return nil, 'LR_SELECTION_CHANGED' end
    local metadata = catalog:batchGetRawMetadata(selection, exportMetadataKeys)
    if catalog:getTargetPhoto() ~= active then return nil, 'LR_SELECTION_CHANGED' end
    if type(metadata) ~= 'table' then return nil, 'LR_EXPORT_STATS_SELECTION_READ_FAILED' end

    local stats = {
        folders = {}, otherExtensions = {}, ratings = { 0, 0, 0, 0, 0 },
        rawCount = 0, jpegCount = 0, xmpCount = 0, otherCount = 0, catalogCount = 0,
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
    stats.diskStatus = statsStatus(scanned > 0, not missingPath and scanned == #folders)
    stats.selectionStatus = stats.selectionError and 'partial' or 'complete'

    -- Selected rows still provide a lower bound if the full folder metadata cannot be read.
    for _, record in ipairs(records) do
        local scan = scans[record.key]
        if scan and not countCatalogOriginal(stats, scan, record.item, record.name) then
            stats.catalogError = 'LR_EXPORT_STATS_CATALOG_METADATA_INCOMPLETE'
        end
    end
    local catalogFoldersRead = 0
    for _, folder in ipairs(folders) do
        local scan = scans[folder.key]
        if scan then
            local read, code = countFolderCatalog(stats, catalog, folder, scan, processed)
            if read then catalogFoldersRead = catalogFoldersRead + 1 end
            stats.catalogError = stats.catalogError or code
        end
    end
    stats.catalogStatus = statsStatus(catalogFoldersRead > 0 or stats.catalogCount > 0,
        stats.diskStatus == 'complete' and stats.catalogError == nil)
    return stats
end

-- Call from a Lightroom task. Diagnostics here are independent of Catalog.collect and export renditions.
function Catalog.exportStats()
    local ok, stats, code = LrTasks.pcall(collectExportStats)
    if ok then return stats, code end
    return nil, 'LR_EXPORT_STATS_SELECTION_READ_FAILED'
end

local function scanFolderForExport(folder)
    if LrFileUtils.exists(folder) ~= 'directory' then return nil, 'LR_SELECTION_FOLDER_UNAVAILABLE' end
    return scanFolder(folder, true)
end

local function exportPhotoMetadata(catalog, folder, selection, selected, selectedMetadata)
    local photos = exportFolderPhotos(catalog, folder)
    if type(photos) ~= 'table' then return nil end
    local ordered, known, remaining = {}, {}, {}
    for _, photo in ipairs(selection) do
        ordered[#ordered + 1], known[photo] = photo, true
        if not selectedMetadata then remaining[#remaining + 1] = photo end
    end
    for _, photo in ipairs(photos) do
        if not known[photo] then
            ordered[#ordered + 1], known[photo] = photo, true
            remaining[#remaining + 1] = photo
        end
    end
    local metadata = #remaining == 0 and {} or catalog:batchGetRawMetadata(remaining, exportMetadataKeys)
    if type(metadata) ~= 'table' then return nil end
    local entries = {}
    for _, photo in ipairs(ordered) do
        local item = selectedMetadata and selected[photo] and selectedMetadata[photo] or metadata[photo]
        if type(item) ~= 'table' or type(item.isVirtualCopy) ~= 'boolean' then return nil end
        entries[#entries + 1] = { item = item, selected = selected[photo] == true }
    end
    return entries
end

local function applyExportMetadata(scan, folderKey, entries)
    for _, entry in ipairs(entries) do
        local item, selected = entry.item, entry.selected
        if item.isVirtualCopy then
            if selected then return nil, 'LR_SELECTION_VIRTUAL_COPY' end
        else
            local original, valid = entryForPath(scan, item.path, folderKey)
            if not valid then return nil, 'LR_SELECTION_INVALID_PATH' end
            if not original and selected then
                local parent, name = Catalog.photoPath(item.path)
                if Catalog.pathKey(parent) ~= folderKey then return nil, 'LR_SELECTION_MIXED_FOLDERS' end
                if not Catalog.supportedFile(name) then return nil, 'LR_SELECTION_SOURCE_UNSUPPORTED' end
                return nil, 'LR_SELECTION_SOURCE_MISSING'
            end
            if original then
                if original.selected and selected then return nil, 'LR_SELECTION_DUPLICATE_NAME' end
                local rating = Catalog.photoRating(item)
                if rating == nil then return nil, 'LR_SELECTION_INVALID_RATING' end
                local flag = item.pickStatus
                if flag ~= -1 and flag ~= 0 and flag ~= 1 then flag = nil end
                if (original.rating ~= nil and original.rating ~= rating)
                    or (original.flag ~= nil and flag ~= nil and original.flag ~= flag) then
                    return nil, 'LR_EXPORT_FOLDER_METADATA_FAILED'
                end
                original.rating, original.selected = rating, original.selected or selected
                original.flag = original.flag or flag
            end
        end
    end
    return true
end

-- Uses the render plan's selection, never the active filmstrip. Optional metadata is from that same plan.
function Catalog.folderExport(catalog, sourceFolder, selectedPhotos, aiSource, selectedMetadata)
    if type(selectedPhotos) ~= 'table' or #selectedPhotos == 0 then return nil, 'LR_SELECTION_EMPTY' end
    if type(sourceFolder) ~= 'string' or not LrPathUtils.isAbsolute(sourceFolder) then
        return nil, 'LR_SELECTION_INVALID_PATH'
    end
    local selected = {}
    for _, photo in ipairs(selectedPhotos) do
        if selected[photo] then return nil, 'LR_SELECTION_DUPLICATE_NAME' end
        selected[photo] = true
    end
    local scanned, scan, scanError = LrTasks.pcall(scanFolderForExport, sourceFolder)
    if not scanned then return nil, 'LR_SELECTION_FOLDER_SCAN_FAILED' end
    if not scan then return nil, scanError end
    if scan.duplicate then return nil, 'LR_SELECTION_DUPLICATE_NAME' end

    local read, entries = LrTasks.pcall(exportPhotoMetadata, catalog, sourceFolder, selectedPhotos, selected, selectedMetadata)
    if not read or not entries then return nil, 'LR_EXPORT_FOLDER_METADATA_FAILED' end
    local applied, metadataError = applyExportMetadata(scan, Catalog.pathKey(sourceFolder), entries)
    if not applied then return nil, metadataError end

    local keys = {}
    for key in pairs(scan.names) do keys[#keys + 1] = key end
    table.sort(keys)
    local records = {}
    for _, key in ipairs(keys) do
        local original = scan.names[key]
        if not validName(original.name) then return nil, 'LR_SELECTION_INVALID_PATH' end
        original.selected = original.selected == true
        if aiSource == 'flags' and (original.flag == 1 or original.flag == -1) then
            original.ai = original.flag == 1
        elseif aiSource == 'import' and original.rating ~= nil then
            original.ai = true
        end
        records[#records + 1] = original
    end
    return records
end

return Catalog
