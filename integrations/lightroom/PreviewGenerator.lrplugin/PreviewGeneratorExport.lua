local Panel = require 'PreviewGeneratorExportPanel'
local LrDate = import 'LrDate'
local Diagnostics = require 'PreviewGeneratorDiagnostics'
local LrPathUtils = import 'LrPathUtils'
local LrProgressScope = import 'LrProgressScope'
local LrTasks = import 'LrTasks'
local Catalog = require 'PreviewGeneratorCatalog'
local Dialog = require 'PreviewGeneratorDialog'
local Strings = require 'PreviewGeneratorStrings'
local Worker = require 'PreviewGeneratorWorker'

local Export = {
    exportPresetFields = {
        { key = 'previewQuality', default = 80 },
        { key = 'previewScope', default = 'source' }, { key = 'pgAI', default = 'auto' },
        { key = 'previewDirectory', default = '.previews-local' },
        -- Only an opaque key crosses the SDK's property-table copy. A saved
        -- preset cannot restore the one-use in-memory inventory it refers to.
        { key = 'pgSourceTicket', default = '' },
    },
    hideSections = { 'exportLocation', 'fileNaming', 'fileSettings', 'imageSettings',
        'outputSharpening', 'metadata', 'watermarking', 'video' },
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

local function setExportFormat(settings)
    settings.LR_format = 'ORIGINAL'
    settings.LR_renamingTokensOn = false
    settings.LR_reimportExportedPhoto = false
    settings.LR_includeVideoFiles = false
    settings.LR_useWatermark = false
    settings.LR_outputSharpeningOn = false
    settings.LR_embeddedMetadataOption = 'all'
    settings.LR_removeLocationMetadata = false
end

function Export.updateExportSettings(settings)
    setExportFormat(settings)
    Panel.prepareDestination(settings)
end

function Export.startDialog(settings)
    local _, strings = Strings.current()
    setExportFormat(settings)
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
        if managedFolders[component] or (component:match('^%.previews%-local%-')
            and Panel.previewDirectory({ previewDirectory = component })) then return true end
    end
    return false
end

local function sourcePhotos(session, counts)
    -- Access the export session directly. The iterator on LrExportContext would start rendering.
    local photos, requested = {}, {}
    local issue
    counts.renditionRows, counts.skipRenderCount, counts.sessionPhotoCount = 0, 0, 0
    -- Check both views of the session before mutating any rendition.
    counts.renditionCount = session:countRenditions()
    for photo in session:photosToExport() do
        counts.sessionPhotoCount = counts.sessionPhotoCount + 1
        if requested[photo] then issue = 'LR_EXPORT_SOURCE_SELECTION_INCOMPLETE' end
        requested[photo] = true
    end
    for _, rendition in session:renditions() do
        counts.renditionRows = counts.renditionRows + 1
        local skipped, err = LrTasks.pcall(rendition.skipRender, rendition)
        if not skipped then Diagnostics.exception(counts, err) end
        if skipped and rendition.wasSkipped then
            counts.skipRenderCount = counts.skipRenderCount + 1
        else
            issue = 'LR_EXPORT_SKIP_RENDER_FAILED'
        end
        local photo = rendition.photo
        if photo and requested[photo] then
            requested[photo] = nil
            photos[#photos + 1] = photo
        else
            issue = issue or 'LR_EXPORT_SOURCE_SELECTION_INCOMPLETE'
        end
    end
    if issue then return nil, issue end
    if next(requested) or #photos ~= counts.renditionCount then
        return nil, 'LR_EXPORT_SOURCE_SELECTION_INCOMPLETE'
    end
    return photos
end

local function planSource(session, settings, photos, snapshot, recovering)
    local directory = Panel.previewDirectory(settings)
    if not directory then return nil, 'LR_EXPORT_PREVIEW_DIRECTORY_INVALID' end
    if snapshot and snapshot.previewDirectory ~= directory then
        return nil, 'LR_EXPORT_SOURCE_CHANGED', 'LR_EXPORT_SOURCE_PREVIEW_DIRECTORY_CHANGED'
    end
    local read, metadata = LrTasks.pcall(session.catalog.batchGetRawMetadata, session.catalog, photos,
        { 'path', 'rating', 'isVirtualCopy', 'pickStatus' })
    if not read or type(metadata) ~= 'table' then return nil, 'LR_EXPORT_METADATA_UNAVAILABLE' end

    local folder, folderKey
    for _, photo in ipairs(photos) do
        local item = metadata[photo]
        if type(item) ~= 'table' or type(item.isVirtualCopy) ~= 'boolean' then return nil, 'LR_EXPORT_METADATA_UNAVAILABLE' end
        if item.isVirtualCopy then return nil, 'LR_SELECTION_VIRTUAL_COPY' end
        local parent = Catalog.photoPath(absolutePath(item.path))
        if not parent then return nil, 'LR_SELECTION_INVALID_PATH' end
        if recovering and snapshot.paths[photo] ~= Catalog.pathKey(item.path) then
            return nil, 'LR_SELECTION_CHANGED', 'LR_EXPORT_SOURCE_SELECTION_PATH_CHANGED'
        end
        local key = Catalog.pathKey(parent)
        if folderKey and key ~= folderKey then return nil, 'LR_SELECTION_MIXED_FOLDERS' end
        folder, folderKey = folder or parent, key
    end
    if snapshot and Catalog.pathKey(snapshot.folder) ~= folderKey then
        return nil, 'LR_EXPORT_SOURCE_CHANGED', 'LR_EXPORT_SOURCE_FOLDER_CHANGED'
    end
    if managedFolder(folderKey) then return nil, 'LR_OUTPUT_OVERLAP' end
    local all, code, aiSource = Catalog.folderExport(session.catalog, folder, photos, settings.pgAI, metadata, snapshot)
    if not all then return nil, code, aiSource end
    for _, photo in ipairs(all) do
        if settings.pgAI == 'flags' then
            if photo.rating ~= nil and photo.flag == nil then return nil, 'LR_EXPORT_FLAGS_UNKNOWN' end
            photo.ai = photo.flag == 1
        elseif settings.pgAI == 'import' then
            photo.ai = photo.rating ~= nil
        end
    end
    return { mode = 'source_folder', folder = folder, previewDirectory = directory, photos = all, aiSource = aiSource }
end

local function reserveFolder(functionContext, key)
    if activeFolders[key] then return false end
    functionContext:addCleanupHandler(function() activeFolders[key] = nil end)
    activeFolders[key] = true
    return true
end

local function generatePreviews(progress, id, lang, strings, state, selection, counts, quality)
    if progress:isCanceled() then return nil, nil, nil, true end
    selection.quality = quality
    state.selection = selection
    state.counts = counts
    local ready, err = LrTasks.pcall(progress.setCaption, progress, strings.exportPreparing)
    if not ready then
        Diagnostics.exception(counts, err)
        return nil, 'LR_EXPORT_PROGRESS_UNAVAILABLE', counts
    end
    local hooks = Dialog.previewProgress(progress, strings, id)
    hooks.recheckSource = state.recheckSource
    hooks.checkingTemp = function(index, total)
        progress:setCaption(strings.exportCheckingTemp:format(index, total))
    end
    hooks.beforeWrite = state.beforeWrite
    local snapshot = state.snapshot
    if not Catalog.isCurrentCatalog(state.catalog, snapshot) then
        if snapshot then counts.snapshotMatched = 0 end
        state.detailCode = 'LR_EXPORT_SOURCE_CATALOG_MISMATCH'
        return nil, 'LR_EXPORT_SOURCE_UNVERIFIED'
    end
    if snapshot and Panel.previewDirectory(state.settings) ~= selection.previewDirectory then
        counts.snapshotMatched = 0
        state.detailCode = 'LR_EXPORT_SOURCE_PREVIEW_DIRECTORY_CHANGED'
        return nil, 'LR_EXPORT_SOURCE_CHANGED'
    end
    local result, workerError, detail = Worker.run(id, lang, selection.mode, selection, nil, hooks)
    state.detailCode = detail
    return result, workerError, counts, Worker.wasCanceled(result, workerError)
end

local function hasFilters(value)
    if type(value) == 'table' then return next(value) ~= nil end
    return value ~= nil and value ~= false and value ~= ''
end

local function verifySelection(session, snapshot, counts)
    local read, verified, issue, detail = LrTasks.pcall(Catalog.verifySourceSelection, session.catalog, snapshot, counts)
    if not read then
        Diagnostics.exception(counts, verified)
        return nil, 'LR_SELECTION_READ_FAILED'
    end
    return verified, issue, detail
end

local function runSource(functionContext, context, progress, id, lang, strings, state)
    local session, settings = context.exportSession, context.propertyTable
    local snapshot, counts = state.snapshot, state.counts
    state.catalog = session.catalog
    local photos, skipError = sourcePhotos(session, counts)
    if progress:isCanceled() then return nil, nil, nil, true end
    if not photos then return nil, skipError end
    local empty = #photos == 0
    local recovering = empty or state.sourceIssue ~= nil
    if state.sourceIssue and (empty or state.sourceIssue == 'LR_EXPORT_SOURCE_TICKET_REUSED') then
        return nil, 'LR_EXPORT_SOURCE_UNVERIFIED'
    end
    if recovering then
        if counts.filterPresent == 1 then return nil, 'LR_EXPORT_SOURCE_FILTERED' end
        if empty and not snapshot then
            state.sourceIssue = 'LR_EXPORT_SOURCE_EMPTY_SESSION_NO_TICKET'
            return nil, 'LR_EXPORT_SOURCE_UNVERIFIED'
        end
        if not empty then
            Diagnostics.log(id, 'export', state.sourceIssue, (LrDate.currentTime() - state.start) * 1000, counts)
            state.sourceIssue = nil
            -- Never substitute the filmstrip for a nonempty export. Use the actual
            -- renditions and compare their identities and paths to the live selection.
            if not Catalog.isCurrentCatalog(session.catalog, state.guard) then
                state.detailCode = 'LR_EXPORT_SOURCE_CATALOG_MISMATCH'
                return nil, 'LR_EXPORT_SOURCE_UNVERIFIED'
            end
            snapshot = state.guard
            if not snapshot then
                local _, issue, current = Catalog.exportStats()
                if progress:isCanceled() then return nil, nil, nil, true end
                if not current then
                    state.detailCode = 'LR_EXPORT_SOURCE_REVERIFY_FAILED'
                    return nil, issue or 'LR_EXPORT_SOURCE_UNVERIFIED'
                end
                current.previewDirectory = Panel.previewDirectory(settings)
                snapshot = current
            end
            if #photos ~= snapshot.count then
                state.detailCode = 'LR_EXPORT_SOURCE_SELECTION_COUNT_CHANGED'
                return nil, 'LR_SELECTION_CHANGED'
            end
            state.snapshot = snapshot
            counts.snapshotMatched = 0
        end
        local verified, issue, detail = verifySelection(session, snapshot, counts)
        if not verified then
            state.detailCode = detail
            return nil, issue
        end
        if empty then photos = verified end
    elseif not Catalog.isCurrentCatalog(session.catalog, snapshot) then
        state.detailCode = 'LR_EXPORT_SOURCE_CATALOG_MISMATCH'
        return nil, 'LR_EXPORT_SOURCE_UNVERIFIED'
    end
    local quality = Panel.quality(settings)
    if not quality then return nil, 'LR_EXPORT_QUALITY_INVALID' end
    local selection, planError, planDetail = planSource(session, settings, photos, snapshot, recovering)
    if progress:isCanceled() then return nil, nil, nil, true end
    if not selection then
        state.detailCode = planDetail
        return nil, planError
    end
    Diagnostics.paths(counts, selection.folder, LrPathUtils.child(selection.folder, selection.previewDirectory))
    if recovering then
        -- Metadata and network enumeration may yield while a user changes folders.
        local verified, issue, detail = verifySelection(session, snapshot, counts)
        if not verified then
            state.detailCode = detail
            return nil, issue
        end
        counts.snapshotMatched = 1
        if empty then counts.selectionRecovered = 1 end
        Diagnostics.log(id, 'export', empty and 'LR_EXPORT_SOURCE_RECOVERED' or 'LR_EXPORT_SOURCE_REVERIFIED',
            (LrDate.currentTime() - state.start) * 1000, counts)
    elseif snapshot then
        counts.snapshotMatched = 1
    end
    if not reserveFolder(functionContext, Catalog.pathKey(selection.folder)) then
        return nil, 'LR_EXPORT_DESTINATION_BUSY'
    end
    counts.total, counts.quality = #selection.photos, quality
    -- Calls into the Windows filesystem can yield to Lightroom for a long time.
    state.beforeWrite = function()
        if not Catalog.isCurrentCatalog(session.catalog, snapshot) then
            return nil, 'LR_EXPORT_SOURCE_UNVERIFIED', 'LR_EXPORT_SOURCE_CATALOG_MISMATCH'
        end
        if Panel.previewDirectory(settings) ~= selection.previewDirectory then
            return nil, 'LR_EXPORT_SOURCE_CHANGED', 'LR_EXPORT_SOURCE_PREVIEW_DIRECTORY_CHANGED'
        end
        if recovering then return verifySelection(session, snapshot, counts) end
        return true
    end
    -- A review prompt also requires a fresh scan of the folder and metadata.
    state.recheckSource = function()
        if progress:isCanceled() then return nil, 'LR_JOB_CANCELLED' end
        local current, problem, detail = state.beforeWrite()
        if not current then return nil, problem, detail end
        local refreshed, issue, planDetail = planSource(session, settings, photos, snapshot, recovering)
        if not refreshed then return nil, issue, planDetail end
        if not Catalog.isCurrentCatalog(session.catalog, snapshot) then
            return nil, 'LR_EXPORT_SOURCE_CHANGED', 'LR_EXPORT_SOURCE_CATALOG_MISMATCH'
        end
        if Catalog.pathKey(refreshed.folder) ~= Catalog.pathKey(selection.folder) then
            return nil, 'LR_EXPORT_SOURCE_CHANGED', 'LR_EXPORT_SOURCE_FOLDER_CHANGED'
        end
        if refreshed.previewDirectory ~= selection.previewDirectory
            or Panel.previewDirectory(settings) ~= selection.previewDirectory then
            return nil, 'LR_EXPORT_SOURCE_CHANGED', 'LR_EXPORT_SOURCE_PREVIEW_DIRECTORY_CHANGED'
        end
        refreshed.quality = quality
        return refreshed
    end
    Diagnostics.log(id, 'catalog', 'LR_EXPORT_PLAN_READY', (LrDate.currentTime() - state.start) * 1000, counts)
    return generatePreviews(progress, id, lang, strings, state, selection, counts, quality)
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
    local settings = context.propertyTable
    local snapshot, sourceIssue, guard = Panel.takeSnapshot(settings, context.exportSession)
    local state = { start = LrDate.currentTime(), snapshot = snapshot, sourceIssue = sourceIssue,
        guard = guard, settings = settings }
    state.counts = {
        sourceMode = 1, dialogSelectedCount = snapshot and snapshot.count,
        snapshotMatched = snapshot and 0,
        sourceDestination = settings.LR_export_destinationType == 'sourceFolder' and 1 or 0,
        useSubfolder = settings.LR_export_useSubfolder and 1 or 0,
        originalFormat = settings.LR_format == 'ORIGINAL' and 1 or 0,
        collisionRename = settings.LR_collisionHandling == 'rename' and 1 or 0,
        filterPresent = (hasFilters(settings.LR_exportFiltersFromThisPlugin)
            or hasFilters(settings.LR_exportFilters)) and 1 or 0,
        selectionRecovered = 0,
    }
    if snapshot and snapshot.folder then
        local name = Panel.previewDirectory(settings)
        Diagnostics.paths(state.counts, snapshot.folder, name and LrPathUtils.child(snapshot.folder, name))
    end
    Diagnostics.log(id, 'export', 'LR_EXPORT_STARTED', 0, state.counts)
    local progress
    local progressReady, progressError = LrTasks.pcall(function()
        -- The independent WebP job never enters Lightroom's rendering pipeline.
        progress = LrProgressScope { title = strings.exportGenerating, functionContext = functionContext }
        progress:setCancelable(true)
    end)
    if not progressReady then
        if progress then Dialog.finishProgress(progress, id, state.start) end
        local code = 'LR_EXPORT_PROGRESS_UNAVAILABLE'
        local failure = state.counts or {}
        failure.exportFailed = 1
        Diagnostics.exception(failure, progressError)
        Diagnostics.log(id, 'progress', code, (LrDate.currentTime() - state.start) * 1000, failure)
        return Dialog.showResult(strings, { status = 'ERROR', id = id, code = code })
    end
    local ok, result, code, counts, canceled =
        LrTasks.pcall(runSource, functionContext, context, progress, id, lang, strings, state)
    Dialog.finishProgress(progress, id, state.start)
    if canceled then
        Diagnostics.log(id, 'export', 'LR_EXPORT_CANCELED', (LrDate.currentTime() - state.start) * 1000, counts)
        return
    end
    local exception
    if not ok then
        exception = {}
        Diagnostics.exception(exception, result)
        result, code = nil, 'LR_EXPORT_UNEXPECTED'
    end
    counts = counts or state.counts
    if result and result.status == 'OK' then
        local expected = LrPathUtils.child(state.selection.folder, state.selection.previewDirectory)
        if result.code == 'LR_JOB_DONE' and absolutePath(result.folder)
            and Catalog.pathKey(result.folder) == Catalog.pathKey(expected) then
            Diagnostics.log(id, 'export', result.code, (LrDate.currentTime() - state.start) * 1000, counts)
            Dialog.afterExport(lang, strings)
            result.title = strings.sourceSuccess
            return Dialog.showResult(strings, result, nil, lang)
        end
        result, code = nil, 'LR_WORKER_RESULT_INVALID'
    end

    result = result or { status = 'ERROR', code = code, id = id }
    local failureCounts = { exportFailed = 1 }
    for key, value in pairs(exception or {}) do failureCounts[key] = value end
    for key, value in pairs(counts or {}) do failureCounts[key] = value end
    local elapsed = (LrDate.currentTime() - state.start) * 1000
    if result.code == 'LR_EXPORT_SOURCE_UNVERIFIED' then
        state.detailCode = state.detailCode or state.sourceIssue
    end
    if state.detailCode and state.detailCode:match('^LR_EXPORT_SOURCE_') then
        Diagnostics.log(id, 'export', state.detailCode, elapsed, failureCounts)
    end
    Diagnostics.log(id, 'export', result.code, elapsed, failureCounts)
    result.detailCode = state.detailCode
    if state.selection then
        result.retryHint = result.code == 'LR_OUTPUT_FOREIGN' and strings.retrySourceForeignHint or strings.retrySourceHint
    end
    result.message = result.message or strings[result.code] or strings.LR_EXPORT_UNEXPECTED
    return Dialog.showResult(strings, result)
end

return Export
