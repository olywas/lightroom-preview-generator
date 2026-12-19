local LrBinding = import 'LrBinding'
local LrDate = import 'LrDate'
local LrDialogs = import 'LrDialogs'
local LrFileUtils = import 'LrFileUtils'
local LrFunctionContext = import 'LrFunctionContext'
local LrPathUtils = import 'LrPathUtils'
local LrPrefs = import 'LrPrefs'
local LrShell = import 'LrShell'
local LrTasks = import 'LrTasks'
local LrView = import 'LrView'
local Catalog = require 'PreviewGeneratorCatalog'
local Diagnostics = require 'PreviewGeneratorDiagnostics'
local Worker = require 'PreviewGeneratorWorker'
local Strings = require 'PreviewGeneratorStrings'

local Dialog = {}
local busy = false
local checking = false
local width = 560
local outputName = '.previews-local'

local channelLabels = {
    CURRENT = 'channelCurrent',
    LOCAL_NEWER = 'channelLocalNewer',
    UPDATE = 'channelAvailable',
    QUEUED = 'channelQueued',
    UNCONFIGURED = 'channelUnconfigured',
    ERROR = 'channelFailed',
}
local destinationHints = {
    LR_DESTINATION_LOCKED = 'retryLockedDestination',
    LR_DESTINATION_WRITE_FAILED = 'retryUnwritableDestination',
    LR_OUTPUT_UNVERIFIED = 'retryUnverifiedOutput',
}

local function displayDestination(source)
    local proposed = LrPathUtils.child(source, outputName)
    if LrFileUtils.exists(proposed) then return proposed end
    local previous = LrPathUtils.child(source, '.hayfoto-previews-local')
    if LrFileUtils.exists(previous) == 'directory' then return previous end
    local legacy = LrPathUtils.child(source, '.kadrproof-previews')
    if LrFileUtils.exists(LrPathUtils.child(legacy, 'webp')) == 'directory' then return legacy end
    return proposed
end

local function configure(context, strings, lang, prefs, selection)
    local f = LrView.osFactory()
    local bind = LrView.bind
    local props = LrBinding.makePropertyTable(context)
    props.mode = 'generate'
    props.autoCheck = prefs.autoCheck == true
    props.target = displayDestination(selection.folder)

    local function operation(mode)
        return f:column {
            spacing = f:label_spacing(),
            f:radio_button { title = strings[mode], value = bind 'mode', checked_value = mode },
            f:row {
                f:spacer { width = 20 },
                f:static_text { title = strings[mode .. 'Hint'] },
            },
        }
    end

    local ratingNotes = {
        unavailable = strings.folderRatingsUnavailable,
        partial = strings.folderRatingsPartial,
    }
    local ratingNote = ratingNotes[selection.folderRatingsStatus]
    local answer = LrDialogs.presentModalDialog {
        title = strings.configure,
        actionVerb = strings.start,
        cancelVerb = strings.cancel,
        contents = f:column {
            bind_to_object = props,
            spacing = f:control_spacing(),
            f:static_text { title = Strings.fileCount(lang, selection), font = '<system/bold>' },
            f:static_text { title = strings.unsupportedCount:format(selection.unsupportedCount),
                visible = selection.unsupportedCount > 0 },
            f:static_text { title = strings.selectedCount:format(selection.selectedCount) },
            f:static_text { title = strings.ratingsCount:format(#selection.photos, selection.originalCount, selection.rated) },
            f:static_text { title = ratingNote or '', visible = ratingNote ~= nil,
                height_in_lines = -1, width = width },
            f:static_text { title = strings.source },
            f:static_text { title = selection.folder, width = width, truncation = 'middle' },
            f:separator { fill_horizontal = 1 },
            f:static_text { title = strings.action },
            operation 'generate',
            operation 'ratings',
            operation 'replace',
            f:separator { fill_horizontal = 1 },
            f:static_text { title = strings.destination },
            f:static_text { title = bind 'target', width = width, truncation = 'middle' },
            f:checkbox { title = strings.autoCheck, value = bind 'autoCheck' },
        },
    }
    if answer ~= 'ok' then return nil end
    return { mode = props.mode, autoCheck = props.autoCheck }
end

local function failure(id, code, detailCode)
    return { id = id, code = code, detailCode = detailCode, status = 'ERROR' }
end

local function previewToReveal(path)
    local index = LrPathUtils.child(path, 'manifest-00000000000000000001.json')
    if LrFileUtils.exists(index) == 'file' then return index end
    local selectionFile = LrPathUtils.child(path, 'lightroom-selection.json')
    if LrFileUtils.exists(selectionFile) == 'file' then return selectionFile end
    return path
end

local function diagnosticText(code, detail, id)
    if detail then code = code .. ' / ' .. detail end
    return code .. '  ' .. (id or '—')
end

local function showFolderOpenFailure(strings, path, id, code, detail)
    local f = LrView.osFactory()
    local message = strings[code] or strings.LR_FOLDER_OPEN_FAILED
    if detail and strings[detail] then message = strings[detail] .. '\n\n' .. message end
    LrDialogs.presentModalDialog {
        title = strings.folderOpenError,
        actionVerb = strings.close,
        cancelVerb = '< exclude >',
        contents = f:column {
            spacing = f:control_spacing(),
            f:static_text { title = message, width = width, height_in_lines = -1 },
            f:static_text { title = strings.folderOpenHint, width = width, height_in_lines = -1 },
            f:edit_field { value = path, width = width },
            f:edit_field { value = diagnosticText(code, detail, id), width = width },
        },
    }
end

local function openPreviewFolder(strings, lang, path, exportId, finished)
    local id = Worker.newId()
    if not id then
        local code = 'LR_WORKER_INVALID_ID'
        Diagnostics.log(exportId, 'worker', code)
        finished()
        return showFolderOpenFailure(strings, path, exportId, code)
    end
    local scheduled, task = LrTasks.pcall(LrTasks.startAsyncTask, function()
        local ok, response, code, detail = LrTasks.pcall(Worker.openFolder, id, lang, path)
        if not ok then
            code = 'LR_FOLDER_OPEN_FAILED'
            local counts = {}
            Diagnostics.exception(counts, response)
            Diagnostics.log(id, 'worker', code, nil, counts)
        end
        finished()
        if ok and response and response.status == 'OK' then return end
        showFolderOpenFailure(strings, path, id, code or (response and response.code) or 'LR_FOLDER_OPEN_FAILED', detail)
    end, 'Preview Generator open folder')
    if not scheduled or task == false then
        local code = 'LR_FOLDER_OPEN_SCHEDULE_FAILED'
        Diagnostics.log(id, 'worker', code)
        finished()
        showFolderOpenFailure(strings, path, id, code)
    end
end

local summaryRows = {
    { 'total', 'created', 'upToDate', 'quality', 'verified' },
    { 'ai', 'stars', 'picked', 'rejected', 'unmarked' },
}

local function resultMetric(f, label, value, suffix)
    local metricWidth = 108
    local title = value == nil and '—' or string.format('%.0f', value) .. suffix
    return f:column {
        spacing = 2,
        f:static_text { title = label, width = metricWidth },
        f:static_text { title = title, width = metricWidth, font = '<system/bold>' },
    }
end

function Dialog.showResult(strings, result, channel, previewLang)
    local f = LrView.osFactory()
    local hasError = result.status == 'ERROR'
    local fields = { spacing = f:control_spacing() }
    if result.counts then
        for _, row in ipairs(summaryRows) do
            local metrics = { spacing = 3 }
            for _, key in ipairs(row) do
                metrics[#metrics + 1] = resultMetric(f, strings.summaryLabels[key], result.counts[key], key == 'quality' and '%' or '')
            end
            fields[#fields + 1] = f:row(metrics)
        end
    else
        local message = result.message or strings[result.code] or strings.LR_WORKER_UNEXPECTED
        local detail = result.detailCode and strings[result.detailCode]
        if detail then message = detail .. '\n\n' .. message end
        fields[#fields + 1] = f:static_text { title = message, width = width, height_in_lines = -1 }
    end

    if result.updateError then
        fields[#fields + 1] = f:static_text { title = strings.updateInstalled:format(Worker.loadedVersion()), width = width }
        if result.updateError == 'check' then
            fields[#fields + 1] = f:static_text { title = strings.updateUnknown, width = width }
        end
    end
    local hintKey = destinationHints[result.code]
    local retryHint = (hintKey and strings[hintKey]) or result.retryHint
        or (result.code == 'LR_JOB_INCOMPLETE' and strings.retryIncomplete)
    if hasError and retryHint then
        fields[#fields + 1] = f:static_text { title = retryHint, height_in_lines = -1, width = width }
    end
    if hasError and result.failedNames then
        local label = result.code == 'LR_JOB_INCOMPLETE' and strings.failedNames or strings.unverifiedNames
        fields[#fields + 1] = f:static_text { title = label }
        fields[#fields + 1] = f:edit_field { value = result.failedNames, width = width, height_in_lines = 5 }
    end

    local function addPath(path, title, folder)
        if not path or path == '' or not LrPathUtils.isAbsolute(path) then return end
        local opening = false
        fields[#fields + 1] = f:row {
            spacing = f:control_spacing(),
            f:edit_field { value = path, fill_horizontal = 1 },
            f:push_button {
                title = title,
                action = function()
                    if folder and previewLang then
                        if opening then return end
                        opening = true
                        return openPreviewFolder(strings, previewLang, path, result.id, function() opening = false end)
                    end
                    local revealed, found = LrTasks.pcall(function()
                        local expected = folder and 'directory' or 'file'
                        if LrFileUtils.exists(path) ~= expected then return false end
                        LrShell.revealInShell(folder and previewToReveal(path) or path)
                        return true
                    end)
                    if not revealed or not found then
                        LrDialogs.message(strings.error, strings.LR_WORKER_OPEN_FAILED .. '\n\nLR_WORKER_OPEN_FAILED\n'
                            .. (result.id or '—'), 'warning')
                    end
                end,
            },
        }
    end

    addPath(result.folder, strings.openFolder, true)
    addPath(result.report, strings.openReport, false)
    if hasError then
        fields[#fields + 1] = f:static_text { title = strings.diagnostics }
        fields[#fields + 1] = f:edit_field { value = diagnosticText(result.code, result.detailCode, result.id), width = width }
    end
    if channel then fields[#fields + 1] = f:static_text { title = strings.channel:format(channel), width = width } end

    return LrDialogs.presentModalDialog {
        title = hasError and strings.error or result.title or strings.result,
        actionVerb = strings.close,
        cancelVerb = '< exclude >',
        contents = f:column(fields),
    }
end

function Dialog.previewProgress(progress, strings, id)
    return {
        isCanceled = function() return progress:isCanceled() end,
        update = function(done, total)
            -- The last step is the worker committing and reporting the complete set.
            if done > 0 then
                progress:setPortionComplete(done, total + 1)
            end
            progress:setCaption(strings.countProgress:format(done, total))
        end,
        cancellation = function(sent, detail)
            local code = 'LR_WORKER_CANCEL_SIGNAL_FAILED'
            if detail then code = code .. ' / ' .. detail end
            progress:setCaption(sent and strings.webPStopping or strings.webPStopFailed:format(code, id))
        end,
        waiting = function() progress:setCaption(strings.webPProgressWaiting) end,
        cancelWaiting = function(sent)
            local template = sent and strings.webPStopWaiting or strings.webPStopDeliveryWaiting
            progress:setCaption(template:format('LR_CANCEL_PENDING', id))
        end,
    }
end

function Dialog.finishProgress(progress, id, started)
    if not LrTasks.pcall(progress.done, progress) then
        Diagnostics.log(id, 'progress', 'LR_WORKER_PROGRESS_CLOSE_FAILED', (LrDate.currentTime() - started) * 1000)
    end
end

local function withProgress(context, strings, lang, id, mode, selection, release)
    local started = LrDate.currentTime()
    local isConversion = mode == 'generate'
    local progress
    local ready = LrTasks.pcall(function()
        progress = LrDialogs.showModalProgressDialog {
            title = strings[mode],
            functionContext = context,
            cannotCancel = not isConversion,
        }
        if isConversion then progress:setCancelable(true) end
        progress:setIndeterminate()
    end)
    if not ready then
        if progress then Dialog.finishProgress(progress, id, started) end
        local code = 'LR_WORKER_PROGRESS_UNAVAILABLE'
        Diagnostics.log(id, 'progress', code, (LrDate.currentTime() - started) * 1000)
        return failure(id, code)
    end
    local hooks = isConversion and Dialog.previewProgress(progress, strings, id) or nil
    local ok, result, code, detail = LrTasks.pcall(Worker.run, id, lang, mode, selection, release, hooks)
    Dialog.finishProgress(progress, id, started)
    if not ok then return failure(id, 'LR_WORKER_UNEXPECTED') end
    return result or failure(id, code, detail)
end

local function channelStatus(strings, prefs)
    if not prefs.autoCheck then return strings.channelOff end
    if checking then return strings.channelPending end
    return strings[channelLabels[prefs.lastCheckStatus] or 'channelUnknown']
end

local function rememberCheck(prefs, result)
    local status = result and result.status or 'ERROR'
    if result and result.code == 'LR_UPDATE_LOCAL_NEWER' then status = 'LOCAL_NEWER' end
    if result and result.code == 'LR_UPDATE_QUEUED' then status = 'QUEUED' end
    prefs.lastCheckVersion = Worker.loadedVersion()
    prefs.lastCheckStatus = status
    prefs.lastCheckDay = status ~= 'ERROR' and os.date('%Y-%m-%d') or nil
end

local function checkInBackground(lang, strings, prefs)
    local today = os.date('%Y-%m-%d')
    if not prefs.autoCheck or checking then return end
    if prefs.lastCheckDay == today and prefs.lastCheckVersion == Worker.loadedVersion() then return end
    checking = true
    prefs.lastCheckStatus = nil
    LrTasks.startAsyncTask(function()
        local ok, result = LrTasks.pcall(Worker.run, Worker.newId(), lang, 'check')
        rememberCheck(prefs, ok and result)
        checking = false
        if prefs.autoCheck and prefs.lastCheckStatus == 'UPDATE' then
            LrTasks.pcall(LrDialogs.showBezel, strings.channel:format(strings.channelAvailable), 5)
        end
    end)
end

function Dialog.afterExport(lang, strings)
    -- An optional update check must never turn a completed export into a failed one.
    LrTasks.pcall(function()
        checkInBackground(lang, strings, LrPrefs.prefsForPlugin())
    end)
end

local function manualCheck(context, strings, lang, prefs, id)
    local result = checking and failure(id, 'LR_WORKER_ALREADY_RUNNING')
        or withProgress(context, strings, lang, id, 'check')
    if not checking then rememberCheck(prefs, result) end
    if result.status == 'ERROR' or result.status == 'UNCONFIGURED' then result.updateError = 'check' end
    if result.status ~= 'UPDATE' then return Dialog.showResult(strings, result) end
    local automatic = result.code == 'LR_UPDATE_AUTO_AVAILABLE'
    local answer = LrDialogs.confirm(strings.update,
        automatic and result.message or (result.message .. '\n\n' .. strings.updatePrompt),
        automatic and strings.updateNow or strings.install, strings.later)
    if answer == 'ok' then
        local installed = withProgress(context, strings, lang, Worker.newId(), 'install', nil, result.release)
        -- The native window owns the remaining progress, cancellation and result.
        if installed.status == 'OK' and installed.code == 'LR_UPDATE_WINDOW_OPEN' then return end
        if installed.code == 'LR_UPDATE_QUEUED' or installed.status == 'CURRENT' or installed.status == 'UNCONFIGURED' then
            rememberCheck(prefs, installed)
        elseif installed.status == 'ERROR' then
            installed.updateError = 'install'
        end
        return Dialog.showResult(strings, installed)
    end
end

local function preparePreviews(context, strings, lang, prefs, id)
    local read, selection, code = LrTasks.pcall(Catalog.collect)
    if not read then selection, code = nil, 'LR_SELECTION_READ_FAILED' end
    if not selection then return Dialog.showResult(strings, failure(id, code)) end
    local job = configure(context, strings, lang, prefs, selection)
    if not job then return end
    if job.mode == 'replace' then
        local answer = LrDialogs.confirm(strings.replace, strings.replacePrompt, strings.replaceConfirm, strings.cancel)
        if answer ~= 'ok' then return end
    end
    prefs.autoCheck = job.autoCheck == true
    checkInBackground(lang, strings, prefs)
    local result = withProgress(context, strings, lang, id, job.mode, selection)
    if Worker.wasCanceled(result) then return end
    if result.counts then result.title = strings.summaryTitles[job.mode] end
    return Dialog.showResult(strings, result, channelStatus(strings, prefs), lang)
end

function Dialog.start(isCheck)
    LrFunctionContext.postAsyncTaskWithContext('Preview Generator', function(context)
        local lang, strings = Strings.current()
        if not WIN_ENV then return Dialog.showResult(strings, failure(nil, 'LR_WORKER_WINDOWS_REQUIRED')) end
        local id = Worker.newId()
        if not id then return Dialog.showResult(strings, failure(nil, 'LR_WORKER_INVALID_ID')) end
        if busy then return Dialog.showResult(strings, failure(id, 'LR_WORKER_ALREADY_RUNNING')) end
        busy = true
        local outcome = LrTasks.pcall(function()
            local prefs = LrPrefs.prefsForPlugin()
            if isCheck then return manualCheck(context, strings, lang, prefs, id) end
            return preparePreviews(context, strings, lang, prefs, id)
        end)
        busy = false
        if not outcome then Dialog.showResult(strings, failure(id, 'LR_WORKER_UNEXPECTED')) end
    end)
end

return Dialog
