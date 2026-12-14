local Panel = require 'PreviewGeneratorExportPanel'
local LrDate = import 'LrDate'
local Diagnostics = require 'PreviewGeneratorDiagnostics'
local LrFileUtils = import 'LrFileUtils'
local LrPathUtils = import 'LrPathUtils'
local LrStringUtils = import 'LrStringUtils'
local LrTasks = import 'LrTasks'
local Catalog = require 'PreviewGeneratorCatalog'
local Dialog = require 'PreviewGeneratorDialog'
local Strings = require 'PreviewGeneratorStrings'
local Worker = require 'PreviewGeneratorWorker'

local Export = {
    exportPresetFields = {
        { key = 'previewQuality', default = 80 }, { key = 'stopOnReject', default = false },
        { key = 'previewScope', default = 'folder' }, { key = 'pgAI', default = 'unknown' },
    },
    showSections = { 'exportLocation', 'fileSettings' },
    allowFileFormats = { 'ORIGINAL' },
    canExportToTemporaryLocation = false,
    canExportVideo = false,
}
local activeFolders = {}
local outputDirectory = '.previews-local'
-- Keep these names aligned with managed_folder in integrations/kadrproof/src/engine_lightroom.rs.
local managedFolders = {
    [outputDirectory] = true,
    ['.hayfoto-previews-local'] = true,
    ['.kadrproof-previews'] = true,
    ['.hayfoto-previews'] = true,
}

function Export.updateExportSettings(settings)
    settings.LR_format = 'ORIGINAL'
    settings.LR_renamingTokensOn = false
    settings.LR_collisionHandling = 'skip'
    settings.LR_reimportExportedPhoto = false
    settings.LR_includeVideoFiles = false
    settings.LR_useWatermark = false
    settings.LR_outputSharpeningOn = false
    settings.LR_embeddedMetadataOption = 'all'
    settings.LR_removeLocationMetadata = false
end

function Export.startDialog(settings)
    local _, strings = Strings.current()
    Export.updateExportSettings(settings)
    if not WIN_ENV then settings.LR_cantExportBecause = strings.LR_WORKER_WINDOWS_REQUIRED end
    Panel.start(settings)
end

Export.sectionsForTopOfDialog = Panel.sections
Export.endDialog = Panel.finish

local function absolutePath(path)
    if type(path) == 'string' and LrPathUtils.isAbsolute(path) then
        return LrPathUtils.standardizePath(path)
    end
end

local function managedFolder(folderKey)
    for component in folderKey:gmatch('[^\\]+') do
        if managedFolders[component] then return true end
    end
    return false
end

local function planRenditions(session, settings)
    local stopOnReject = settings.stopOnReject
    local entireFolder = settings.previewScope == 'folder'
    if not entireFolder and settings.previewScope ~= 'selected' and settings.previewScope ~= nil then
        return nil, 'LR_EXPORT_SCOPE_INVALID'
    end
    local plan = { total = 0, entries = {} }
    local photos, sidecars, sourceFolders = {}, {}, {}
    for _, rendition in session:renditions() do
        local photo = rendition.photo
        if not photo or plan.entries[photo] then return nil, 'LR_EXPORT_DUPLICATE_OUTPUT' end
        local entry = {}
        plan.entries[photo] = entry
        plan.total = plan.total + 1
        if not rendition.wasSkipped then
            local path = absolutePath(rendition.destinationPath)
            local folder, name = Catalog.photoPath(path)
            if not folder then return nil, 'LR_EXPORT_INVALID_DESTINATION' end
            local folderKey = Catalog.pathKey(folder)
            if plan.folderKey and plan.folderKey ~= folderKey then return nil, 'LR_EXPORT_MULTIPLE_FOLDERS' end
            if not plan.folderKey and managedFolder(folderKey) then return nil, 'LR_OUTPUT_OVERLAP' end
            if not Catalog.supportedFile(name) then return nil, 'LR_EXPORT_UNSUPPORTED_FILE' end
            plan.folder, plan.folderKey = plan.folder or folder, folderKey
            entry.pathKey = Catalog.pathKey(path)
            entry.nameKey = LrStringUtils.lower(name)
            entry.path = path
            -- Files sharing a stem also share the names of their potential Adobe sidecars.
            entry.xmp = LrPathUtils.replaceExtension(path, 'xmp')
            entry.acr = LrPathUtils.replaceExtension(path, 'acr')
            local sidecarKey = Catalog.pathKey(entry.xmp)
            if sidecars[sidecarKey] then return nil, 'LR_EXPORT_DUPLICATE_OUTPUT' end
            sidecars[sidecarKey] = true
            photos[#photos + 1] = photo
        end
    end
    if plan.total ~= session:countRenditions() then return nil, 'LR_EXPORT_RENDER_INTERRUPTED' end
    for photo in session:photosToExport() do
        if not plan.entries[photo] then return nil, 'LR_EXPORT_RENDER_INTERRUPTED' end
    end
    if #photos == 0 then return plan end

    local fields = { 'path', 'rating', 'isVirtualCopy' }
    if entireFolder or stopOnReject then fields[#fields + 1] = 'pickStatus' end
    local metadata = session.catalog:batchGetRawMetadata(photos, fields)
    for _, photo in ipairs(photos) do
        local item = metadata and metadata[photo]
        if not item or type(item.isVirtualCopy) ~= 'boolean' then return nil, 'LR_EXPORT_METADATA_UNAVAILABLE' end
        if item.isVirtualCopy then return nil, 'LR_EXPORT_VIRTUAL_COPY' end
        if stopOnReject then
            if item.pickStatus == -1 then return nil, 'LR_EXPORT_REJECTED_SELECTED' end
            if item.pickStatus ~= 0 and item.pickStatus ~= 1 then return nil, 'LR_EXPORT_FLAGS_UNKNOWN' end
        end
        local sourceFolder, sourceName = Catalog.photoPath(absolutePath(item.path))
        local rating = Catalog.photoRating(item)
        if not sourceFolder or not rating then return nil, 'LR_EXPORT_METADATA_UNAVAILABLE' end
        local entry = plan.entries[photo]
        if LrStringUtils.lower(sourceName) ~= entry.nameKey then return nil, 'LR_EXPORT_OUTPUT_CHANGED' end
        entry.rating = rating
        local sourceKey = Catalog.pathKey(sourceFolder)
        if entireFolder and plan.source and not sourceFolders[sourceKey] then
            return nil, 'LR_SELECTION_MIXED_FOLDERS'
        end
        plan.source = sourceFolder
        sourceFolders[sourceKey] = true
    end
    if sourceFolders[plan.folderKey] then return nil, 'LR_EXPORT_SOURCE_DESTINATION' end
    if entireFolder then
        local all, code = Catalog.folderExport(session.catalog, plan.source, photos, settings.pgAI, metadata)
        if not all then return nil, code end
        local names = {}
        for _, photo in ipairs(photos) do
            names[plan.entries[photo].nameKey] = LrPathUtils.leafName(plan.entries[photo].path)
        end
        local matched = 0
        for _, record in ipairs(all) do
            if stopOnReject and record.rating ~= nil then
                if record.flag == -1 then return nil, 'LR_EXPORT_FOLDER_REJECTED' end
                if record.flag == nil then return nil, 'LR_EXPORT_FLAGS_UNKNOWN' end
            end
            if record.selected then
                local actual = names[LrStringUtils.lower(record.name)]
                if not actual then return nil, 'LR_EXPORT_OUTPUT_CHANGED' end
                if actual ~= record.name then record.rendered_name = actual end
                matched = matched + 1
            end
        end
        if matched ~= #photos then return nil, 'LR_EXPORT_OUTPUT_CHANGED' end
        plan.fullSet = all
    end
    return plan
end

local function collectRenditions(context, progress, plan)
    local photos, seen = {}, {}
    local processed, skipped, failed = 0, 0, 0
    local issue
    for _, rendition in context:renditions { stopIfCanceled = true } do
        local photo = rendition.photo
        local entry = plan.entries[photo]
        if not entry or seen[photo] then return nil, 'LR_EXPORT_RENDER_INTERRUPTED' end
        seen[photo] = true
        processed = processed + 1
        if rendition.wasSkipped then
            skipped = skipped + 1
        else
            local read, success, actual = LrTasks.pcall(rendition.waitForRender, rendition)
            if progress:isCanceled() then return nil, nil, nil, true end
            if rendition.wasSkipped then
                skipped = skipped + 1
            elseif not read or not success then
                failed = failed + 1
            else
                local path = absolutePath(actual)
                if not path or Catalog.pathKey(path) ~= entry.pathKey then
                    issue = issue or 'LR_EXPORT_OUTPUT_CHANGED'
                    failed = failed + 1
                elseif LrFileUtils.exists(path) ~= 'file' then
                    issue = issue or 'LR_EXPORT_OUTPUT_MISSING'
                    failed = failed + 1
                else
                    photos[#photos + 1] = { name = LrPathUtils.leafName(path), rating = entry.rating, selected = true }
                end
            end
        end
    end
    if progress:isCanceled() then return nil, nil, nil, true end
    local counts = { exported = #photos, total = plan.total, skipped = skipped, failed = failed }
    if processed ~= plan.total then return nil, 'LR_EXPORT_RENDER_INTERRUPTED', counts end
    if issue then return nil, issue, counts end
    if #photos == 0 then return nil, 'LR_EXPORT_NO_OUTPUT', counts end
    if #photos ~= plan.total then return nil, 'LR_EXPORT_RENDER_PARTIAL', counts end
    if plan.fullSet then
        return { mode = 'folder_export', folder = plan.source, destination = plan.folder, photos = plan.fullSet }, nil, counts
    end
    return { mode = 'export', folder = plan.folder, photos = photos }, nil, counts
end

local renderPortion = 0.65

local function runExport(functionContext, context, progress, id, lang, strings, state)
    if context.propertyTable.LR_export_destinationType == 'tempFolder' then
        return nil, 'LR_EXPORT_INVALID_DESTINATION'
    end
    local quality = Panel.quality(context.propertyTable)
    if not quality then return nil, 'LR_EXPORT_QUALITY_INVALID' end
    local plan, planError = planRenditions(context.exportSession, context.propertyTable)
    if progress:isCanceled() then return nil, nil, nil, true end
    if not plan then return nil, planError end
    local folderKey = plan.folderKey
    if folderKey then
        if activeFolders[folderKey] then return nil, 'LR_EXPORT_DESTINATION_BUSY' end
        functionContext:addCleanupHandler(function() activeFolders[folderKey] = nil end)
        activeFolders[folderKey] = true
        if LrFileUtils.exists(LrPathUtils.child(plan.folder, outputDirectory)) then
            return nil, 'LR_EXPORT_PREVIEWS_EXISTS'
        end
        for _, entry in pairs(plan.entries) do
            if entry.path and (LrFileUtils.exists(entry.path) or LrFileUtils.exists(entry.xmp)
                or LrFileUtils.exists(entry.acr)) then
                return nil, 'LR_EXPORT_OUTPUT_EXISTS'
            end
        end
    end
    Diagnostics.log(id, 'catalog', 'LR_EXPORT_PLAN_READY', (LrDate.currentTime() - state.start) * 1000,
        { total = plan.total, quality = quality })
    state.renderStarted = true
    local renderStart = LrDate.currentTime()
    local selection, renderError, counts, canceled = collectRenditions(context, progress, plan)
    Diagnostics.log(id, 'render', renderError or (canceled and 'LR_EXPORT_CANCELED' or 'LR_EXPORT_RENDER_DONE'),
        (LrDate.currentTime() - renderStart) * 1000, counts)
    if not selection then return nil, renderError, counts, canceled end

    -- LrTasks.execute cannot safely stop a running worker. Cancellation remains available for the Adobe phase.
    progress:setCancelable(false)
    if progress:isCanceled() then return nil, nil, nil, true end
    progress:setCaption(strings.exportGenerating)
    selection.quality = quality
    state.selection = selection
    state.counts = counts
    local result, workerError = Worker.run(id, lang, selection.mode, selection, selection.destination, nil, function(done, total)
        progress:setPortionComplete(renderPortion + (1 - renderPortion) * done / total, 1)
        progress:setCaption(strings.countProgress:format(done, total))
    end)
    return result, workerError, counts
end

function Export.processRenderedPhotos(functionContext, context)
    local lang, strings = Strings.current()
    local id = Worker.newId()
    if not WIN_ENV or not id then
        return Dialog.showResult(strings, {
            status = 'ERROR', id = id,
            code = WIN_ENV and 'LR_WORKER_INVALID_ID' or 'LR_WORKER_WINDOWS_REQUIRED',
        })
    end
    local progress = context:configureProgress { title = strings.exportProgress, renderPortion = renderPortion }
    local state = { start = LrDate.currentTime() }
    Diagnostics.log(id, 'export', 'LR_EXPORT_STARTED', 0)
    local ok, result, code, counts, canceled =
        LrTasks.pcall(runExport, functionContext, context, progress, id, lang, strings, state)
    canceled = canceled or progress:isCanceled()
    progress:done()
    if canceled then
        Diagnostics.log(id, 'export', 'LR_EXPORT_CANCELED', (LrDate.currentTime() - state.start) * 1000, counts)
        return
    end
    if not ok then result, code = nil, 'LR_EXPORT_UNEXPECTED' end
    counts = counts or state.counts
    while true do
        if result and result.status == 'OK' then
            local expected = LrPathUtils.child(state.selection.destination or state.selection.folder, outputDirectory)
            if result.code == 'LR_JOB_DONE' and absolutePath(result.folder)
                and Catalog.pathKey(result.folder) == Catalog.pathKey(expected) then
                Diagnostics.log(id, 'export', result.code, (LrDate.currentTime() - state.start) * 1000, counts)
                Dialog.afterExport(lang, strings)
                result.title = strings.exportSuccess
                result.message = strings.exportCounts:format(counts.exported, counts.total, counts.skipped, counts.failed)
                    .. '\n\n' .. result.message
                return Dialog.showResult(strings, result)
            end
            result, code = nil, 'LR_WORKER_RESULT_INVALID'
        end

        result = result or { status = 'ERROR', code = code, id = id }
        Diagnostics.log(id, 'export', result.code, (LrDate.currentTime() - state.start) * 1000, counts)
        -- Only a fully rendered, verified selection can be retried. Keep the folder
        -- reserved until the dialog closes. Never enter Lightroom's render loop again.
        if state.selection then
            result.allowPreviewRetry = true
            result.retryHint = strings.retryPreviewsHint
        elseif state.renderStarted then
            result.retryHint = strings.exportRetry
        end
        local message = result.message or strings[result.code] or strings.LR_EXPORT_UNEXPECTED
        if counts then
            local summary = strings.exportCounts:format(counts.exported, counts.total, counts.skipped, counts.failed)
            if not state.selection then summary = summary .. '\n' .. strings.exportNoPreviews end
            result.message = summary .. '\n\n' .. message
        end
        if Dialog.showResult(strings, result) ~= 'other' or not state.selection then return end
        id = Worker.newId()
        if not id then
            return Dialog.showResult(strings, { status = 'ERROR', code = 'LR_WORKER_INVALID_ID' })
        end
        state.start = LrDate.currentTime()
        Diagnostics.log(id, 'retry', 'LR_EXPORT_RETRY_STARTED', 0, counts)
        result = Dialog.retryPreviews(functionContext, strings, lang, id, state.selection)
    end
end

return Export
