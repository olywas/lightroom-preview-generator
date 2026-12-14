local LrDialogs = import 'LrDialogs'
local LrFileUtils = import 'LrFileUtils'
local LrPathUtils = import 'LrPathUtils'
local LrStringUtils = import 'LrStringUtils'
local LrTasks = import 'LrTasks'
local Catalog = require 'PreviewGeneratorCatalog'
local Dialog = require 'PreviewGeneratorDialog'
local Strings = require 'PreviewGeneratorStrings'
local Worker = require 'PreviewGeneratorWorker'

local Export = {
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
end

function Export.sectionsForBottomOfDialog(f)
    local _, strings = Strings.current()
    return {
        {
            title = 'Preview Generator',
            synopsis = 'WebP 80%',
            f:column {
                spacing = f:label_spacing(),
                f:static_text { title = strings.exportOriginals },
                f:static_text { title = strings.exportPreviews },
                f:static_text { title = strings.exportSubfolder },
            },
        },
    }
end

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

local function planRenditions(session)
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

    local metadata = session.catalog:batchGetRawMetadata(photos, { 'path', 'rating', 'isVirtualCopy' })
    for _, photo in ipairs(photos) do
        local item = metadata and metadata[photo]
        if not item or type(item.isVirtualCopy) ~= 'boolean' then return nil, 'LR_EXPORT_METADATA_UNAVAILABLE' end
        if item.isVirtualCopy then return nil, 'LR_EXPORT_VIRTUAL_COPY' end
        local sourceFolder, sourceName = Catalog.photoPath(absolutePath(item.path))
        local rating = Catalog.photoRating(item)
        if not sourceFolder or not rating then return nil, 'LR_EXPORT_METADATA_UNAVAILABLE' end
        local entry = plan.entries[photo]
        if LrStringUtils.lower(sourceName) ~= entry.nameKey then return nil, 'LR_EXPORT_OUTPUT_CHANGED' end
        entry.rating = rating
        sourceFolders[Catalog.pathKey(sourceFolder)] = true
    end
    if sourceFolders[plan.folderKey] then return nil, 'LR_EXPORT_SOURCE_DESTINATION' end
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
    return { folder = plan.folder, photos = photos }, nil, counts
end

local renderPortion = 0.65

local function runExport(functionContext, context, progress, id, lang, strings, state)
    if context.propertyTable.LR_export_destinationType == 'tempFolder' then
        return nil, 'LR_EXPORT_INVALID_DESTINATION'
    end
    local plan, planError = planRenditions(context.exportSession)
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
    state.renderStarted = true
    local selection, renderError, counts, canceled = collectRenditions(context, progress, plan)
    if not selection then return nil, renderError, counts, canceled end

    -- LrTasks.execute cannot safely stop a running worker. Cancellation remains available for the Adobe phase.
    progress:setCancelable(false)
    if progress:isCanceled() then return nil, nil, nil, true end
    progress:setCaption(strings.exportGenerating)
    state.selection = selection
    state.counts = counts
    local result, workerError = Worker.run(id, lang, 'export', selection, nil, nil, function(done, total)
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
    local state = {}
    local ok, result, code, counts, canceled =
        LrTasks.pcall(runExport, functionContext, context, progress, id, lang, strings, state)
    canceled = canceled or progress:isCanceled()
    progress:done()
    if canceled then return end
    if not ok then result, code = nil, 'LR_EXPORT_UNEXPECTED' end
    counts = counts or state.counts
    while true do
        if result and result.status == 'OK' then
            Dialog.afterExport(lang, strings)
            return LrDialogs.showBezel(strings.exportSuccess:format(counts.exported, result.message), 5)
        end

        result = result or { status = 'ERROR', code = code, id = id }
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
        result = Dialog.retryPreviews(functionContext, strings, lang, id, state.selection)
    end
end

return Export
