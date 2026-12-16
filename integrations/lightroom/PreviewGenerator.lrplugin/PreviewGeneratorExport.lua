local Panel = require 'PreviewGeneratorExportPanel'
local LrDate = import 'LrDate'
local Diagnostics = require 'PreviewGeneratorDiagnostics'
local LrFileUtils = import 'LrFileUtils'
local LrPathUtils = import 'LrPathUtils'
local LrProgressScope = import 'LrProgressScope'
local LrStringUtils = import 'LrStringUtils'
local LrTasks = import 'LrTasks'
local Catalog = require 'PreviewGeneratorCatalog'
local Dialog = require 'PreviewGeneratorDialog'
local Strings = require 'PreviewGeneratorStrings'
local Worker = require 'PreviewGeneratorWorker'

local Export = {
    exportPresetFields = {
        { key = 'previewQuality', default = 80 }, { key = 'stopOnReject', default = false },
        { key = 'previewScope', default = Panel.defaultScope }, { key = 'pgAI', default = 'auto' },
        { key = 'previewDirectory', default = '.previews-local' },
        -- Only an opaque key crosses the SDK's property-table copy. A saved
        -- preset cannot restore the one-use in-memory selection it refers to.
        { key = 'pgSourceTicket', default = '' },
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

local function planSource(session, settings, photos, snapshot)
    local directory = Panel.previewDirectory(settings)
    if not directory then return nil, 'LR_EXPORT_PREVIEW_DIRECTORY_INVALID' end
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
        if snapshot and snapshot.paths[photo] ~= Catalog.pathKey(item.path) then
            return nil, 'LR_SELECTION_CHANGED'
        end
        local key = Catalog.pathKey(parent)
        if folderKey and key ~= folderKey then return nil, 'LR_SELECTION_MIXED_FOLDERS' end
        folder, folderKey = folder or parent, key
    end
    if managedFolder(folderKey) then return nil, 'LR_OUTPUT_OVERLAP' end
    local all, code, aiSource = Catalog.folderExport(session.catalog, folder, photos, settings.pgAI, metadata)
    if not all then return nil, code end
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

local function planRenditions(session, settings)
    local stopOnReject = settings.stopOnReject
    local entireFolder = Panel.isFolderCopy(settings)
    if not entireFolder and settings.previewScope ~= 'selected' then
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
            if not plan.folderKey and Panel.isTemporaryDestination(folder) then return nil, 'LR_EXPORT_INVALID_DESTINATION' end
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
        local all, code, aiSource = Catalog.folderExport(session.catalog, plan.source, photos, settings.pgAI, metadata)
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
        plan.fullSet, plan.aiSource = all, aiSource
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
        return { mode = 'folder_export', folder = plan.source, destination = plan.folder,
            photos = plan.fullSet, aiSource = plan.aiSource }, nil, counts
    end
    return { mode = 'export', folder = plan.folder, photos = photos }, nil, counts
end

local renderPortion = 0.65

local function reserveFolder(functionContext, key)
    if activeFolders[key] then return false end
    functionContext:addCleanupHandler(function() activeFolders[key] = nil end)
    activeFolders[key] = true
    return true
end

local function generatePreviews(progress, id, lang, strings, state, selection, counts, quality, offset)
    if progress:isCanceled() then return nil, nil, nil, true end
    selection.quality = quality
    state.selection = selection
    state.counts = counts
    local ready, err = LrTasks.pcall(progress.setCaption, progress, strings.exportGenerating)
    if not ready then
        Diagnostics.exception(counts, err)
        return nil, 'LR_EXPORT_PROGRESS_UNAVAILABLE', counts
    end
    local hooks = Dialog.previewProgress(progress, strings, id, offset)
    local result, workerError = Worker.run(id, lang, selection.mode, selection, selection.destination, nil, hooks)
    return result, workerError, counts, Worker.wasCanceled(result, workerError)
end

local function hasFilters(value)
    if type(value) == 'table' then return next(value) ~= nil end
    return value ~= nil and value ~= false and value ~= ''
end

local function runSource(functionContext, context, progress, id, lang, strings, state)
    local session, settings = context.exportSession, context.propertyTable
    local snapshot, counts = state.snapshot, state.counts
    local photos, skipError = sourcePhotos(session, counts)
    if progress:isCanceled() then return nil, nil, nil, true end
    if not photos then return nil, skipError end
    local recovering = #photos == 0
    if recovering then
        if counts.filterPresent == 1 then return nil, 'LR_EXPORT_SOURCE_FILTERED' end
        if counts.sourceDestination ~= 1 or counts.useSubfolder ~= 0 or counts.originalFormat ~= 1
            or settings.LR_renamingTokensOn or not snapshot then
            return nil, 'LR_EXPORT_SOURCE_UNVERIFIED'
        end
        local read, verified, issue = LrTasks.pcall(Catalog.verifySourceSelection, session.catalog, snapshot, counts)
        if not read then
            Diagnostics.exception(counts, verified)
            return nil, 'LR_SELECTION_READ_FAILED'
        end
        if not verified then return nil, issue end
        photos = verified
    end
    local quality = Panel.quality(settings)
    if not quality then return nil, 'LR_EXPORT_QUALITY_INVALID' end
    local selection, planError = planSource(session, settings, photos, recovering and snapshot)
    if progress:isCanceled() then return nil, nil, nil, true end
    if not selection then return nil, planError end
    Diagnostics.paths(counts, selection.folder, LrPathUtils.child(selection.folder, selection.previewDirectory))
    if recovering then
        -- Metadata and network enumeration may yield while a user changes folders.
        local read, verified, issue = LrTasks.pcall(Catalog.verifySourceSelection, session.catalog, snapshot, counts)
        if not read then
            Diagnostics.exception(counts, verified)
            return nil, 'LR_SELECTION_READ_FAILED'
        end
        if not verified then return nil, issue end
        counts.selectionRecovered = 1
        Diagnostics.log(id, 'export', 'LR_EXPORT_SOURCE_RECOVERED', (LrDate.currentTime() - state.start) * 1000, counts)
    end
    if not reserveFolder(functionContext, Catalog.pathKey(selection.folder)) then
        return nil, 'LR_EXPORT_DESTINATION_BUSY'
    end
    counts.total, counts.quality = #selection.photos, quality
    Diagnostics.log(id, 'catalog', 'LR_EXPORT_PLAN_READY', (LrDate.currentTime() - state.start) * 1000, counts)
    return generatePreviews(progress, id, lang, strings, state, selection, counts, quality, 0)
end

local function runExport(functionContext, context, progress, id, lang, strings, state)
    local settings = context.propertyTable
    local mode = settings.LR_export_destinationType
    if mode == 'tempFolder' or (mode == 'specificFolder' and Panel.isTemporaryDestination(settings.LR_export_destinationPathPrefix)) then
        return nil, 'LR_EXPORT_INVALID_DESTINATION'
    end
    local quality = Panel.quality(settings)
    if not quality then return nil, 'LR_EXPORT_QUALITY_INVALID' end
    local plan, planError = planRenditions(context.exportSession, settings)
    if progress:isCanceled() then return nil, nil, nil, true end
    if not plan then return nil, planError end
    local folderKey = plan.folderKey
    if folderKey then
        if not reserveFolder(functionContext, folderKey) then return nil, 'LR_EXPORT_DESTINATION_BUSY' end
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
    if counts and plan.folder then
        Diagnostics.paths(counts, plan.source, LrPathUtils.child(plan.folder, outputDirectory))
    end
    Diagnostics.log(id, 'render', renderError or (canceled and 'LR_EXPORT_CANCELED' or 'LR_EXPORT_RENDER_DONE'),
        (LrDate.currentTime() - renderStart) * 1000, counts)
    if not selection then return nil, renderError, counts, canceled end

    return generatePreviews(progress, id, lang, strings, state, selection, counts, quality, renderPortion)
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
    local atSource = Panel.isSource(settings)
    local snapshot = Panel.takeSnapshot(settings)
    local state = { start = LrDate.currentTime(), snapshot = snapshot }
    if atSource then
        state.counts = {
            sourceMode = 1, dialogSelectedCount = snapshot and snapshot.count,
            sourceDestination = settings.LR_export_destinationType == 'sourceFolder' and 1 or 0,
            useSubfolder = settings.LR_export_useSubfolder and 1 or 0,
            originalFormat = settings.LR_format == 'ORIGINAL' and 1 or 0,
            collisionRename = settings.LR_collisionHandling == 'rename' and 1 or 0,
            filterPresent = (hasFilters(settings.LR_exportFiltersFromThisPlugin)
                or hasFilters(settings.LR_exportFilters)) and 1 or 0,
            selectionRecovered = 0,
        }
        local name = Panel.previewDirectory(settings)
        if snapshot and snapshot.folder then
            Diagnostics.paths(state.counts, snapshot.folder, name and LrPathUtils.child(snapshot.folder, name))
        end
    end
    Diagnostics.log(id, 'export', 'LR_EXPORT_STARTED', 0, state.counts)
    local progress
    local progressReady, progressError = LrTasks.pcall(function()
        if atSource then
            -- The independent WebP job never enters Lightroom's rendering pipeline.
            progress = LrProgressScope { title = strings.exportGenerating, functionContext = functionContext }
        else
            progress = context:configureProgress { title = strings.exportProgress, renderPortion = renderPortion }
        end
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
        LrTasks.pcall(atSource and runSource or runExport, functionContext, context, progress, id, lang, strings, state)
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
    while true do
        if result and result.status == 'OK' then
            local directory = atSource and state.selection.previewDirectory or outputDirectory
            local expected = LrPathUtils.child(state.selection.destination or state.selection.folder, directory)
            if result.code == 'LR_JOB_DONE' and absolutePath(result.folder)
                and Catalog.pathKey(result.folder) == Catalog.pathKey(expected) then
                Diagnostics.log(id, 'export', result.code, (LrDate.currentTime() - state.start) * 1000, counts)
                Dialog.afterExport(lang, strings)
                result.title = atSource and strings.sourceSuccess or strings.exportSuccess
                if not atSource then
                    result.message = strings.exportCounts:format(counts.exported, counts.total, counts.skipped, counts.failed)
                        .. '\n\n' .. result.message
                end
                return Dialog.showResult(strings, result)
            end
            result, code = nil, 'LR_WORKER_RESULT_INVALID'
        end

        result = result or { status = 'ERROR', code = code, id = id }
        local failureCounts = { exportFailed = 1 }
        for key, value in pairs(exception or {}) do failureCounts[key] = value end
        exception = nil
        for key, value in pairs(counts or {}) do failureCounts[key] = value end
        Diagnostics.log(id, 'export', result.code, (LrDate.currentTime() - state.start) * 1000, failureCounts)
        -- Only a fully rendered, verified selection can be retried. Keep the folder
        -- reserved until the dialog closes. Never enter Lightroom's render loop again.
        if atSource and state.selection then
            result.retryHint = result.code == 'LR_OUTPUT_FOREIGN' and strings.retrySourceForeignHint or strings.retrySourceHint
        elseif state.selection then
            result.allowPreviewRetry = true
            result.retryHint = strings.retryPreviewsHint
        elseif state.renderStarted then
            result.retryHint = strings.exportRetry
        end
        local message = result.message or strings[result.code] or strings.LR_EXPORT_UNEXPECTED
        if counts and not atSource then
            local summary = strings.exportCounts:format(counts.exported, counts.total, counts.skipped, counts.failed)
            if not state.selection then summary = summary .. '\n' .. strings.exportNoPreviews end
            result.message = summary .. '\n\n' .. message
        end
        if Dialog.showResult(strings, result) ~= 'other' or atSource or not state.selection then return end
        id = Worker.newId()
        if not id then
            return Dialog.showResult(strings, { status = 'ERROR', code = 'LR_WORKER_INVALID_ID' })
        end
        state.start = LrDate.currentTime()
        Diagnostics.log(id, 'retry', 'LR_EXPORT_RETRY_STARTED', 0, counts)
        result = Dialog.retryPreviews(functionContext, strings, lang, id, state.selection)
        if Worker.wasCanceled(result) then
            Diagnostics.log(id, 'retry', 'LR_EXPORT_CANCELED', (LrDate.currentTime() - state.start) * 1000, counts)
            return
        end
    end
end

return Export
