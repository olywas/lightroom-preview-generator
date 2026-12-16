-- The dialog's counters are advisory. Each export reads the current catalog and files.
local LrDate = import 'LrDate'
local LrDialogs = import 'LrDialogs'
local LrPathUtils = import 'LrPathUtils'
local LrTasks = import 'LrTasks'
local LrView = import 'LrView'
local Catalog = require 'PreviewGeneratorCatalog'
local Diagnostics = require 'PreviewGeneratorDiagnostics'
local Strings = require 'PreviewGeneratorStrings'
local Worker = require 'PreviewGeneratorWorker'
local Panel = { defaultScope = 'source', folderCopyScope = 'folder_copy' }
local sessions = setmetatable({}, { __mode = 'k' })
local confirmed = {}
local snapshotLifetime = 120
local bind = LrView.bind

local copy = {
    pl = {
        titles = { 'Zdjęcia na dysku', 'W katalogu', 'Z gwiazdkami', 'Preselekcja AI', 'Podglądy WebP' },
        inventory = 'Elementy: %s    Foldery: %s    XMP: %s    Inne pliki: %s',
        context = 'Zaznaczone w Lightroomie: %s    Poza katalogiem: %s    Odrzucone: %s',
        rejected = 'Flaga odrzucenia', automatic = 'Auto z katalogu',
        importNote = 'AI według importu do katalogu',
        fullNote = 'Pełny import. Zachowuję oznaczenia.',
        partial = 'Niepełny odczyt folderu. Sprawdź połączenie i kliknij „Odśwież”.',
        scope = 'Podglądy WebP', all = 'Cały folder z kopiami', only = 'Zaznaczone z kopiami',
        atSource = 'U źródła, bez kopii', directory = 'Folder WebP',
        sourceMessage = 'WebP dla wszystkich zdjęć z tego folderu. Oryginały pozostają na miejscu.',
        sourceMixed = 'Zaznacz zdjęcia tylko z jednego folderu.',
        sourceOutputHint = 'Zmiana ocen odświeża tylko JSON.',
        folderMessage = 'Kopie oryginałów: %d. WebP także dla niezaznaczonych i odrzuconych.',
        folderBlocked = 'W folderze są odrzucone zdjęcia. Wybierz inny zakres lub wyłącz blokadę.',
        mixed = 'Wybierz jeden folder albo tryb „Zaznaczone z kopiami”.',
        loading = 'Liczę zdjęcia…', readError = 'Brak pełnych danych. Sprawdź dostęp i odśwież.',
        selected = 'Zaznaczono do eksportu: %d', invalid = 'Sprawdź formaty i kopie wirtualne w zaznaczeniu.',
        blocked = 'Eksport zatrzymany. W zaznaczeniu są odrzucone zdjęcia.',
        flagsMissing = 'Nie można sprawdzić wszystkich flag w zaznaczeniu.',
        quality = 'Jakość WebP', protection = 'Zatrzymaj przy odrzuconych',
        source = 'Źródło AI', keep = 'Zachowaj oznaczenia', flags = 'Użyj flag wyboru',
        imported = 'Import po preselekcji AI',
        sourceHint = 'Wybierz źródło preselekcji zapisywanej w indeksie.',
        aiHints = {
            auto = 'Przy częściowym imporcie zakładam, że zdjęcia z tego folderu w katalogu przeszły preselekcję AI. Przy pełnym imporcie zachowuję zapisane oznaczenia.',
            import = 'Preselekcja obejmuje wszystkie zdjęcia z tego folderu w katalogu, niezależnie od bieżącego zaznaczenia.',
            flags = 'Preselekcja obejmuje zdjęcia z flagą wyboru w Lightroomie.',
            keep = 'Zachowuję zapisane oznaczenia AI dla tych samych plików.',
        },
        details = 'Szczegóły', refresh = 'Odśwież', logs = 'Otwórz logi',
        output = 'Zapis', later = 'Folder wybierzesz po kliknięciu „Eksportuj”', original = 'Folder źródłowy',
        hint = 'Jeden plik JSON. Bez nadpisywania oryginałów.',
        files = 'Wszystkie pliki bez podfolderów', other = 'Inne', catalog = 'W katalogu / zdjęcia na dysku',
        folder = 'Źródło', selectedStars = 'Z gwiazdkami w zaznaczeniu', picks = 'Z flagą wyboru',
        info = 'Gwiazdki i odrzucenia dotyczą zdjęć w Lightroomie. Liczba WebP zależy od zaznaczenia.',
        sourceInfo = 'Gwiazdki i odrzucenia dotyczą zdjęć w Lightroomie. WebP obejmuje wszystkie obsługiwane pliki z folderu.',
        incomplete = '≥ oznacza dolną granicę, a — brak danych.',
    },
    en = {
        titles = { 'Photos on disk', 'In catalog', 'Starred', 'AI shortlist', 'WebP previews' },
        inventory = 'Items: %s    Folders: %s    XMP: %s    Other files: %s',
        context = 'Selected in Lightroom: %s    Outside catalog: %s    Rejected: %s',
        rejected = 'Rejected flag', automatic = 'Auto from catalog',
        importNote = 'AI based on catalog import',
        fullNote = 'Full import. Keeping existing marks.',
        partial = 'Incomplete folder listing. Check your connection and click Refresh.',
        scope = 'WebP previews', all = 'Entire folder + copies', only = 'Selected + copies',
        atSource = 'At source, no copies', directory = 'WebP folder',
        sourceMessage = 'WebP for all photos in this folder. Your originals stay in place.',
        sourceMixed = 'Select photos from one folder.',
        sourceOutputHint = 'Rating changes update the JSON only.',
        folderMessage = 'Original copies: %d. WebP includes unselected and rejected photos.',
        folderBlocked = 'Folder contains rejected photos. Change the scope or disable the check.',
        mixed = 'Choose one folder or switch to Selected + copies.',
        loading = 'Counting photos…', readError = 'Incomplete counts. Check access and refresh.',
        selected = 'Selected for export: %d', invalid = 'Check file types and virtual copies in your selection.',
        blocked = 'Export stopped. Your selection includes rejected photos.',
        flagsMissing = 'Some flags are unavailable for this selection.',
        quality = 'WebP quality', protection = 'Stop if rejected photos are selected',
        source = 'AI source', keep = 'Keep existing marks', flags = 'Use pick flags',
        imported = 'AI shortlist imported',
        sourceHint = 'Choose the source of the shortlist saved in the index.',
        aiHints = {
            auto = 'For a partial import, photos from this folder in the catalog are assumed to be AI picks. A full import keeps existing marks.',
            import = 'The shortlist includes all photos from this folder in the catalog, regardless of the current selection.',
            flags = 'The shortlist includes photos flagged as picks in Lightroom.',
            keep = 'Keep existing AI marks for the same files.',
        },
        details = 'Details', refresh = 'Refresh', logs = 'Open logs',
        output = 'Save to', later = 'Choose a folder after clicking Export', original = 'Source folder',
        hint = 'One JSON file. Originals are never overwritten.',
        files = 'All files excluding subfolders', other = 'Other', catalog = 'In catalog / photos on disk',
        folder = 'Source', selectedStars = 'Starred in selection', picks = 'Flagged picks',
        info = 'Stars and rejects refer to photos in Lightroom. The selection determines the WebP count.',
        sourceInfo = 'Stars and rejects refer to photos in Lightroom. WebP previews cover all supported files in the folder.',
        incomplete = '≥ indicates a lower bound. — means unavailable.',
    },
}

function Panel.quality(s)
    if s.previewQuality == nil then return 80 end
    local q = tonumber(s.previewQuality)
    if q and q >= 1 and q <= 100 and q % 1 == 0 then return q end
end

local defaultDirectory = '.previews-local'
function Panel.isSource(s)
    return s.previewScope == nil or s.previewScope == Panel.defaultScope
end

function Panel.isFolderCopy(s)
    return s.previewScope == Panel.folderCopyScope or s.previewScope == 'folder'
end

local function destinationKey(path)
    if type(path) == 'string' and LrPathUtils.isAbsolute(path) then
        return Catalog.pathKey(LrPathUtils.standardizePath(path))
    end
end

local function tempKey()
    return destinationKey(LrPathUtils.getStandardFilePath('temp'))
end

function Panel.isTemporaryDestination(path)
    local key, temporary = destinationKey(path), tempKey()
    return key and temporary and (key == temporary or key:sub(1, #temporary + 1) == temporary .. '\\')
end

function Panel.previewDirectory(s)
    local name = s.previewDirectory
    if name == nil or name == '' or name == defaultDirectory then return defaultDirectory end
    if type(name) ~= 'string' then return nil end
    local suffix = name:match('^%.previews%-local%-([a-z0-9][a-z0-9_%-]*)$')
    if suffix and #suffix <= 32 then return name end
end

local function destination(s, t, stats)
    if Panel.isSource(s) then
        local source = stats and #stats.folders == 1 and stats.folders[1] or t.original
        local name = Panel.previewDirectory(s)
        return name and LrPathUtils.child(source, name) or '—'
    end
    local mode = s.LR_export_destinationType
    local base = mode == 'specificFolder' and s.LR_export_destinationPathPrefix
    if mode == 'sourceFolder' then base = t.original end
    if not base or base == '' then base = t.later end
    local sub = s.LR_export_destinationPathSuffix
    if s.LR_export_useSubfolder and sub and sub ~= '' then base = LrPathUtils.child(base, sub) end
    return LrPathUtils.child(base, defaultDirectory)
end

local function count(n, status)
    if status == 'unavailable' or not n then return '—' end
    if status == 'partial' then return n > 0 and '≥' .. n or '—' end
    return tostring(n)
end

local function details(s, t, a)
    local other = {}
    for ext, n in pairs(a.otherExtensions) do
        other[#other + 1] = (ext ~= '' and ext:upper() or '—') .. ' ' .. n
    end
    table.sort(other)
    local function disk(n) return count(n, a.diskStatus) end
    local function library(n) return count(n, a.ratingsStatus or a.catalogStatus) end
    local stars = {}
    for i, n in ipairs(a.ratings) do stars[i] = i .. '★  ' .. library(n) end
    return table.concat({
        t.folder .. '\n' .. table.concat(a.folders, '\n'),
        s.pgInventory, t.files .. '  ' .. disk(a.fileCount),
        'RAW  ' .. disk(a.rawCount) .. '     JPEG  ' .. disk(a.jpegCount) .. '     XMP  ' .. disk(a.xmpCount)
            .. '     ' .. t.other .. '  ' .. disk(a.otherCount),
        table.concat(other, '    '),
        t.catalog .. '  ' .. s.pgCatalog .. ' / ' .. disk(a.originalCount),
        t.picks .. '  ' .. count(a.pickedCount, a.flagsStatus or a.catalogStatus)
            .. '     ' .. t.rejected .. '  ' .. s.pgRejected,
        s.pgContext,
        table.concat(stars, '     '),
        t.selected:format(a.selectedCount) .. '     ' .. t.selectedStars .. '  ' .. count(a.selectedRatedCount, a.selectionStatus),
        Panel.isSource(s) and t.sourceInfo or t.info, t.incomplete, t.output .. '  ' .. s.pgPath,
    }, '\n')
end

local function update(s, state)
    local t, a = state.text, state.stats
    local atSource = Panel.isSource(s)
    local validation = atSource and not Panel.previewDirectory(s) and state.strings.LR_EXPORT_PREVIEW_DIRECTORY_INVALID
    s.pgAtSource = atSource
    s.pgCopies = not atSource
    local pathIssue = a and (atSource or Panel.isFolderCopy(s))
        and a.catalogError == 'LR_EXPORT_FOLDER_PATH_MISMATCH'
    if pathIssue then validation = state.strings[a.catalogError] end
    if not atSource and s.LR_export_destinationType == 'specificFolder'
        and Panel.isTemporaryDestination(s.LR_export_destinationPathPrefix) then
        validation = state.strings.LR_EXPORT_INVALID_DESTINATION
    end
    if WIN_ENV then s.LR_cantExportBecause = validation or nil end
    s.pgHint = atSource and t.sourceOutputHint or t.hint
    local ai = Catalog.aiMode(s.pgAI)
    s.pgAIHint = t.aiHints[ai] or t.sourceHint
    local q = Panel.quality(s)
    s.pgPercent = q and q .. '%' or '—'
    s.pgPath = destination(s, t, a)
    s.pgPhotos, s.pgPicked, s.pgRated, s.pgRejected, s.pgWebP = '—', '—', '—', '—', '—'
    s.pgMessage = state.loading and t.loading or t.readError
    s.pgDetails = s.pgMessage
    s.pgCatalog, s.pgInventory, s.pgContext = '—', '', ''
    s.pgAINote = ''
    s.pgAIEnabled = not pathIssue and (atSource or Panel.isFolderCopy(s))
    if not a then
        if not state.loading and state.issue then
            s.pgDetails = s.pgDetails .. '\n\n' .. state.issue .. '  ' .. (state.incident or '—')
        end
        return
    end
    s.pgPhotos = count(a.originalCount, a.diskStatus)
    local membership = a.membershipStatus or a.catalogStatus
    local flags = a.flagsStatus or a.catalogStatus
    s.pgCatalog = count(a.catalogCount, membership)
    s.pgRated = count(a.ratedCount, a.ratingsStatus or a.catalogStatus)
    s.pgRejected = count(a.rejectedCount, flags)
    local comparable = a.diskStatus == 'complete' and membership == 'complete'
    local outside = comparable and a.originalCount - a.catalogCount
    s.pgContext = t.context:format(a.selectedCount, outside or '—', s.pgRejected)
    s.pgInventory = (a.entryError or a.diskStatus ~= 'complete') and t.partial or t.inventory:format(
        count(a.entryCount, a.entryStatus), count(a.folderCount, a.entryStatus),
        count(a.xmpCount, a.diskStatus), count(a.otherCount, a.diskStatus))
    -- In the partial-import workflow catalog membership defines the AI set.
    -- This is independent of the filmstrip selection, stars and pick flags.
    if s.pgAIEnabled and #a.folders == 1 then
        if ai == 'flags' then
            s.pgPicked = count(a.pickedCount, flags)
        elseif ai == 'import' then
            s.pgPicked = s.pgCatalog
            if s.pgPicked ~= '—' then s.pgAINote = t.importNote end
        elseif ai == 'auto' and comparable and a.entryStatus == 'complete' and a.selectionStatus == 'complete'
            and not a.entryError and a.catalogCount > 0
            and a.selectedVirtualCount + a.selectedUnknownCount == 0 then
            if Catalog.partialImport(a.catalogCount, a.originalCount) then
                s.pgPicked = s.pgCatalog
                s.pgAINote = t.importNote
            elseif outside == 0 then
                s.pgAINote = t.fullNote
            end
        end
    end
    s.pgDetails = details(s, t, a)
    if state.issue then
        local explanation = state.strings[state.issue] or t.readError
        s.pgDetails = s.pgDetails .. '\n\n' .. explanation .. '\n' .. state.issue .. '  ' .. (state.incident or '—')
    end
    if Panel.isFolderCopy(s) or atSource then
        if validation then
            s.pgMessage, s.pgWebP = validation, '0'
        elseif #a.folders > 1 then
            s.pgMessage, s.pgWebP = atSource and t.sourceMixed or t.mixed, '0'
        elseif a.diskStatus ~= 'complete' or a.selectionStatus ~= 'complete' then
            s.pgMessage = t.readError
        elseif a.selectedVirtualCount + a.selectedUnknownCount > 0 then
            s.pgMessage, s.pgWebP = t.invalid, '0'
        elseif not atSource and s.stopOnReject and a.rejectedCount > 0 then
            s.pgMessage, s.pgWebP = t.folderBlocked, '0'
        elseif not atSource and s.stopOnReject and (flags ~= 'complete' or a.unknownFlags) then
            s.pgMessage = t.flagsMissing
        else
            s.pgMessage, s.pgWebP = atSource and t.sourceMessage or t.folderMessage:format(a.selectedCount),
                tostring(a.originalCount)
        end
    elseif s.stopOnReject and (a.selectedRejectedCount or 0) > 0 then
        s.pgMessage, s.pgWebP = t.blocked, '0'
    elseif s.stopOnReject and a.unknownFlags then
        s.pgMessage, s.pgWebP = t.flagsMissing, '0'
    elseif a.selectionStatus ~= 'complete' or a.selectedVirtualCount + a.selectedUnknownCount > 0 then
        s.pgMessage = t.invalid
    else
        s.pgMessage, s.pgWebP = t.selected:format(a.selectedCount), tostring(a.selectedCount)
        if a.diskStatus ~= 'complete' or a.catalogStatus ~= 'complete' then s.pgMessage = t.readError end
    end
end

local function refresh(s, state)
    if state.loading or sessions[s] ~= state then return end
    state.snapshot, s.pgSourceTicket = nil, ''
    state.loading, state.stats, s.pgReady = true, nil, false
    update(s, state)
    LrTasks.startAsyncTask(function()
        if sessions[s] ~= state then return end
        local id, start = Worker.newId(), LrDate.currentTime()
        local ok, a, code, snapshot = LrTasks.pcall(Catalog.exportStats)
        if not ok then a, code = nil, 'LR_EXPORT_STATS_SELECTION_READ_FAILED' end
        local elapsed = (LrDate.currentTime() - start) * 1000
        local issue = code or (a and (a.selectionError or a.diskError or a.entryError or a.catalogError))
        Diagnostics.log(id, 'statistics', issue or 'LR_EXPORT_STATS_DONE', elapsed, a)
        if sessions[s] ~= state then return end
        state.loading, state.stats, s.pgReady = false, a, true
        state.issue, state.incident = issue, id
        if id and snapshot then state.snapshot, s.pgSourceTicket = snapshot, id end
        update(s, state)
    end, 'Preview Generator statistics')
end

local destinationFields = {
    'LR_export_destinationType', 'LR_export_destinationPathPrefix', 'LR_export_useSubfolder', 'LR_export_destinationPathSuffix',
}
local observed = { 'pgAI', 'previewScope', 'stopOnReject', 'previewQuality', 'previewDirectory', unpack(destinationFields) }

local sourceDestination = { LR_export_destinationType = 'sourceFolder', LR_export_useSubfolder = false }
local chooseCopyDestination = { LR_export_destinationType = 'chooseLater', LR_export_useSubfolder = false }

local function applyDestination(s, values)
    for _, key in ipairs(destinationFields) do
        if s[key] ~= values[key] then s[key] = values[key] end
    end
end

local function rememberCopyDestination(s, state)
    local saved = state.copyDestination or {}
    for _, key in ipairs(destinationFields) do
        -- Presets can set Lightroom's destination fields before setting previewScope.
        if not state.copyDestination then
            saved[key] = s[key]
        elseif s[key] ~= sourceDestination[key] then
            if not state.loadedDestination then
                state.loadedDestination = { LR_export_destinationType = 'sourceFolder', LR_export_useSubfolder = false }
            end
            state.loadedDestination[key], saved[key] = s[key], s[key]
        end
    end
    state.copyDestination = saved
end

local function migrateLegacyDestination(s)
    if s.previewScope ~= 'folder' then return end
    local mode = s.LR_export_destinationType
    if mode == 'chooseLater' or (mode == 'sourceFolder' and not s.LR_export_useSubfolder) then
        s.previewScope = Panel.defaultScope
        return
    end
    if mode == 'specificFolder' and not s.LR_export_useSubfolder then
        local path = destinationKey(s.LR_export_destinationPathPrefix)
        if path and path == tempKey() then
            s.previewScope = Panel.defaultScope
            return
        end
    end
    s.previewScope = Panel.folderCopyScope
end

local function syncDestination(s, state, finalizeLegacy)
    if state.syncing then return end
    state.syncing = true
    if not Panel.isSource(s) and state.copyDestination then
        if s.LR_export_destinationType == 'sourceFolder' and not s.LR_export_useSubfolder then
            rememberCopyDestination(s, state)
            if s.previewScope == 'folder' then
                applyDestination(s, state.loadedDestination or sourceDestination)
            else
                local saved = state.copyDestination
                local mode, path = saved.LR_export_destinationType, saved.LR_export_destinationPathPrefix
                if not mode or mode == 'tempFolder' or (mode == 'sourceFolder' and not saved.LR_export_useSubfolder)
                    or (mode == 'specificFolder' and (not destinationKey(path) or Panel.isTemporaryDestination(path))) then
                    saved = chooseCopyDestination
                end
                applyDestination(s, saved)
            end
        end
        state.copyDestination, state.loadedDestination = nil, nil
    end
    if finalizeLegacy then migrateLegacyDestination(s) end
    if Panel.isSource(s) then
        rememberCopyDestination(s, state)
        applyDestination(s, sourceDestination)
    end
    -- An ORIGINAL with the same name already exists at source. Keep Lightroom
    -- from dropping it before we can call skipRender. Copies still skip collisions.
    s.LR_collisionHandling = Panel.isSource(s) and 'rename' or 'skip'
    state.syncing = false
end

local function finishLoadingLegacyPreset(s, state)
    if s.previewScope ~= 'folder' or state.loadingLegacyPreset then return end
    state.loadingLegacyPreset = true
    -- Let the rest of the preset's native fields arrive before deciding its destination.
    LrTasks.startAsyncTask(function()
        if sessions[s] ~= state then return end
        state.loadingLegacyPreset = false
        syncDestination(s, state, true)
        update(s, state)
    end, 'Preview Generator preset location')
end

function Panel.prepareDestination(s)
    local state = sessions[s]
    if state then
        syncDestination(s, state, true)
    else
        migrateLegacyDestination(s)
        if Panel.isSource(s) then applyDestination(s, sourceDestination) end
        s.LR_collisionHandling = Panel.isSource(s) and 'rename' or 'skip'
    end
end

local function expireSnapshots(now)
    for key, snapshot in pairs(confirmed) do
        if now < snapshot.approved or now - snapshot.approved > snapshotLifetime then
            confirmed[key] = nil
        end
    end
end

function Panel.takeSnapshot(s)
    expireSnapshots(LrDate.currentTime())
    local key = s.pgSourceTicket
    if type(key) ~= 'string' or key == '' then return end
    local snapshot = confirmed[key]
    confirmed[key] = nil
    return snapshot
end

function Panel.finish(s, why)
    local state = sessions[s]
    sessions[s] = nil
    if state then
        for _, name in ipairs(observed) do s:removeObserver(name, state) end
        syncDestination(s, state, true)
        if why == 'ok' and Panel.isSource(s) and state.snapshot and state.incident then
            local now = LrDate.currentTime()
            expireSnapshots(now)
            state.snapshot.approved = now
            confirmed[state.incident] = state.snapshot
            s.pgSourceTicket = state.incident
        else
            s.pgSourceTicket = ''
        end
    end
end

function Panel.start(s)
    Panel.finish(s)
    migrateLegacyDestination(s)
    local lang, strings = Strings.current()
    local state = { text = copy[lang], strings = strings }
    sessions[s] = state
    if s.previewQuality == nil then s.previewQuality = 80 end
    if s.previewScope == nil then s.previewScope = Panel.defaultScope end
    if s.stopOnReject == nil then s.stopOnReject = false end
    if s.previewDirectory == nil then s.previewDirectory = defaultDirectory end
    s.pgAI = Catalog.aiMode(s.pgAI)
    syncDestination(s, state)
    for _, name in ipairs(observed) do
        s:addObserver(name, state, function()
            if sessions[s] == state and not state.syncing then
                -- Lightroom may load a legacy preset after opening the dialog.
                if s.pgAI ~= Catalog.aiMode(s.pgAI) then s.pgAI = Catalog.aiMode(s.pgAI) end
                syncDestination(s, state)
                finishLoadingLegacyPreset(s, state)
                update(s, state)
            end
        end)
    end
    refresh(s, state)
end

function Panel.sections(f, s)
    local state = sessions[s]
    local t = state.text
    local function metric(i, key, width)
        return f:column {
            spacing = 2,
            f:static_text { title = t.titles[i], width = width },
            f:static_text { title = bind(key), width = width, font = '<system/bold>' },
        }
    end
    return { {
        title = 'Preview Generator',
        f:column {
            bind_to_object = s, spacing = f:control_spacing(),
            f:row {
                spacing = 3,
                metric(1, 'pgPhotos', 112), metric(2, 'pgCatalog', 80),
                metric(3, 'pgRated', 94), metric(4, 'pgPicked', 95), metric(5, 'pgWebP', 107),
            },
            f:static_text { title = bind('pgInventory'), width = 498 },
            f:static_text { title = bind('pgContext'), width = 498 },
            f:row {
                spacing = f:control_spacing(),
                f:static_text { title = bind('pgMessage'), width = 384, height_in_lines = 2 },
                f:push_button { title = t.details, action = function()
                    LrDialogs.message(t.details, s.pgDetails, 'info')
                end },
            },
            f:separator { fill_horizontal = 1 },
            f:row {
                spacing = f:control_spacing(),
                f:static_text { title = t.scope, width = 90 },
                f:popup_menu { value = bind('previewScope'), width = 160,
                    items = { { title = t.atSource, value = 'source' }, { title = t.all, value = Panel.folderCopyScope },
                        { title = t.only, value = 'selected' } } },
                f:checkbox { title = t.protection, value = bind('stopOnReject'), enabled = bind('pgCopies') },
            },
            f:row {
                spacing = f:control_spacing(),
                visible = bind('pgAtSource'),
                f:static_text { title = t.directory, width = 90 },
                f:edit_field { value = bind('previewDirectory'), enabled = bind('pgAtSource'), width_in_chars = 38,
                    immediate = true, tooltip = state.strings.LR_EXPORT_PREVIEW_DIRECTORY_INVALID },
            },
            f:row {
                spacing = f:control_spacing(),
                f:static_text { title = t.source, width = 90 },
                f:popup_menu { value = bind('pgAI'), width = 171, enabled = bind('pgAIEnabled'), tooltip = bind('pgAIHint'),
                    items = { { title = t.automatic, value = 'auto' }, { title = t.keep, value = 'keep' },
                        { title = t.imported, value = 'import' },
                        { title = t.flags, value = 'flags' } } },
                f:static_text { title = bind('pgAINote'), width = 220, tooltip = bind('pgAIHint') },
            },
            f:row {
                spacing = f:control_spacing(),
                f:static_text { title = t.quality, width = 92 },
                f:slider { value = bind('previewQuality'), integral = true, min = 1, max = 100, width = 305 },
                f:static_text { title = bind('pgPercent'), width = 53, font = '<system/bold>' },
            },
            f:row {
                spacing = f:control_spacing(),
                f:static_text { title = t.output },
                f:static_text { title = bind('pgPath'), width = 428, truncation = 'middle', tooltip = bind('pgPath') },
            },
            f:row {
                spacing = f:control_spacing(),
                f:static_text { title = bind('pgHint'), width = 284, height_in_lines = 2 },
                f:push_button { title = t.refresh, enabled = bind('pgReady'), action = function() refresh(s, state) end },
                f:push_button { title = t.logs, action = Diagnostics.open },
            },
        },
    } }
end

return Panel
