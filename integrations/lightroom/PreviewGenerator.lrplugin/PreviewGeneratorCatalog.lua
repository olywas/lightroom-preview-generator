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

local function supportedFile(name)
    return supported[LrPathUtils.extension(name):lower()]
end

function Catalog.pathKey(path)
    return LrStringUtils.lower((path:gsub('/', '\\'):gsub('\\+$', '')))
end

local function photoPath(path)
    if type(path) ~= 'string' or not LrPathUtils.isAbsolute(path) then return nil end
    local parent, name = LrPathUtils.parent(path), LrPathUtils.leafName(path)
    if not parent or parent == '' or not name or name == '' or name:find('[%z\1-\31:/\\]') then return nil end
    return parent, name
end

local function photoRating(item)
    local rating = item.rating
    if rating == nil then return 0 end
    if type(rating) == 'number' and rating >= 0 and rating <= 5 and rating % 1 == 0 then return rating end
end

local metadataKeys = { 'path', 'rating', 'isVirtualCopy' }

local function folderRatings(catalog, folder, folderKey, originals, selectedNames)
    local catalogFolder = catalog.getFolderByPath and catalog:getFolderByPath(folder)
    local photos = catalogFolder and catalogFolder.getPhotos and catalogFolder:getPhotos(false)
    if not photos then return nil end
    if #photos == 0 then return {}, 0 end

    local metadata = catalog:batchGetRawMetadata(photos, metadataKeys)
    local available, included = {}, {}
    local rated = 0
    for _, photo in ipairs(photos) do
        local item = metadata[photo]
        if item and item.isVirtualCopy == false then
            local parent, name = photoPath(item.path)
            if parent and Catalog.pathKey(parent) == folderKey then
                local key = LrStringUtils.lower(name)
                local original = originals[key]
                local rating = photoRating(item)
                if original and not selectedNames[key] and not included[key] and rating then
                    included[key] = true
                    if rating > 0 then rated = rated + 1 end
                    available[#available + 1] = { name = original, rating = rating, selected = false }
                end
            end
        end
    end
    return available, rated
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
        local parent, name = photoPath(item.path)
        if not parent then return nil, 'LR_SELECTION_INVALID_PATH' end
        local key = Catalog.pathKey(parent)
        if folderKey and key ~= folderKey then return nil, 'LR_SELECTION_MIXED_FOLDERS' end
        folder, folderKey = folder or parent, key
        if not supportedFile(name) then return nil, 'LR_SELECTION_SOURCE_UNSUPPORTED' end

        local nameKey = LrStringUtils.lower(name)
        if names[nameKey] then return nil, 'LR_SELECTION_DUPLICATE_NAME' end
        names[nameKey] = true

        local rating = photoRating(item)
        if not rating then return nil, 'LR_SELECTION_INVALID_RATING' end
        if rating > 0 then rated = rated + 1 end
        records[#records + 1] = { key = nameKey, rating = rating, selected = true }
    end
    if not includesActive or catalog:getTargetPhoto() ~= active then return nil, 'LR_SELECTION_CHANGED' end
    if LrFileUtils.exists(folder) ~= 'directory' then return nil, 'LR_SELECTION_FOLDER_UNAVAILABLE' end

    local originalCount = 0
    local originals = {}
    local duplicate = false
    for path in LrFileUtils.files(folder) do
        local name = LrPathUtils.leafName(path)
        if supportedFile(name) then
            local key = LrStringUtils.lower(name)
            if originals[key] then duplicate = true end
            originals[key] = name
            originalCount = originalCount + 1
        end
    end
    if duplicate then return nil, 'LR_SELECTION_DUPLICATE_NAME' end
    for _, record in ipairs(records) do
        local original = originals[record.key]
        if not original then return nil, 'LR_SELECTION_SOURCE_MISSING' end
        record.name = original
        record.key = nil
    end

    local selectedCount = #records
    local read, extra, extraRated = LrTasks.pcall(folderRatings, catalog, folder, folderKey, originals, names)
    local folderRatingsAvailable = read and extra ~= nil
    if folderRatingsAvailable then
        for _, record in ipairs(extra) do records[#records + 1] = record end
        rated = rated + extraRated
    end

    return {
        folder = folder,
        originalCount = originalCount,
        selectedCount = selectedCount,
        rated = rated,
        folderRatingsAvailable = folderRatingsAvailable,
        photos = records,
    }
end

return Catalog
