assert(_VERSION == 'Lua 5.1', 'Export stats require Lua 5.1')

local source = '\\\\NAS\\Sesja & Żuraw'
local second = 'D:\\Drugi folder'
local mapped = 'T:\\Sesja & Żuraw'

local function photo(folder, name, rating, flag, virtual)
    return { path = folder .. '\\' .. name, rating = rating, pickStatus = flag, isVirtualCopy = virtual == true }
end

local function equal(actual, expected, label)
    assert(actual == expected, label .. ': expected ' .. tostring(expected) .. ', got ' .. tostring(actual))
end

local function simulate(options)
    local selection = options.selection
    local catalog = {}
    local scans, reads, yields = {}, {}, 0
    local entryScans, probes = {}, {}
    local foldersRead = {}
    local target = selection[1]

    function catalog:getTargetPhoto()
        if not options.noSelection then return target end
    end

    function catalog:getTargetPhotos()
        assert(not options.noSelection, 'Filmstrip cannot stand in for selection')
        if options.changeSelection then target = {} end
        return selection
    end

    function catalog:batchGetRawMetadata(photos, keys)
        if options.metadataError or (options.folderMetadataError and photos ~= selection) then
            error('synthetic SDK metadata failure')
        end
        local batch = {}
        for _, item in ipairs(photos) do
            reads[item] = (reads[item] or 0) + 1
            if not item.omit then
                batch[item] = {}
                for _, key in ipairs(keys) do batch[item][key] = item[key] end
            end
        end
        return batch
    end

    function catalog:getFolderByPath(path)
        foldersRead[path] = (foldersRead[path] or 0) + 1
        local folderPhotos = options.catalogPhotos and options.catalogPhotos[path]
        if folderPhotos then
            return {
                getPath = function() return options.catalogPaths and options.catalogPaths[path] or path end,
                getPhotos = function(_, includeChildren)
                    equal(includeChildren, false, 'Read only direct catalog photos')
                    return folderPhotos
                end,
            }
        end
    end

    local files = options.files or {}
    local directories = options.directories or {}
    local knownTypes = options.entryTypes or {}
    for folder, names in pairs(directories) do
        for _, name in ipairs(names) do knownTypes[folder .. '\\' .. name] = 'directory' end
    end
    local function list(path, names)
        local index = 0
        return function()
            index = index + 1
            local name = names[index]
            if name == false then error('synthetic iterator failure') end
            if name then return path .. '\\' .. name end
        end
    end
    local modules = {
        LrApplication = { activeCatalog = function() return catalog end },
        LrTasks = { pcall = pcall, yield = function() yields = yields + 1 end },
        LrStringUtils = { lower = string.lower },
        LrPathUtils = {
            isAbsolute = function(path) return path:match('^%a:[/\\]') or path:match('^[/\\][/\\]') end,
            parent = function(path) return path:match('^(.*)[/\\][^/\\]+$') end,
            leafName = function(path) return path:match('[^/\\]+$') end,
            extension = function(name) return name:match('%.([^%.]+)$') or '' end,
        },
        LrFileUtils = {
            exists = function(path)
                probes[path] = (probes[path] or 0) + 1
                if options.disconnectAfterEntries and options.disconnectAfterEntries[path] and entryScans[path] then
                    return false
                end
                return files[path] ~= nil and 'directory' or knownTypes[path] or false
            end,
            files = function(path)
                scans[path] = (scans[path] or 0) + 1
                return list(path, assert(files[path]))
            end,
            directoryEntries = function(path)
                entryScans[path] = (entryScans[path] or 0) + 1
                local override = options.entries and options.entries[path]
                if override then return list(path, override) end
                local names = {}
                for _, name in ipairs(assert(files[path])) do names[#names + 1] = name end
                for _, name in ipairs(directories[path] or {}) do names[#names + 1] = name end
                return list(path, names)
            end,
        },
    }

    local environment = setmetatable({ import = function(name) return assert(modules[name], name) end }, { __index = _G })
    local chunk = assert(loadfile('/PreviewGenerator.lrplugin/PreviewGeneratorCatalog.lua'))
    local implementation = setfenv(chunk, environment)()
    local stats, code
    if options.folderExport then
        assert(type(implementation.folderExport) == 'function', 'Catalog.folderExport should read every supported source original')
        stats, code = implementation.folderExport(catalog, source, selection, options.aiSource, options.selectedMetadata)
    else
        assert(type(implementation.exportStats) == 'function', 'Catalog.exportStats should collect independent export counts')
        stats, code = implementation.exportStats()
    end
    return stats, code, { scans = scans, entryScans = entryScans, probes = probes,
        reads = reads, foldersRead = foldersRead, yields = yields }
end

do
    local selected = photo(mapped, 'A.CR3', 2, 0)
    local sameName = photo(source, 'B.CR3', 4, 1)
    local nested = photo(mapped .. '\\child', 'B.CR3', 5, 1)
    local virtual = photo(source, 'B.CR3', 5, 1, true)
    local stats, code = simulate {
        selection = { selected }, files = { [mapped] = { 'A.CR3', 'B.CR3' } },
        catalogPhotos = { [mapped] = { selected, sameName, nested, virtual } },
    }
    assert(stats, code)
    equal(stats.catalogCount, 1, 'Master under a competing root does not match by basename')
    equal(stats.membershipStatus, 'partial', 'A conflicting master path prevents a complete count')
    equal(stats.catalogError, 'LR_EXPORT_FOLDER_PATH_MISMATCH', 'UNC and mapped drive mismatch code')
    equal(stats.ratings[4], 0, 'No rating from a different root')
    equal(stats.pickedCount, 0, 'No flag from a different root')

    stats, code = simulate {
        selection = { selected }, files = { [mapped] = { 'A.CR3', 'B.CR3' } },
        catalogPhotos = { [mapped] = { selected, nested, virtual } },
    }
    assert(stats, code)
    equal(stats.membershipStatus, 'complete', 'Subfolders and virtual copies have no impact on direct master counts')

    stats, code = simulate {
        selection = { selected }, files = { [mapped] = { 'A.CR3', 'B.CR3' } },
        catalogPhotos = { [mapped] = { selected } }, catalogPaths = { [mapped] = source },
    }
    assert(stats, code)
    equal(stats.catalogError, 'LR_EXPORT_FOLDER_PATH_MISMATCH', 'Catalog folder path must agree with the source')
    equal(stats.membershipStatus, 'partial', 'Matching selected rows remain available with a mismatched catalog folder')

    local unc = photo(source, 'B.CR3', 4, 1)
    local records
    records, code = simulate {
        folderExport = true, selection = { unc }, files = { [source] = { 'A.CR3', 'B.CR3' } },
        catalogPhotos = { [source] = { unc, selected } }, aiSource = 'import',
    }
    equal(records, nil, 'Foreign master must not be used to publish AI marks')
    equal(code, 'LR_EXPORT_FOLDER_PATH_MISMATCH', 'Export reports the conflicting master path')

    records, code = simulate {
        folderExport = true, selection = { unc }, files = { [source] = { 'B.CR3' } },
        catalogPhotos = { [source] = { unc } }, catalogPaths = { [source] = mapped }, aiSource = 'import',
    }
    equal(records, nil, 'Export cannot use a catalog folder under a conflicting root')
    equal(code, 'LR_EXPORT_FOLDER_PATH_MISMATCH', 'Export reports the conflicting catalog folder')
end

do
    local selected = photo(mapped, 'A.CR3', 2, 0)
    local unc = photo(source, 'B.CR3', 4, 1)
    local stats, code, calls = simulate {
        selection = { selected, unc }, files = { [mapped] = { 'A.CR3' }, [source] = { 'B.CR3' } },
        catalogPhotos = { [mapped] = { selected, unc }, [source] = { unc } },
    }
    assert(stats, code)
    equal(stats.catalogError, 'LR_EXPORT_FOLDER_PATH_MISMATCH', 'Selected rows are checked in every folder that reports them')
    equal(stats.catalogCount, 2, 'Each original is counted only in its own folder')
    equal(calls.reads[unc], 1, 'Selected root check reuses the already loaded metadata')
end

do
    local selected = photo(mapped, 'A.CR3', 2, 0)
    local missing = photo(mapped, 'Missing.NEF', 4, -1)
    local stats, code = simulate {
        selection = { selected }, files = { [mapped] = { 'A.CR3' } },
        catalogPhotos = { [mapped] = { selected, missing } },
    }
    assert(stats, code)
    equal(stats.catalogError, 'LR_EXPORT_STATS_CATALOG_FILE_MISSING', 'Missing supported catalog original has a diagnostic')
    equal(stats.membershipStatus, 'partial', 'Missing original prevents a clean reconciliation')
    equal(stats.catalogCount, 1, 'Missing original does not enter the matched count')
    equal(stats.rejectedCount, 0, 'Missing original does not enter flag statistics')

    stats, code = simulate {
        selection = { selected }, files = { [mapped] = { 'A.CR3' } },
        catalogPhotos = { [mapped] = { selected } }, entries = { [mapped] = { false } },
        disconnectAfterEntries = { [mapped] = true },
    }
    assert(stats, code)
    equal(stats.diskError, 'LR_EXPORT_STATS_FOLDER_UNAVAILABLE', 'A disconnected mapped drive invalidates the disk scan')
    equal(stats.diskStatus, 'unavailable', 'No disk counts after the source disconnected')
    equal(stats.originalCount, 0, 'Discard the stale file list from the disconnected folder')
    equal(stats.entryStatus, 'unavailable', 'No entry counts after the source disconnected')
    equal(stats.membershipStatus, 'unavailable', 'No matched count against a disconnected drive')
    equal(stats.selectedCount, 1, 'Current selection survives a lost connection')
end

do
    local files, catalog, selection = { 'note.xmp', 'Thumbs.db', 'README' }, {}, {}
    for i = 1, 442 do
        local name = i .. '.CR3'
        files[#files + 1] = name
        if i <= 396 then
            local item = photo(source, name, i <= 208 and 1 or 0, 0)
            catalog[#catalog + 1] = item
            if i <= 37 then selection[#selection + 1] = item end
        end
    end
    local stats, code = simulate {
        selection = selection, files = { [source] = files }, catalogPhotos = { [source] = catalog },
        directories = { [source] = { '.previews-local' } },
    }
    assert(stats, code)
    equal(stats.entryCount, 446, 'Every immediate disk entry')
    equal(stats.fileCount, 445, 'Photos, sidecar and other files')
    equal(stats.folderCount, 1, 'Direct folder count')
    equal(stats.originalCount, 442, 'Full disk photo set')
    equal(stats.catalogCount, 396, 'Matched catalog originals')
    equal(stats.selectedCount, 37, 'Current selection')
    equal(stats.ratedCount, 208, 'Rated catalog originals')
    equal(stats.rejectedCount, 0, 'No reject flags in the catalog')
    equal(stats.pickedCount, 0, 'No pick flags in the catalog')
    for _, field in ipairs { 'entryStatus', 'membershipStatus', 'ratingsStatus', 'flagsStatus' } do
        equal(stats[field], 'complete', field)
    end
end

do
    local row
    local modules = {
        LrDate = { currentTime = function() return 1 end, timeToPosixDate = function(time) return time end },
        LrDialogs = {}, LrShell = {}, LrTasks = { pcall = pcall },
        LrPathUtils = {
            getStandardFilePath = function() return 'C:\\Test' end,
            isAbsolute = function() return true end,
            child = function(base, child) return base .. '\\' .. child end,
        },
        LrFileUtils = {
            exists = function() return 'directory' end,
            chooseUniqueFileName = function(path) return path end,
            files = function() return function() end end,
        },
    }
    local environment = setmetatable({
        WIN_ENV = true,
        import = function(name) return assert(modules[name], name) end,
        io = { open = function()
            return { write = function(_, body) row = body; return true end, flush = function() return true end }
        end },
    }, { __index = _G })
    environment.require = function(name)
        return setfenv(assert(loadfile('/PreviewGenerator.lrplugin/' .. name .. '.lua')), environment)()
    end
    local diagnostics = environment.require('PreviewGeneratorDiagnostics')
    assert(diagnostics.log(nil, 'statistics', 'LR_EXPORT_STATS_ENTRIES_CHANGED', 10, {
        folderCount = 1, entryCount = 446, entryStatus = 'partial', membershipStatus = 'complete',
        ratingsStatus = 'unavailable', flagsStatus = source, folders = { source },
    }))
    for _, field in ipairs {
        '"folderCount":1', '"entryCount":446', '"entryStatus":"partial"',
        '"membershipStatus":"complete"', '"ratingsStatus":"unavailable"',
    } do
        assert(row:find(field, 1, true), 'Statistics diagnostic is missing ' .. field)
    end
    assert(not row:find('Żuraw', 1, true), 'Statistics diagnostic must omit paths and unexpected status text')
end

do
    local a = photo(source, 'RAW.CR3', 5, 1)
    local duplicate = photo(source:gsub('\\', '/'):gsub('NAS', 'nas'), 'raw.cr3', 5, 1)
    local copy = photo(source, 'RAW.CR3', 4, -1, true)
    local b = photo(source, 'Jpeg.JpG', nil, -1)
    local movie = photo(second, 'CLIP.MP4', 2, 1)
    local c = photo(second, 'Original.dng', 1, 0)
    local d = photo(second, 'B.jpeg', 3, 0)
    local child = photo(second .. '\\child', 'Nested.ARW', 1, 1)
    local stats, code, calls = simulate {
        selection = { a, copy, movie, d },
        files = {
            [source] = { 'RAW.CR3', 'Jpeg.JpG', 'outside.ARW', 'Raw.XMP', '.hidden', 'README' },
            [second] = { 'CLIP.MP4', 'Original.dng', 'B.jpeg', 'Thumbs.db', 'notes.DB' },
        },
        directories = { [source] = { '.previews-local' }, [second] = { 'child', 'Not-a-photo.ARW' } },
        catalogPhotos = { [source] = { a, duplicate, copy, b }, [second] = { movie, c, d, child } },
    }
    assert(stats, code)
    for field, expected in pairs {
        entryCount = 14, folderCount = 3, fileCount = 11, originalCount = 5,
        rawCount = 3, jpegCount = 2, xmpCount = 1, otherCount = 5,
        catalogCount = 4, pickedCount = 1, rejectedCount = 1, ratedCount = 3,
        selectedCount = 4, selectedRatedCount = 4, selectedVirtualCount = 1, selectedUnknownCount = 1,
        diskStatus = 'complete', entryStatus = 'complete', catalogStatus = 'complete', selectionStatus = 'complete',
        membershipStatus = 'complete', ratingsStatus = 'complete', flagsStatus = 'complete',
    } do equal(stats[field], expected, field) end
    equal(#stats.folders, 2, 'Source folder count')
    equal(stats.folders[1], source, 'UNC folder name')
    equal(stats.folders[2], second, 'Second folder name')
    equal(stats.ratings[1], 1, 'One star')
    equal(stats.ratings[2], 0, 'Two stars')
    equal(stats.ratings[3], 1, 'Three stars')
    equal(stats.ratings[4], 0, 'Four stars')
    equal(stats.ratings[5], 1, 'Five stars')
    equal(stats.otherExtensions[''], 1, 'File without extension')
    equal(stats.otherExtensions.mp4, 1, 'Video classification')
    equal(stats.otherExtensions.db, 2, 'Case-insensitive extension counts')
    equal(calls.scans[source], 1, 'One direct scan per folder')
    equal(calls.scans[second], 1, 'One direct scan per folder')
    equal(calls.foldersRead[source], 1, 'One catalog lookup per folder')
    equal(calls.reads[a], 1, 'Selected photo metadata reused')
    equal(calls.reads[d], 1, 'Selected photo metadata reused across folders')
end

do
    local available = photo(source, 'a.raw', 3, 1)
    local unavailable = photo(second, 'b.raw', 1, -1)
    local stats, code = simulate {
        selection = { available, unavailable, { omit = true } },
        files = { [source] = { 'a.raw' } },
        catalogPhotos = { [source] = { available } },
    }
    assert(stats, code)
    for field, expected in pairs {
        fileCount = 1, catalogCount = 1, pickedCount = 1, rejectedCount = 0,
        selectedCount = 3, selectedRatedCount = 2, selectedUnknownCount = 1,
        diskStatus = 'partial', entryStatus = 'partial', catalogStatus = 'partial', selectionStatus = 'partial',
        entryCount = 1, folderCount = 0, membershipStatus = 'partial', ratingsStatus = 'partial', flagsStatus = 'partial',
    } do equal(stats[field], expected, field) end
end

do
    local selected = photo(source, 'a.raw', 2, 1)
    local stats, code = simulate {
        selection = { selected },
        files = { [source] = { 'a.raw', false } },
    }
    assert(stats, code)
    equal(stats.diskStatus, 'unavailable', 'Incomplete enumeration discarded')
    equal(stats.entryStatus, 'unavailable', 'Entry count needs a usable file enumeration')
    equal(stats.catalogStatus, 'unavailable', 'Cannot intersect catalog with unavailable disk scan')
    equal(stats.selectedRatedCount, 1, 'Known selection survives disk failure')
end

do
    local selected = photo(source, 'a.raw', 2, 1)
    for _, case in ipairs {
        { { 'a.raw', 'verified', false }, 0, 'Iterator error discards directory count', 'complete' },
        { { 'a.raw', 'new.raw', 'verified' }, 1, 'New file is not counted as a folder', 'partial' },
        { { 'verified' }, 1, 'File missing from entry iterator marks reconciliation incomplete', 'partial' },
        { { 'a.raw', 'a.raw', 'verified', 'verified' }, 1, 'Repeated entries are counted once', 'partial' },
    } do
        local stats, code = simulate {
            selection = { selected }, files = { [source] = { 'a.raw' } }, catalogPhotos = { [source] = { selected } },
            directories = { [source] = { 'verified' } }, entries = { [source] = case[1] },
            entryTypes = { [source .. '\\new.raw'] = 'file' },
        }
        assert(stats, code)
        equal(stats.entryStatus, 'partial', case[3])
        equal(stats.folderCount, case[2], case[3])
        equal(stats.entryCount, 1 + case[2], case[3])
        equal(stats.diskStatus, case[4], 'An observed listing discrepancy invalidates a complete photo count')
        local expectedError = case[4] == 'complete' and 'LR_EXPORT_STATS_ENTRIES_SCAN_FAILED' or 'LR_EXPORT_STATS_ENTRIES_CHANGED'
        equal(stats.entryError, expectedError, case[3])
        equal(stats.catalogCount, 1, 'Catalog count survives a failed entry enumeration')
    end
    local stats, code = simulate {
        selection = { selected }, files = { [source] = { 'a.raw', 'a.raw' } }, catalogPhotos = { [source] = { selected } },
        entries = { [source] = { 'a.raw' } },
    }
    assert(stats, code)
    equal(stats.fileCount, 1, 'Repeated file enumeration does not inflate the photo count')
    equal(stats.entryStatus, 'partial', 'Repeated file marks reconciliation incomplete')
end

do
    local selected = photo(source, 'a.raw', 2, 1)
    local stats, code = simulate {
        selection = { selected },
        files = { [source] = { 'a.raw', 'b.raw' } },
        catalogPhotos = { [source] = { selected, photo(source, 'b.raw', 1, -1) } },
        folderMetadataError = true,
    }
    assert(stats, code)
    equal(stats.diskStatus, 'complete', 'Catalog failure does not invalidate disk counts')
    equal(stats.catalogStatus, 'partial', 'Report known rows after catalog read failure')
    equal(stats.catalogCount, 1, 'Report selected original known to be present')
    equal(stats.pickedCount, 1, 'Keep known flag after catalog read failure')
end

do
    local neutral = photo(source, 'neutral.raw', nil, 0)
    local noFlagData = photo(source, 'unknown.raw', 4, nil)
    local stats, code = simulate {
        selection = { neutral },
        files = { [source] = { 'neutral.raw', 'unknown.raw' } },
        catalogPhotos = { [source] = { neutral, noFlagData } },
    }
    assert(stats, code)
    equal(stats.catalogStatus, 'partial', 'Unavailable flag is distinct from a known neutral flag')
    equal(stats.catalogError, 'LR_EXPORT_STATS_CATALOG_METADATA_INCOMPLETE', 'Unavailable flag diagnostic')
    equal(stats.catalogCount, 2, 'Missing flag does not hide a matching catalog original')
    equal(stats.membershipStatus, 'complete', 'Unknown flag does not affect catalog membership')
    equal(stats.ratingsStatus, 'complete', 'Unknown flag does not affect star totals')
    equal(stats.flagsStatus, 'partial', 'Known zero flags are a lower bound')
    equal(stats.ratings[4], 1, 'Known rating still counts when a flag is unavailable')
    equal(stats.pickedCount, 0, 'Missing flag does not imply a pick')
    equal(stats.rejectedCount, 0, 'Missing flag does not imply a rejection')
end

do
    local unrated = photo(source, 'rated-unknown.raw', 'invalid', 0)
    local stats, code = simulate {
        selection = { unrated }, files = { [source] = { 'rated-unknown.raw' } }, catalogPhotos = { [source] = { unrated } },
    }
    assert(stats, code)
    equal(stats.membershipStatus, 'complete', 'Invalid rating does not hide catalog membership')
    equal(stats.ratingsStatus, 'unavailable', 'Invalid rating cannot be interpreted as zero stars')
    equal(stats.flagsStatus, 'complete', 'Invalid rating does not affect flags')
end

do
    local selected = photo(source, 'unflagged.raw', 3, nil)
    local stats, code = simulate {
        selection = { selected }, files = { [source] = { 'unflagged.raw' } }, catalogPhotos = { [source] = { selected } },
    }
    assert(stats, code)
    equal(stats.membershipStatus, 'complete', 'Catalog membership is available')
    equal(stats.ratingsStatus, 'complete', 'Rating is available')
    equal(stats.flagsStatus, 'unavailable', 'No known flags cannot establish zero picks or rejects')
end

do
    local selected = photo(source, 'first.raw', nil, 0)
    local names = { 'first.raw' }
    for i = 2, 990 do names[i] = i .. '.raw' end
    for i = 991, 1000 do names[i] = i .. '.xmp' end
    local stats, code, calls = simulate {
        selection = { selected },
        files = { [source] = names },
        directories = { [source] = { '.previews-local' } },
        catalogPhotos = { [source] = { selected } },
    }
    assert(stats, code)
    equal(stats.fileCount, 1000, 'Every immediate disk file')
    equal(stats.entryCount, 1001, 'Complete disk scan with 1000 files and one folder')
    equal(stats.originalCount, 990, 'Every supported disk original')
    equal(stats.xmpCount, 10, 'Sidecars explain the difference')
    equal(stats.catalogCount, 1, 'Catalog only contains the imported photo')
    local probeCount = 0
    for _, count in pairs(calls.probes) do probeCount = probeCount + count end
    equal(probeCount, 3, 'Only the root before and after listing, and the unclassified entry need type probes')
    equal(calls.entryScans[source], 1, 'One direct entry scan per folder')
    assert(calls.yields > 0, 'Large scan should yield to Lightroom')
end

do
    local a = photo(source, 'a.raw', 5, 1)
    local b = photo(source, 'A.raw', 4, 0)
    local ambiguous = photo(source, 'A.RAW', 3, -1)
    local stats, code = simulate {
        selection = { a },
        files = { [source] = { 'a.raw', 'A.raw' } },
        catalogPhotos = { [source] = { a, b, ambiguous } },
    }
    assert(stats, code)
    equal(stats.catalogCount, 2, 'Case-sensitive names can be separate originals on network storage')
    equal(stats.pickedCount, 1, 'Known exact match counted once')
    equal(stats.rejectedCount, 0, 'Ambiguous case-insensitive match cannot assign a flag')
    equal(stats.catalogStatus, 'partial', 'Ambiguous catalog path is reported')
end

do
    local selection = { photo(source, 'a.raw', 2, 1) }
    local stats, code = simulate { selection = selection, noSelection = true }
    equal(stats, nil, 'No active photo')
    equal(code, 'LR_SELECTION_EMPTY', 'Empty selection code')
    stats, code = simulate { selection = selection, changeSelection = true }
    equal(stats, nil, 'Selection changed')
    equal(code, 'LR_SELECTION_CHANGED', 'Changed selection code')
    stats, code = simulate { selection = selection, metadataError = true }
    equal(stats, nil, 'Selection metadata unavailable')
    equal(code, 'LR_EXPORT_STATS_SELECTION_READ_FAILED', 'Selection metadata failure code')
end

do
    local selected = photo(source, 'A.CR3', 5, 1)
    local rejected = photo(source, 'Rejected.NEF', 2, -1)
    local virtual = photo(source, 'A.CR3', 1, -1, true)
    local neutral = photo(source, 'Neutral.JPG', nil, 0)
    local noFlagData = photo(source, 'UnknownFlag.RAW', nil, nil)
    local missing = photo(source, 'Missing.ARW', 1, 1)
    local options = {
        folderExport = true, selection = { selected }, selectedMetadata = { [selected] = selected },
        files = { [source] = { 'Rejected.NEF', 'a.xmp', 'Unimported.jpeg', 'A.CR3', 'UnknownFlag.RAW', 'Neutral.JPG' } },
        catalogPhotos = { [source] = { rejected, virtual, neutral, selected, noFlagData, missing } },
        aiSource = 'flags',
    }
    local records, code, calls = simulate(options)
    assert(records, code)
    equal(#records, 5, 'List includes every supported original on disk')
    local expected = {
        { name = 'A.CR3', rating = 5, selected = true, flag = 1, ai = true },
        { name = 'Neutral.JPG', rating = 0, selected = false, flag = 0 },
        { name = 'Rejected.NEF', rating = 2, selected = false, flag = -1, ai = false },
        { name = 'Unimported.jpeg', selected = false },
        { name = 'UnknownFlag.RAW', rating = 0, selected = false },
    }
    for i, record in ipairs(records) do
        for _, name in ipairs { 'name', 'rating', 'selected', 'flag', 'ai' } do
            equal(record[name], expected[i][name], 'Record ' .. i .. ' field ' .. name)
        end
    end
    equal(calls.scans[source], 1, 'One scan per complete folder export')
    equal(calls.reads[selected], nil, 'Reuse metadata from initial rendition plan')
    equal(calls.reads[rejected], 1, 'Read other catalog metadata once')

    options.selectedMetadata = nil
    options.aiSource = 'import'
    records, code, calls = simulate(options)
    assert(records, code)
    equal(calls.reads[selected], 1, 'Read selected metadata only once in the union')
    equal(records[3].ai, true, 'An imported photo can have a later reject flag')
    equal(records[3].flag, -1, 'Import provenance preserves separately recorded flag')
    equal(records[4].ai, nil, 'Unknown files are not treated as AI rejections')

    options.aiSource = 'keep'
    records, code = simulate(options)
    assert(records, code)
    equal(records[1].ai, nil, 'Picked photo has no proven AI decision')
    equal(records[3].ai, nil, 'Rejected photo has no proven AI decision')
    equal(records[3].flag, -1, 'Unknown AI provenance keeps the known flag')
end

do
    local selected = photo(source, 'selected.raw', nil, 0)
    local copy = photo(source, 'selected.raw', 3, 1, true)
    local outside = photo(second, 'selected.raw', 3, 1)
    local unknown = photo(source, 'selected.raw', nil, nil)
    unknown.omit = true
    for _, case in ipairs {
        { { selected }, nil, { selected }, 'LR_SELECTION_FOLDER_UNAVAILABLE' },
        { { selected }, { false }, { selected }, 'LR_SELECTION_FOLDER_SCAN_FAILED' },
        { { selected }, { 'selected.raw', 'Selected.RAW' }, { selected }, 'LR_SELECTION_DUPLICATE_NAME' },
        { { selected }, { 'another.raw' }, { selected }, 'LR_SELECTION_SOURCE_MISSING' },
        { { copy }, { 'selected.raw' }, { selected, copy }, 'LR_SELECTION_VIRTUAL_COPY' },
        { { outside }, { 'selected.raw' }, { selected }, 'LR_SELECTION_MIXED_FOLDERS' },
        { { selected }, { 'selected.raw' }, nil, 'LR_EXPORT_FOLDER_METADATA_FAILED' },
        { { selected }, { 'selected.raw' }, { selected, unknown }, 'LR_EXPORT_FOLDER_METADATA_FAILED' },
    } do
        local records, code = simulate {
            folderExport = true, selection = case[1], files = { [source] = case[2] }, catalogPhotos = { [source] = case[3] },
        }
        equal(records, nil, 'Invalid export plan never returns a subset')
        equal(code, case[4], 'Complete folder error code')
    end
end

print('OK: disk, catalog and selection export counts and complete source folder (Lua 5.1)')
