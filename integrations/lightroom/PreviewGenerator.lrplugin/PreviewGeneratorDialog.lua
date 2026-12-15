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
}

local function displayDestination(source, destination)
    local proposed = LrPathUtils.child(destination or source, outputName)
    if LrFileUtils.exists(proposed) then return proposed end
    local previous = LrPathUtils.child(destination or source, '.hayfoto-previews-local')
    if LrFileUtils.exists(previous) == 'directory' then return previous end
    if not destination then
        local legacy = LrPathUtils.child(source, '.kadrproof-previews')
        if LrFileUtils.exists(LrPathUtils.child(legacy, 'webp')) == 'directory' then return legacy end
    end
    return proposed
end

local function configure(context, strings, lang, prefs, selection)
    local f = LrView.osFactory()
    local bind = LrView.bind
    local props = LrBinding.makePropertyTable(context)
    props.mode = 'generate'
    props.autoCheck = prefs.autoCheck == true
    local destination

    local function setDestination(path)
        destination = path
        props.target = displayDestination(selection.folder, path)
        props.useDefault = path ~= nil
    end
    setDestination(nil)

    local function chooseDestination()
        local paths = LrDialogs.runOpenPanel {
            title = strings.changeDestination,
            prompt = strings.choose,
            initialDirectory = destination or selection.folder,
            canChooseFiles = false,
            canChooseDirectories = true,
            canCreateDirectories = true,
            allowsMultipleSelection = false,
        }
        if paths and paths[1] then setDestination(paths[1]) end
    end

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
            f:row {
                spacing = f:control_spacing(),
                f:push_button { title = strings.changeDestination, action = chooseDestination },
                f:push_button { title = strings.resetDestination, enabled = bind 'useDefault', action = function() setDestination(nil) end },
            },
            f:checkbox { title = strings.autoCheck, value = bind 'autoCheck' },
        },
    }
    if answer ~= 'ok' then return nil end
    return { mode = props.mode, destination = destination, autoCheck = props.autoCheck }
end

local function failure(id, code)
    return { id = id, code = code, status = 'ERROR' }
end

local function previewToReveal(path)
    local index = LrPathUtils.child(path, 'manifest-00000000000000000001.json')
    if LrFileUtils.exists(index) == 'file' then return index end
    local selectionFile = LrPathUtils.child(path, 'lightroom-selection.json')
    if LrFileUtils.exists(selectionFile) == 'file' then return selectionFile end
    return path
end

function Dialog.showResult(strings, result, channel)
    local f = LrView.osFactory()
    local hasError = result.status == 'ERROR'
    local message = result.message or strings[result.code] or strings.LR_WORKER_UNEXPECTED
    local fields = {
        spacing = f:control_spacing(),
        f:static_text { title = message, width = width, height_in_lines = -1 },
    }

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
        if result.failedNames then
            fields[#fields + 1] = f:static_text { title = strings.failedNames }
            fields[#fields + 1] = f:edit_field { value = result.failedNames, width = width, height_in_lines = 5 }
        end
    end

    local function addPath(path, title, folder)
        if not path or path == '' or not LrPathUtils.isAbsolute(path) then return end
        fields[#fields + 1] = f:row {
            spacing = f:control_spacing(),
            f:edit_field { value = path, fill_horizontal = 1 },
            f:push_button {
                title = title,
                action = function()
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
        fields[#fields + 1] = f:edit_field { value = result.code .. '  ' .. (result.id or '—'), width = width }
    end
    if channel then fields[#fields + 1] = f:static_text { title = strings.channel:format(channel), width = width } end

    return LrDialogs.presentModalDialog {
        otherVerb = result.allowPreviewRetry and strings.retryPreviews or nil,
        title = hasError and strings.error or result.title or strings.result,
        actionVerb = strings.close,
        cancelVerb = '< exclude >',
        contents = f:column(fields),
    }
end

function Dialog.previewProgress(progress, strings, id, offset)
    return {
        isCanceled = function() return progress:isCanceled() end,
        update = function(done, total)
            -- The last step is the worker committing and reporting the complete set.
            if done > 0 then
                if offset then
                    progress:setPortionComplete(offset + (1 - offset) * done / (total + 1), 1)
                else
                    progress:setPortionComplete(done, total + 1)
                end
            end
            progress:setCaption(strings.countProgress:format(done, total))
        end,
        cancellation = function(sent)
            local code = 'LR_WORKER_CANCEL_SIGNAL_FAILED'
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

local function withProgress(context, strings, lang, id, mode, selection, destination, release)
    local started = LrDate.currentTime()
    local isRetry = mode == 'export' or mode == 'folder_export'
    local isConversion = mode == 'generate' or isRetry
    local progress
    local ready = LrTasks.pcall(function()
        progress = LrDialogs.showModalProgressDialog {
            title = isRetry and strings.exportGenerating or strings[mode],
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
    local ok, result, code = LrTasks.pcall(Worker.run, id, lang, mode, selection, destination, release, hooks)
    Dialog.finishProgress(progress, id, started)
    if not ok then return failure(id, 'LR_WORKER_UNEXPECTED') end
    return result or failure(id, code)
end

function Dialog.retryPreviews(context, strings, lang, id, selection)
    return withProgress(context, strings, lang, id, selection.mode, selection, selection.destination)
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
        local installed = withProgress(context, strings, lang, Worker.newId(), 'install', nil, nil, result.release)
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
    local result = withProgress(context, strings, lang, id, job.mode, selection, job.destination)
    if Worker.wasCanceled(result) then return end
    return Dialog.showResult(strings, result, channelStatus(strings, prefs))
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
