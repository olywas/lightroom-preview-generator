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

local function scanFolder(folder)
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

return Catalog
