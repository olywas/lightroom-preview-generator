local LrDate = import 'LrDate'
local LrDialogs = import 'LrDialogs'
local LrFileUtils = import 'LrFileUtils'
local LrPathUtils = import 'LrPathUtils'
local LrShell = import 'LrShell'
local LrTasks = import 'LrTasks'
local version = require 'PreviewGeneratorVersion'

local Diagnostics = {}
local component = '{"component":"PreviewGeneratorLightroom"'
local segmentBytes = 64 * 1024
local segmentCount = 4
local segment, writing, pendingLogFailure
local reportRunning
local stages = {
    catalog = true, diagnostics = true, export = true, generate = true, progress = true, render = true, retry = true,
    statistics = true, updates = true, worker = true,
}
local counterKeys = {
    'total', 'exported', 'failed', 'skipped', 'quality', 'entryCount', 'fileCount', 'folderCount', 'originalCount',
    'rawCount', 'jpegCount', 'xmpCount', 'otherCount', 'catalogCount', 'pickedCount',
    'rejectedCount', 'ratedCount', 'selectedCount', 'selectedRatedCount', 'selectedVirtualCount', 'selectedUnknownCount',
    'processed', 'idleMs', 'exitCode',
    'renditionCount', 'renditionRows', 'sessionPhotoCount', 'skipRenderCount', 'dialogSelectedCount', 'activeSelectedCount',
    'sourceMode', 'sourceDestination', 'collisionRename', 'useSubfolder', 'originalFormat', 'filterPresent',
    'snapshotMatched', 'selectionRecovered', 'exportFailed',
    'sourcePathLength', 'targetPathLength', 'sourceDepth', 'targetDepth', 'sourceUnc', 'targetUnc',
    'sourceNonAscii', 'targetNonAscii', 'sourceDrive', 'targetDrive', 'defaultPreviewFolder',
    'sdkException', 'sdkReason', 'sdkLine',
    'ioRole', 'ioOperation', 'ioFailureKind', 'ioOperationMs', 'luaErrno', 'diagnosticLogFailures',
}
local statusKeys = { 'entryStatus', 'diskStatus', 'catalogStatus', 'membershipStatus', 'ratingsStatus', 'flagsStatus', 'selectionStatus' }
local knownStatuses = { complete = true, partial = true, unavailable = true }
local function uuid(id)
    return type(id) == 'string' and id:match('^%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$')
end

local function boundedInteger(value)
    return type(value) == 'number' and value >= 0 and value <= 2147483647 and math.floor(value + 0.5)
end

function Diagnostics.fileCall(role, operation, allowBareNil, action, ...)
    local start = LrDate.currentTime()
    local ok, value, message, errno = LrTasks.pcall(action, ...)
    local duration = (LrDate.currentTime() - start) * 1000
    -- Some Lightroom builds return bare nil after a successful write or close.
    if ok and value ~= false and (value ~= nil or (allowBareNil and message == nil and errno == nil)) then
        return value, nil, duration
    end
    return nil, {
        ioRole = role, ioOperation = operation, ioFailureKind = ok and 1 or 2, ioOperationMs = duration,
        -- Lua's I/O library returns a C runtime errno. SDK errors have no such contract.
        luaErrno = ok and operation <= 4 and type(errno) == 'number' and boundedInteger(errno) == errno and errno or nil,
    }
end

-- Never copy a path or the raw exception text into a shareable log.
local function pathInfo(counts, prefix, path)
    if type(path) ~= 'string' or path == '' then return end
    local normalized = path:gsub('/', '\\')
    local units, depth = 0, 0
    -- UTF-16 code units, including two units for supplementary characters.
    for i = 1, #path do
        local b = path:byte(i)
        if b < 128 or b >= 192 then units = units + (b >= 240 and 2 or 1) end
    end
    for _ in normalized:gmatch('[^\\]+') do depth = depth + 1 end
    counts[prefix .. 'PathLength'] = units
    counts[prefix .. 'Depth'] = depth
    counts[prefix .. 'Unc'] = normalized:sub(1, 2) == '\\\\' and 1 or 0
    counts[prefix .. 'Drive'] = normalized:match('^%a:\\') and 1 or 0
    counts[prefix .. 'NonAscii'] = normalized:find('[\128-\255]') and 1 or 0
end

function Diagnostics.paths(counts, source, target)
    pathInfo(counts, 'source', source)
    pathInfo(counts, 'target', target)
    if type(target) == 'string' then
        counts.defaultPreviewFolder = target:match('[\\/](%.previews%-local)$') and 1 or 0
    end
end

function Diagnostics.exception(counts, err)
    local text = type(err) == 'string' and err:sub(1, 2048):lower() or ''
    counts.sdkException = 1
    counts.sdkLine = tonumber(text:match('%.lua:(%d+):'))
    -- Numeric categories shared with worker/src/diagnostics/report.rs.
    if text:find('cancel') or text:find('anulow') then counts.sdkReason = 1
    elseif text:find('denied') or text:find('permission') or text:find('odmowa dost') then counts.sdkReason = 2
    elseif text:find('sharing violation') or text:find('in use') or text:find('locked') then counts.sdkReason = 3
    elseif text:find('not found') or text:find('cannot find') or text:find('no such file') then counts.sdkReason = 4
    elseif text:find('timed?%s*out') then counts.sdkReason = 5
    elseif text:find('argument') or text:find('must be') then counts.sdkReason = 6
    else counts.sdkReason = 7 end
end

local hostVersion
local function lightroomVersion()
    if hostVersion then return hostVersion end
    local ok, value = LrTasks.pcall(function()
        local v = (import 'LrApplication').versionTable()
        return string.format('%d.%d.%d', v.major, v.minor, v.revision or 0)
    end)
    hostVersion = ok and value or 'unknown'
    return hostVersion
end

local function record(id, stage, code, elapsedMs, counts, unixTime)
    if not stages[stage] then stage = 'unknown' end
    if code ~= 'OK' and (type(code) ~= 'string' or #code > 96 or not code:match('^LR_[A-Z0-9_]+$')) then
        code = 'LR_DIAGNOSTICS_UNKNOWN_CODE'
    end
    local fields = {
        component,
        '"lightroom_version":"' .. lightroomVersion() .. '"',
        string.format('"version":"%s","stage":"%s","code":"%s","unix_time":%.0f,"unix_ms":%.0f',
            version, stage, code, math.floor(unixTime), math.floor(unixTime * 1000)),
    }
    if uuid(id) then fields[#fields + 1] = '"event_id":"' .. id:lower() .. '"' end
    local elapsed = boundedInteger(elapsedMs)
    if elapsed then fields[#fields + 1] = string.format('"elapsed_ms":%d', elapsed) end
    if type(counts) == 'table' then
        local numericFields = {}
        for _, name in ipairs(counterKeys) do
            local value = boundedInteger(rawget(counts, name))
            if value then numericFields[#numericFields + 1] = string.format('"%s":%d', name, value) end
        end
        if stage == 'worker' then
            local duration = boundedInteger(rawget(counts, 'previousWorkerLogMs'))
            if duration then numericFields[#numericFields + 1] = string.format('"previousWorkerLogMs":%d', duration) end
        end
        if #numericFields > 0 then fields[#fields + 1] = '"counts":{' .. table.concat(numericFields, ',') .. '}' end
        local statusFields = {}
        for _, name in ipairs(statusKeys) do
            local value = rawget(counts, name)
            if knownStatuses[value] then statusFields[#statusFields + 1] = string.format('"%s":"%s"', name, value) end
        end
        if #statusFields > 0 then fields[#fields + 1] = '"statuses":{' .. table.concat(statusFields, ',') .. '}' end
    end
    return table.concat(fields, ',') .. '}\n'
end

local function directory()
    if not WIN_ENV then return nil end
    -- The documented Lightroom sandbox has no getenv. This is the standard Windows profile layout.
    local path = LrPathUtils.getStandardFilePath('home')
    if type(path) ~= 'string' or not LrPathUtils.isAbsolute(path) then return nil end
    for _, name in ipairs { 'AppData', 'Local', 'PreviewGenerator', 'Logs' } do path = LrPathUtils.child(path, name) end
    if not LrFileUtils.exists(path) then LrFileUtils.createAllDirectories(path) end
    if LrFileUtils.exists(path) == 'directory' then return path end
end

local function knownSegment(path)
    return LrPathUtils.leafName(path):match('^lightroom%-%d+[%d%-]*%.jsonl$')
end

local function rotate(path, current)
    local owned = {}
    for item in LrFileUtils.files(path) do
        if item ~= current and knownSegment(item) then
            local info = LrFileUtils.fileAttributes(item)
            if info and info.fileSize and info.fileSize <= segmentBytes then
                local read, body = LrTasks.pcall(LrFileUtils.readFile, item)
                if read and type(body) == 'string' and body:sub(1, #component) == component then
                    owned[#owned + 1] = { path = item, modified = info.fileModificationDate or 0 }
                end
            end
        end
    end
    table.sort(owned, function(a, b)
        if a.modified == b.modified then return a.path < b.path end
        return a.modified < b.modified
    end)
    for i = 1, #owned - segmentCount + 1 do
        if not LrFileUtils.delete(owned[i].path) then return false end
    end
    return true
end

local function closeSegment()
    local previous = segment
    segment = nil
    if previous then
        local _, failure = Diagnostics.fileCall(3, 4, true, function() return previous.file:close() end)
        return previous, failure
    end
end

local function rememberLogFailure(id, elapsedMs, failure, missed)
    missed = missed or 1
    if not pendingLogFailure then
        failure.diagnosticLogFailures = missed
        pendingLogFailure = { id = uuid(id) and id or nil, elapsedMs = boundedInteger(elapsedMs), counts = failure }
        return
    end
    local pending = pendingLogFailure.counts
    pending.diagnosticLogFailures = math.min(pending.diagnosticLogFailures + missed, 2147483647)
end

local function append(row, unixTime, id, elapsedMs)
    if segment and segment.bytes + #row > segmentBytes then
        local _, failure = closeSegment()
        if failure then rememberLogFailure(id, elapsedMs, failure, 0) end
    end
    if not segment then
        local folder = directory()
        if not folder then return false end
        local name = string.format('lightroom-%.0f.jsonl', unixTime * 1000)
        local path = LrFileUtils.chooseUniqueFileName(LrPathUtils.child(folder, name))
        -- Only write to a newly created file. A pre-existing path can never be opened for writing.
        local file, failure = Diagnostics.fileCall(3, 1, false, io.open, path, 'wbx')
        if failure then return false, failure end
        segment = { file = file, path = path, folder = folder, bytes = 0 }
    end
    local _, writeFailure = Diagnostics.fileCall(3, 2, true, function() return segment.file:write(row) end)
    if writeFailure then return false, writeFailure end
    local _, flushFailure = Diagnostics.fileCall(3, 3, true, function() return segment.file:flush() end)
    if flushFailure then return false, flushFailure end
    if segment.bytes == 0 and not rotate(segment.folder, segment.path) then return false end
    segment.bytes = segment.bytes + #row
    return true
end

local function writeRecord(id, stage, code, elapsedMs, counts)
    local start, row
    local ok, written, failure = LrTasks.pcall(function()
        start = LrDate.currentTime()
        local unixTime = LrDate.timeToPosixDate(start)
        row = record(id, stage, code, elapsedMs, counts, unixTime)
        return append(row, unixTime, id, elapsedMs)
    end)
    if ok and written then return true end
    LrTasks.pcall(function()
        local previous = closeSegment()
        if row and previous and previous.bytes == 0 then
            local actual = LrFileUtils.readFile(previous.path)
            if type(actual) == 'string' and actual == row:sub(1, #actual) then
                LrFileUtils.delete(previous.path)
            end
        end
    end)
    local timed, finish = LrTasks.pcall(LrDate.currentTime)
    return nil, failure or { ioRole = 3, ioOperation = 7, ioFailureKind = ok and 1 or 2,
        ioOperationMs = timed and finish and start and (finish - start) * 1000 or nil }
end

function Diagnostics.log(id, stage, code, elapsedMs, counts)
    if writing then
        rememberLogFailure(id, elapsedMs, { ioRole = 3, ioOperation = 7, ioFailureKind = 4 })
        return nil, 'LR_DIAGNOSTICS_WRITE_FAILED'
    end
    writing = true
    local written, failure = writeRecord(id, stage, code, elapsedMs, counts)
    if not written then
        rememberLogFailure(id, elapsedMs, failure)
    elseif pendingLogFailure then
        -- Write the missed-event summary once the log works again, separately from the triggering incident.
        local pending = pendingLogFailure
        pendingLogFailure = nil
        if not writeRecord(pending.id, 'diagnostics', 'LR_DIAGNOSTICS_WRITE_FAILED', pending.elapsedMs, pending.counts) then
            local extra = pendingLogFailure and pendingLogFailure.counts.diagnosticLogFailures or 0
            pending.counts.diagnosticLogFailures = math.min(pending.counts.diagnosticLogFailures + extra, 2147483647)
            pendingLogFailure = pending
        end
    end
    writing = false
    if written then return true end
    return nil, 'LR_DIAGNOSTICS_WRITE_FAILED'
end

local function reveal()
    local folder = directory()
    if not folder then return false end
    local path, newest = folder, -math.huge
    for item in LrFileUtils.files(folder) do
        local jobId = LrPathUtils.leafName(item):match('^job%-(.+)%.json$')
        if knownSegment(item) or uuid(jobId) then
            local info = LrFileUtils.fileAttributes(item)
            local modified = info and info.fileModificationDate or 0
            if modified > newest then path, newest = item, modified end
        end
    end
    LrShell.revealInShell(path)
    return true
end

function Diagnostics.open()
    local ok = LrTasks.pcall(LrTasks.startAsyncTask, function()
        local read, shown = LrTasks.pcall(reveal)
        if not read or not shown then
            local title = LOC '$$$/PreviewGenerator/Diagnostics/Title=Diagnostics'
            local message = LOC '$$$/PreviewGenerator/Diagnostics/Unavailable=Could not show the diagnostics folder. Check access to the Windows profile and try again.'
            LrTasks.pcall(LrDialogs.message, title, message .. '\n\nLR_DIAGNOSTICS_OPEN_FAILED', 'warning')
        end
    end)
    if not ok then return nil, 'LR_DIAGNOSTICS_OPEN_FAILED' end
    return true
end

local function reportError(strings, id, code, path)
    local Dialog = require 'PreviewGeneratorDialog'
    return Dialog.showResult(strings, {
        id = id, code = code, status = 'ERROR', report = path,
        message = strings[code] or strings.LR_DIAGNOSTICS_REPORT_WRITE_FAILED,
    })
end

function Diagnostics.exportReport()
    if reportRunning then return end
    local _, strings = (require 'PreviewGeneratorStrings').current()
    reportRunning = true
    local scheduled, task = LrTasks.pcall(LrTasks.startAsyncTask, function()
        -- The logger is shared with the worker module, so load it after this module is initialized.
        local id
        local ok, result, code = LrTasks.pcall(function()
            local Worker = require 'PreviewGeneratorWorker'
            id = Worker.newId()
            if not id then return nil, 'LR_WORKER_INVALID_ID' end
            return Worker.run(id, nil, 'diagnostics')
        end)
        reportRunning = false
        if not ok or not result then
            return reportError(strings, id, code or 'LR_DIAGNOSTICS_REPORT_START_FAILED')
        end
        if result.status == 'ERROR' then return reportError(strings, id, result.code) end

        local shown, accepted = LrTasks.pcall(LrShell.revealInShell, result.report)
        if not shown or accepted == false then
            Diagnostics.log(id, 'diagnostics', 'LR_DIAGNOSTICS_REPORT_OPEN_FAILED')
            return reportError(strings, id, 'LR_DIAGNOSTICS_REPORT_OPEN_FAILED', result.report)
        end
        LrTasks.pcall(LrDialogs.showBezel, strings.LR_DIAGNOSTICS_REPORT_READY, 5)
    end, 'Preview Generator diagnostics report')
    if not scheduled or task == false then
        reportRunning = false
        return reportError(strings, nil, 'LR_DIAGNOSTICS_REPORT_START_FAILED')
    end
end

function Diagnostics.sectionsForTopOfDialog(f)
    return {
        {
            title = LOC '$$$/PreviewGenerator/Diagnostics/Title=Diagnostics',
            f:static_text {
                title = LOC '$$$/PreviewGenerator/Diagnostics/Hint=Save one report with recent errors and current job status. It stays on this computer until you share it.',
            },
            f:push_button {
                title = LOC '$$$/PreviewGenerator/Diagnostics/Open=Show diagnostics folder',
                action = Diagnostics.open,
            },
            f:push_button {
                title = LOC '$$$/PreviewGenerator/Diagnostics/Export=Save diagnostic report',
                action = Diagnostics.exportReport,
            },
        },
    }
end

return Diagnostics
