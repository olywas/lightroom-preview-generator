-- The export plan is advisory. Only the rendered files determine the actual job.
local LrDate = import 'LrDate'
local LrDialogs = import 'LrDialogs'
local LrPathUtils = import 'LrPathUtils'
local LrTasks = import 'LrTasks'
local LrView = import 'LrView'
local Catalog = require 'PreviewGeneratorCatalog'
local Diagnostics = require 'PreviewGeneratorDiagnostics'
local Strings = require 'PreviewGeneratorStrings'
local Worker = require 'PreviewGeneratorWorker'
local Panel = {}
local sessions = setmetatable({}, { __mode = 'k' })
local bind = LrView.bind

local copy = {
    pl = {
        titles = { 'W folderze', 'Po selekcji AI', 'Z gwiazdkami', 'Odrzucone', 'Powstanie WebP' },
        scope = 'Podglądy WebP', all = 'Cały folder', only = 'Tylko zaznaczone',
        folderMessage = 'Kopie oryginałów: %d. WebP także dla niezaznaczonych i odrzuconych.',
        folderBlocked = 'W folderze są odrzucone zdjęcia. Wybierz inny zakres lub wyłącz blokadę.',
        mixed = 'Wybierz jeden folder albo zakres „Tylko zaznaczone”.',
        loading = 'Liczę zdjęcia…', readError = 'Brak pełnych danych. Sprawdź dostęp i odśwież.',
        selected = 'Zaznaczono do eksportu: %d', invalid = 'Sprawdź formaty i kopie wirtualne w zaznaczeniu.',
        blocked = 'Eksport zatrzymany. W zaznaczeniu są odrzucone zdjęcia.',
        flagsMissing = 'Nie można sprawdzić wszystkich flag w zaznaczeniu.',
        quality = 'Jakość WebP', protection = 'Zatrzymaj przy odrzuconych',
        source = 'Selekcja AI', unknown = 'Nie określono', flags = 'Flagi po selekcji AI',
        imported = 'Import tylko po selekcji AI',
        sourceHint = 'Wskaż, jak zapisano wybór AI. Ta informacja służy wyłącznie do liczenia.',
        details = 'Szczegóły', refresh = 'Odśwież', logs = 'Otwórz logi',
        output = 'Zapis', later = 'Folder wybierzesz po kliknięciu „Eksportuj”', original = 'Folder źródłowy',
        hint = 'Jeden plik JSON. Bez nadpisywania oryginałów.',
        files = 'Wszystkie pliki bez podfolderów', other = 'Inne', catalog = 'W Lightroomie / zdjęcia na dysku',
        folder = 'Źródło', selectedStars = 'Z gwiazdkami w zaznaczeniu', picks = 'Z flagą wyboru',
        info = 'Gwiazdki i odrzucenia dotyczą zdjęć w Lightroomie. Liczba WebP zależy od zaznaczenia.',
        incomplete = '≥ oznacza dolną granicę, a — brak danych.',
    },
    en = {
        titles = { 'In folder', 'AI selection', 'Starred', 'Rejected', 'WebP to create' },
        scope = 'WebP previews', all = 'Entire folder', only = 'Selected only',
        folderMessage = 'Original copies: %d. WebP includes unselected and rejected photos.',
        folderBlocked = 'Folder contains rejected photos. Change the scope or disable the check.',
        mixed = 'Choose one folder or switch to Selected only.',
        loading = 'Counting photos…', readError = 'Incomplete counts. Check access and refresh.',
        selected = 'Selected for export: %d', invalid = 'Check file types and virtual copies in your selection.',
        blocked = 'Export stopped. Your selection includes rejected photos.',
        flagsMissing = 'Some flags are unavailable for this selection.',
        quality = 'WebP quality', protection = 'Stop if rejected photos are selected',
        source = 'AI selection', unknown = 'Not specified', flags = 'Flags set by AI culling',
        imported = 'Only AI picks imported',
        sourceHint = 'Indicate how AI picks were recorded. This only affects the counter.',
        details = 'Details', refresh = 'Refresh', logs = 'Open logs',
        output = 'Save to', later = 'Choose a folder after clicking Export', original = 'Source folder',
        hint = 'One JSON file. Originals are never overwritten.',
        files = 'All files excluding subfolders', other = 'Other', catalog = 'In Lightroom / photos on disk',
        folder = 'Source', selectedStars = 'Starred in selection', picks = 'Flagged picks',
        info = 'Stars and rejects refer to photos in Lightroom. The selection determines the WebP count.',
        incomplete = '≥ indicates a lower bound. — means unavailable.',
    },
}

function Panel.quality(s)
    if s.previewQuality == nil then return 80 end
    local q = tonumber(s.previewQuality)
    if q and q >= 1 and q <= 100 and q % 1 == 0 then return q end
end

local function destination(s, t)
    local mode = s.LR_export_destinationType
    local base = mode == 'specificFolder' and s.LR_export_destinationPathPrefix
    if mode == 'sourceFolder' then base = t.original end
    if not base or base == '' then base = t.later end
    local sub = s.LR_export_destinationPathSuffix
    if s.LR_export_useSubfolder and sub and sub ~= '' then base = LrPathUtils.child(base, sub) end
    return LrPathUtils.child(base, '.previews-local')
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
    local function library(n) return count(n, a.catalogStatus) end
    local stars = {}
    for i, n in ipairs(a.ratings) do stars[i] = i .. '★  ' .. library(n) end
    return table.concat({
        t.folder .. '\n' .. table.concat(a.folders, '\n'),
        t.files .. '  ' .. disk(a.fileCount),
        'RAW  ' .. disk(a.rawCount) .. '     JPEG  ' .. disk(a.jpegCount) .. '     XMP  ' .. disk(a.xmpCount)
            .. '     ' .. t.other .. '  ' .. disk(a.otherCount),
        table.concat(other, '    '),
        t.catalog .. '  ' .. library(a.catalogCount) .. ' / ' .. disk(a.originalCount),
        t.picks .. '  ' .. library(a.pickedCount) .. '     ' .. t.titles[4] .. '  ' .. library(a.rejectedCount),
        table.concat(stars, '     '),
        t.selected:format(a.selectedCount) .. '     ' .. t.selectedStars .. '  ' .. count(a.selectedRatedCount, a.selectionStatus),
        t.info, t.incomplete, t.output .. '  ' .. s.pgPath,
    }, '\n')
end

local function update(s, state)
    local t, a = state.text, state.stats
    local q = Panel.quality(s)
    s.pgPercent = q and q .. '%' or '—'
    s.pgPath = destination(s, t)
    s.pgPhotos, s.pgPicked, s.pgRated, s.pgRejected, s.pgWebP = '—', '—', '—', '—', '—'
    s.pgMessage = state.loading and t.loading or t.readError
    s.pgDetails = s.pgMessage
    if not a then return end
    s.pgPhotos = count(a.originalCount, a.diskStatus)
    if s.pgAI == 'flags' then s.pgPicked = count(a.pickedCount, a.catalogStatus)
    elseif s.pgAI == 'import' then s.pgPicked = count(a.catalogCount, a.catalogStatus) end
    s.pgRated = count(a.ratedCount, a.catalogStatus)
    s.pgRejected = count(a.rejectedCount, a.catalogStatus)
    s.pgDetails = details(s, t, a)
    if s.previewScope == 'folder' then
        if #a.folders > 1 then
            s.pgMessage, s.pgWebP = t.mixed, '0'
        elseif a.diskStatus ~= 'complete' or a.selectionStatus ~= 'complete' then
            s.pgMessage = t.readError
        elseif a.selectedVirtualCount + a.selectedUnknownCount > 0 then
            s.pgMessage, s.pgWebP = t.invalid, '0'
        elseif s.stopOnReject and a.rejectedCount > 0 then
            s.pgMessage, s.pgWebP = t.folderBlocked, '0'
        elseif s.stopOnReject and (a.catalogStatus ~= 'complete' or a.unknownFlags) then
            s.pgMessage = t.flagsMissing
        else
            s.pgMessage, s.pgWebP = t.folderMessage:format(a.selectedCount), tostring(a.originalCount)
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
    state.loading, state.stats, s.pgReady = true, nil, false
    update(s, state)
    LrTasks.startAsyncTask(function()
        if sessions[s] ~= state then return end
        local id, start = Worker.newId(), LrDate.currentTime()
        local ok, a, code = LrTasks.pcall(Catalog.exportStats)
        if not ok then a, code = nil, 'LR_EXPORT_STATS_SELECTION_READ_FAILED' end
        local elapsed = (LrDate.currentTime() - start) * 1000
        Diagnostics.log(id, 'statistics', code or (a and (a.selectionError or a.diskError or a.catalogError))
            or 'LR_EXPORT_STATS_DONE', elapsed, a)
        if sessions[s] ~= state then return end
        state.loading, state.stats, s.pgReady = false, a, true
        update(s, state)
        local issue = code or (a and (a.selectionError or a.diskError or a.catalogError))
        if issue then s.pgDetails = s.pgDetails .. '\n\n' .. issue .. '  ' .. (id or '—') end
    end, 'Preview Generator statistics')
end

local observed = { 'pgAI', 'previewScope', 'stopOnReject', 'previewQuality', 'LR_export_destinationType',
    'LR_export_destinationPathPrefix', 'LR_export_useSubfolder', 'LR_export_destinationPathSuffix' }

function Panel.finish(s)
    local state = sessions[s]
    sessions[s] = nil
    if state then
        for _, name in ipairs(observed) do s:removeObserver(name, state) end
    end
end

function Panel.start(s)
    Panel.finish(s)
    local lang = Strings.current()
    local state = { text = copy[lang] }
    sessions[s] = state
    if s.previewQuality == nil then s.previewQuality = 80 end
    if s.previewScope == nil then s.previewScope = 'folder' end
    if s.stopOnReject == nil then s.stopOnReject = false end
    s.pgAI = 'unknown' -- Do not carry assumptions about one shoot into the next.
    for _, name in ipairs(observed) do
        s:addObserver(name, state, function()
            if sessions[s] == state then update(s, state) end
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
                spacing = 8,
                metric(1, 'pgPhotos', 78), metric(2, 'pgPicked', 95),
                metric(3, 'pgRated', 94),
                metric(4, 'pgRejected', 82),
                metric(5, 'pgWebP', 109),
            },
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
                    items = { { title = t.all, value = 'folder' }, { title = t.only, value = 'selected' } } },
                f:checkbox { title = t.protection, value = bind('stopOnReject') },
            },
            f:row {
                spacing = f:control_spacing(),
                f:static_text { title = t.source, width = 90 },
                f:popup_menu { value = bind('pgAI'), width = 183, tooltip = t.sourceHint,
                    items = { { title = t.unknown, value = 'unknown' }, { title = t.imported, value = 'import' },
                        { title = t.flags, value = 'flags' } } },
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
                f:static_text { title = t.hint, width = 284 },
                f:push_button { title = t.refresh, enabled = bind('pgReady'), action = function() refresh(s, state) end },
                f:push_button { title = t.logs, action = Diagnostics.open },
            },
        },
    } }
end

return Panel
