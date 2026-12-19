local LrFileUtils = import 'LrFileUtils'
local LrDialogs = import 'LrDialogs'
local Strings = require 'PreviewGeneratorStrings'
local LrPathUtils = import 'LrPathUtils'
local LrTasks = import 'LrTasks'
local uuidAvailable, LrUUID = pcall(import, 'LrUUID')
local Catalog = require 'PreviewGeneratorCatalog'
local versionAvailable, pluginVersion = pcall(require, 'PreviewGeneratorVersion')

local LrDate = import 'LrDate'
local Diagnostics = require 'PreviewGeneratorDiagnostics'
local Worker = {}

local function jsonString(value)
    local escaped = value:gsub('[%z\1-\31\\"]', function(char)
        if char == '\\' or char == '"' then return '\\' .. char end
        return string.format('\\u%04x', string.byte(char))
    end)
    return '"' .. escaped .. '"'
end

local function jobJson(lang, mode, selection, approval)
    if mode == 'open_folder' then
        return '{"version":1,"lang":' .. jsonString(lang) .. ',"mode":"open_folder","folder":'
            .. jsonString(selection.folder) .. '}\n'
    end
    local head = '{"version":1,"lang":' .. jsonString(lang) .. ',"mode":' .. jsonString(mode)
        .. ',"source_guard":' .. jsonString(approval or 'check')

    local records = {}
    for _, photo in ipairs(selection.photos) do
        local extra = ''
        if photo.flag ~= nil or mode == 'source_folder' then
            extra = ',"flag":' .. tostring(photo.flag or 'null')
        end
        if mode == 'source_folder' then
            extra = extra .. ',"ai":' .. (photo.ai == nil and 'null' or tostring(photo.ai))
        end
        records[#records + 1] = string.format('{"name":%s,"rating":%s,"selected":%s%s}',
            jsonString(photo.name), tostring(photo.rating or 'null'), photo.selected and 'true' or 'false', extra)
    end
    local output = mode == 'source_folder' and ',"full_snapshot":true,"preview_directory":' .. jsonString(selection.previewDirectory)
        or ''
    local aiSource = selection.aiSource and ',"ai_source":' .. jsonString(selection.aiSource) or ''
    return head .. ',"folder":' .. jsonString(selection.folder) .. output .. aiSource
        .. ',"quality":' .. tostring(selection.quality or 80) .. ',"photos":[' .. table.concat(records, ',') .. ']}\n'
end

local function validId(id)
    if type(id) ~= 'string' or #id ~= 36 then return false end
    if not id:match('^[0-9A-Fa-f]+%-[0-9A-Fa-f]+%-[0-9A-Fa-f]+%-[0-9A-Fa-f]+%-[0-9A-Fa-f]+$') then return false end
    return id:sub(9, 9) == '-' and id:sub(14, 14) == '-' and id:sub(19, 19) == '-' and id:sub(24, 24) == '-'
end

function Worker.newId()
    if not uuidAvailable or not LrUUID or type(LrUUID.generateUUID) ~= 'function' then return nil end
    local ok, id = LrTasks.pcall(LrUUID.generateUUID)
    if ok and validId(id) then return id:lower() end
end

local function safeExe(path)
    if path:find('[%z\1-\31\127"%%!&|<>%^()]') then return false end
    local drive = path:match('^[a-zA-Z]:[\\/](.+)$')
    local unc = path:match('^\\\\[^\\/]+[\\/][^\\/]+[\\/](.+)$')
    if drive then return not drive:find(':', 1, true) end
    return unc and not path:find(':', 1, true) and path:sub(3, 3) ~= '.' and path:sub(3, 3) ~= '?'
end

local function discardJob(path, body, allowPartial)
    local ok, removed = LrTasks.pcall(function()
        if LrFileUtils.exists(path) ~= 'file' then return true end
        local bytes = LrFileUtils.readFile(path)
        if type(bytes) == 'string' and (bytes == body or (allowPartial and bytes == body:sub(1, #bytes))) then
            LrFileUtils.delete(path)
            return LrFileUtils.exists(path) ~= 'file'
        end
    end)
    return ok and removed
end

local fileFailureCodes = {
    { 'LR_WORKER_TEMP_FILE_OPEN_FAILED', 'LR_WORKER_TEMP_FILE_OPEN_EXCEPTION' },
    { 'LR_WORKER_TEMP_FILE_WRITE_FAILED', 'LR_WORKER_TEMP_FILE_WRITE_EXCEPTION' },
    { 'LR_WORKER_TEMP_FILE_FLUSH_FAILED', 'LR_WORKER_TEMP_FILE_FLUSH_EXCEPTION' },
    { 'LR_WORKER_TEMP_FILE_CLOSE_FAILED', 'LR_WORKER_TEMP_FILE_CLOSE_EXCEPTION' },
    { 'LR_WORKER_TEMP_FILE_READBACK_FAILED', 'LR_WORKER_TEMP_FILE_READBACK_EXCEPTION', 'LR_WORKER_TEMP_FILE_READBACK_MISMATCH' },
}

local function reportFileFailure(report, failure)
    local detail = fileFailureCodes[failure.ioOperation][failure.ioFailureKind]
    report(detail, failure)
    return detail
end

local function reportCollision(report, role, failure)
    local detail = 'LR_WORKER_TEMP_FILE_COLLISION'
    local counts = failure or { ioRole = role }
    counts.ioOperation, counts.ioFailureKind = 6, 3
    report(detail, counts)
    return detail
end

local function writeJob(path, body, role, report)
    -- Lightroom's Windows Lua runtime passes the exclusive binary mode to fopen.
    local file, openFailure = Diagnostics.fileCall(role, 1, false, io.open, path, 'wbx')
    if openFailure then
        local checked, exists = LrTasks.pcall(LrFileUtils.exists, path)
        if checked and exists then
            return nil, 'LR_WORKER_TEMP_COLLISION', reportCollision(report, role, openFailure)
        end
        return nil, 'LR_WORKER_JOB_OPEN_FAILED', reportFileFailure(report, openFailure)
    end

    local _, writeFailure = Diagnostics.fileCall(role, 2, true, function() return file:write(body) end)
    local flushFailure
    if not writeFailure then
        local _, failure = Diagnostics.fileCall(role, 3, true, function() return file:flush() end)
        flushFailure = failure
    end
    local _, closeFailure = Diagnostics.fileCall(role, 4, true, function() return file:close() end)
    local writeIssue = writeFailure or flushFailure
    if writeIssue or closeFailure then
        local closeDetail = closeFailure and reportFileFailure(report, closeFailure)
        local detail = writeIssue and reportFileFailure(report, writeIssue)
        discardJob(path, body, true)
        return nil, writeIssue and 'LR_WORKER_JOB_WRITE_FAILED' or 'LR_WORKER_JOB_CLOSE_FAILED', detail or closeDetail
    end
    local bytes, readFailure, duration = Diagnostics.fileCall(role, 5, false, LrFileUtils.readFile, path)
    if readFailure or bytes ~= body then
        local detail = reportFileFailure(report, readFailure or {
            ioRole = role, ioOperation = 5, ioFailureKind = 3, ioOperationMs = duration,
        })
        discardJob(path, body, true)
        return nil, 'LR_WORKER_JOB_READBACK_FAILED', detail
    end
    return true
end

local function validRelease(hash)
    return type(hash) == 'string' and #hash == 64 and hash:match('^[0-9A-Fa-f]+$')
end

local function validVersion(version)
    if type(version) ~= 'string' or #version > 32 then return false end
    local major, minor, patch = version:match('^([0-9]+)%.([0-9]+)%.([0-9]+)$')
    if not major then return false end
    for _, part in ipairs { major, minor, patch } do
        if (#part > 1 and part:sub(1, 1) == '0') or tonumber(part) > 2147483647 then return false end
    end
    return true
end

function Worker.loadedVersion()
    if versionAvailable and validVersion(pluginVersion) then return pluginVersion end
    return '—'
end

local countKeys = { 'total', 'created', 'upToDate', 'quality', 'verified', 'ai', 'stars', 'picked', 'rejected', 'unmarked' }
local optionalCounts = { ai = true, stars = true, picked = true, rejected = true }
local countModes = { source_folder = true, generate = true, ratings = true, replace = true }

local function parseCounts(tail)
    local fields = tail:match('^\nCOUNTS_V1 ([0-9 %-]+)\n$')
    if not fields or fields:sub(1, 1) == ' ' or fields:sub(-1) == ' ' or fields:find('  ', 1, true) then return nil end
    local counts, index = {}, 0
    for token in fields:gmatch('[^ ]+') do
        index = index + 1
        local key = countKeys[index]
        if not key then return nil end
        if token ~= '-' or not optionalCounts[key] then
            local value = token:match('^[0-9]+$') and tonumber(token)
            -- Lua 5.1 numbers are doubles. Keep only exactly representable integers.
            if not value or value > 9007199254740991 then return nil end
            counts[key] = value
        end
    end
    if index ~= #countKeys then return nil end
    local total = counts.total
    -- Older sets can retain WebP quality 0 even though new exports start at 1.
    if total < 1 or counts.created > total or counts.upToDate ~= total - counts.created
        or counts.quality > 100 or counts.verified > total or counts.unmarked > total then
        return nil
    end
    local marked = total - counts.unmarked
    for key in pairs(optionalCounts) do
        if counts[key] and counts[key] > marked then return nil end
    end
    return counts
end

local function parseResult(body, mode, id)
    if type(body) ~= 'string' or #body > 16384 then return nil end
    local status, code, message, folder, report, tail = body:match('^([^\n]+)\n([^\n]+)\n([^\n]+)\n([^\n]*)\n([^\n]*)(.*)$')
    if not status or not code:match('^[A-Z0-9_]+$') or #code > 96 then return nil end
    if (message .. folder .. report):find('[%z\1-\31\127]') then return nil end
    local release, counts
    if status == 'REVIEW' then
        if mode ~= 'source_folder' and mode ~= 'generate' and mode ~= 'replace' then return nil end
        local token = tail:match('^\n([a-f0-9]+)\n$')
        if code ~= 'LR_SOURCE_REVIEW' or folder ~= '' or report ~= '' or not token or #token ~= 64 then return nil end
        return { status = status, code = code, message = message, token = token, id = id }
    elseif mode == 'check' and status == 'UPDATE' then
        release = tail:match('^\n([^\n]+)\n?$')
        if not validRelease(release) then return nil end
    else
        if tail ~= '' and tail ~= '\n' then
            if status ~= 'OK' or code ~= 'LR_JOB_DONE' or not countModes[mode] then return nil end
            counts = parseCounts(tail)
            if not counts then return nil end
        end
        if status ~= 'ERROR' then
            if mode == 'check' then
                if status ~= 'CURRENT' and status ~= 'UNCONFIGURED' then return nil end
            elseif mode == 'install' then
                if status ~= 'OK' and status ~= 'CURRENT' and status ~= 'UNCONFIGURED' then return nil end
            elseif status ~= 'OK' then
                return nil
            end
        end
    end
    if mode == 'open_folder' then
        local opened = status == 'OK'
        if folder ~= '' or opened ~= (code == 'LR_FOLDER_OPENED') or (opened and report ~= '') then return nil end
    end
    return { status = status, code = code, message = message, folder = folder, report = report,
        release = release, id = id, counts = counts }
end

local function readAndRemove(path)
    local read, body = LrTasks.pcall(LrFileUtils.readFile, path)
    if read and type(body) == 'string' then
        LrTasks.pcall(LrFileUtils.delete, path)
        return body
    end
end

local function readResult(path, mode, id)
    local body = readAndRemove(path)
    if not body then return nil, 'LR_WORKER_RESULT_UNREADABLE' end
    if #body > 16384 or body:sub(-1) ~= '\n' then return nil, 'LR_WORKER_RESULT_INVALID' end
    local _, lines = body:gsub('\n', '')
    if lines ~= 5 and lines ~= 6 then return nil, 'LR_WORKER_RESULT_INVALID' end
    local result = parseResult(body, mode, id)
    if not result then return nil, 'LR_WORKER_RESULT_INVALID' end
    return result
end

-- cmd.exe receives only a validated executable, the SDK temp directory and ASCII tokens.
-- The two SETs are scoped to this child shell. No change to Windows or Lightroom.
local function commandInTemp(path, command)
    if #path > 1800 or path:find('[%z\1-\31\127"%%!&|<>%^]') then return nil end
    local scoped = 'set "TMP=' .. path .. '"&&set "TEMP=' .. path .. '"&&' .. command
    if #scoped <= 8000 then return scoped end
end

local function awaitUpdate(path, mode, id, exitCode)
    -- The worker reserves an empty file before it contacts GitHub. Some launchers
    -- return 0 immediately. Neither existence alone nor an empty read is completion.
    local limit = mode == 'install' and 1750 or 400
    local reserved, lastProblem, stableSince
    for attempt = 0, limit do
        local ok, bytes = LrTasks.pcall(LrFileUtils.readFile, path)
        if ok and type(bytes) == 'string' and #bytes > 0 then
            if #bytes > 16384 then return nil, 'LR_WORKER_RESULT_INVALID' end
            local reply = parseResult(bytes, mode, id)
            local _, lines = bytes:gsub('\n', '')
            if reply and bytes:sub(-1) == '\n' and lines == (reply.status == 'UPDATE' and 6 or 5) then
                LrTasks.pcall(LrFileUtils.delete, path)
                if exitCode == 1 and reply.status ~= 'ERROR' then return nil, 'LR_WORKER_RESULT_INVALID' end
                return reply
            end
            if lastProblem ~= bytes then stableSince = attempt end
            if attempt - stableSince >= 10 then return nil, 'LR_WORKER_RESULT_INVALID' end
            reserved, lastProblem = true, bytes
        elseif LrFileUtils.exists(path) == 'file' then
            reserved = true
            if (not ok or type(bytes) ~= 'string') and attempt >= 20 then
                return nil, 'LR_WORKER_RESULT_UNREADABLE'
            end
        end
        if not reserved then
            if exitCode == 1 then return nil, 'LR_WORKER_CLI_ERROR_WITHOUT_RESULT' end
            if attempt >= 50 then break end
        end
        if attempt < limit then LrTasks.sleep(0.1) end
    end
    return nil, 'LR_UPDATE_RESULT_TIMEOUT'
end

local function runUpdate(exe, temp, resultPath, id, lang, mode, release)
    if lang ~= 'en' and lang ~= 'pl' then return nil, 'LR_WORKER_CLI_ARGUMENTS_INVALID' end
    if not versionAvailable or not validVersion(pluginVersion) then return nil, 'LR_UPDATE_VERSION_MISMATCH' end
    if mode == 'install' and not validRelease(release) then return nil, 'LR_WORKER_RESULT_INVALID' end
    if LrFileUtils.exists(resultPath) then return nil, 'LR_WORKER_TEMP_COLLISION' end

    local args = ' --' .. mode .. ' ' .. id .. ' ' .. lang .. ' ' .. pluginVersion
    if mode == 'install' then args = args .. ' ' .. release end
    local command = commandInTemp(temp, '"' .. exe .. '"' .. args)
    if not command then return nil, 'LR_UPDATE_TEMP_UNSAFE' end
    local executed, exitCode = LrTasks.pcall(LrTasks.execute, command)
    if not executed or type(exitCode) ~= 'number' or exitCode == 9009 then
        return nil, 'LR_WORKER_CLI_START_FAILED'
    end
    -- Exit 2 includes failure to create the result. A file at that path may belong to another invocation.
    if exitCode == 2 then return nil, 'LR_WORKER_CLI_TRANSPORT_FAILED' end
    if exitCode ~= 0 and exitCode ~= 1 then return nil, 'LR_WORKER_CLI_EXIT_FAILED' end
    return awaitUpdate(resultPath, mode, id, exitCode)
end

local function validDiagnosticReport(path, id)
    if not LrPathUtils.isAbsolute(path) then return false end
    local normalized = path:gsub('/', '\\')
    local tail = normalized:match('^%a:\\(.+)$')
    if not tail or tail:find('[:*?<>|"]') then return false end
    for component in tail:gmatch('[^\\]+') do
        if component:match('[. ]$') then return false end
    end
    local suffix = '\\previewgenerator\\reports\\diagnostics-' .. id:lower() .. '.json'
    return normalized:lower():sub(-#suffix) == suffix and LrFileUtils.exists(path) == 'file'
end

local function runDiagnostics(exe, temp, resultPath, id)
    if LrFileUtils.exists(resultPath) then return nil, 'LR_WORKER_TEMP_COLLISION' end
    local command = commandInTemp(temp, 'call "' .. exe .. '" --diagnostics ' .. id)
    if not command then return nil, 'LR_DIAGNOSTICS_REPORT_TEMP_UNSAFE' end
    local executed, exitCode = LrTasks.pcall(LrTasks.execute, command)
    if not executed or (exitCode ~= 0 and exitCode ~= 1) then return nil, 'LR_DIAGNOSTICS_REPORT_START_FAILED' end
    if LrFileUtils.exists(resultPath) ~= 'file' then return nil, 'LR_WORKER_RESULT_MISSING' end
    local result, code = readResult(resultPath, 'diagnostics', id)
    if not result then return nil, code end
    if result.folder ~= '' then return nil, 'LR_WORKER_RESULT_INVALID' end
    if exitCode == 1 and result.status == 'ERROR' and result.report == '' then return result end
    if exitCode ~= 0 or result.status ~= 'OK' or result.code ~= 'LR_DIAGNOSTICS_REPORT_READY'
        or not validDiagnosticReport(result.report, id) then
        return nil, 'LR_WORKER_RESULT_INVALID'
    end
    return result
end

local function failedNames(path)
    local checked, kind = LrTasks.pcall(LrFileUtils.exists, path)
    if not checked or kind ~= 'file' then return nil end
    local body = readAndRemove(path)
    if not body then return nil end
    local names = {}
    for name in body:gsub('\r\n', '\n'):gmatch('[^\n]+') do
        if name ~= '.' and name ~= '..' and not name:find('[%z\1-\31\127:/\\]') then
            names[#names + 1] = name
        end
    end
    if #names > 0 then return table.concat(names, '\n') end
end

local function progressSample(path)
    if LrFileUtils.exists(path) ~= 'file' then return end
    local sample = LrFileUtils.readFile(path)
    -- The worker rewrites this file in place, so an incomplete read is normal.
    if type(sample) ~= 'string' or #sample > 33 then return end
    local done, total = sample:match('^([0-9]+)/([0-9]+)\n?$')
    done, total = tonumber(done), tonumber(total)
    if done and total and total > 0 and total <= 9007199254740991 and done <= total then
        return done, total
    end
end

local function runConversion(execute, progressPath, cancelPath, id, hooks, startedAt)
    local problems = {}
    local lastDone, lastTotal
    local now = LrDate.currentTime()
    local lastAdvance, nextHeartbeat = now, now + 30
    local function report(code, once, counts)
        if once and problems[code] then return end
        if once then problems[code] = true end
        counts = counts or {}
        counts.processed, counts.total = lastDone, lastTotal
        counts.idleMs = (now - lastAdvance) * 1000
        Diagnostics.log(id, 'progress', code, (now - startedAt) * 1000, counts)
    end
    local function reportCancelWrite(code, counts)
        now = LrDate.currentTime()
        report(code, true, counts)
    end
    local finished, executed, exitCode
    local launched, task = LrTasks.pcall(LrTasks.startAsyncTask, function()
        executed, exitCode = LrTasks.pcall(execute)
        finished = true
    end, 'Preview Generator worker')
    if not launched or task == false then
        report('LR_WORKER_PROCESS_SCHEDULE_FAILED')
        return false
    end

    -- This task owns the Lightroom scope. The child task only waits for Windows.
    local marker = 'cancel'
    local signaled, cancelAt, nextCancelAttempt, cancelDelayed, stalled
    local function display(callback, ...)
        if not LrTasks.pcall(callback, ...) then report('LR_WORKER_PROGRESS_DISPLAY_FAILED', true) end
    end
    while not finished do
        now = LrDate.currentTime()
        if not cancelAt then
            local read, canceled = LrTasks.pcall(hooks.isCanceled)
            if not read then report('LR_WORKER_CANCEL_CHECK_FAILED', true) end
            if read and canceled and not finished then
                cancelAt = now
                report('LR_WORKER_CANCEL_REQUESTED')
            end
        end
        if not finished and cancelAt then
            if not signaled and (not nextCancelAttempt or now >= nextCancelAttempt) then
                local ok, saved, _, detail = LrTasks.pcall(writeJob, cancelPath, marker, 2, reportCancelWrite)
                signaled = ok and saved
                if signaled then
                    report('LR_WORKER_CANCEL_SIGNAL_SENT')
                    display(cancelDelayed and hooks.cancelWaiting or hooks.cancellation, true)
                else
                    if not nextCancelAttempt then display(hooks.cancellation, false, detail) end
                    nextCancelAttempt = now + 1
                    report('LR_WORKER_CANCEL_SIGNAL_FAILED', true)
                end
            end
            if not finished and not cancelDelayed and now - cancelAt >= 10 then
                cancelDelayed = true
                report('LR_CANCEL_PENDING')
                display(hooks.cancelWaiting, signaled == true)
            end
        end
        if not cancelAt and not finished then
            local read, done, total = LrTasks.pcall(progressSample, progressPath)
            if not read then report('LR_WORKER_PROGRESS_READ_FAILED', true) end
            if not finished and read and done and (not lastDone or done > lastDone)
                and (not lastTotal or total == lastTotal) then
                lastDone, lastTotal = done, total
                if stalled then report('LR_WORKER_PROGRESS_RESUMED') end
                lastAdvance, stalled = now, false
                display(hooks.update, done, total)
            elseif not finished and not stalled and now - lastAdvance >= 60 then
                stalled = true
                report('LR_WORKER_NO_PROGRESS')
                display(hooks.waiting)
            end
        end
        if not finished then
            if now >= nextHeartbeat then
                report('LR_WORKER_HEARTBEAT')
                nextHeartbeat = now + 30
            end
            LrTasks.sleep(0.1)
        end
    end
    if signaled and not discardJob(cancelPath, marker) then
        now = LrDate.currentTime()
        report('LR_WORKER_CANCEL_CLEANUP_FAILED')
    end
    return executed, exitCode
end

-- The SDK may block inside a single filesystem call. Let Lightroom handle a
-- pending cancel before starting the next one. Log only fixed operation names.
local function probe(hooks, report, name, fn, argument)
    if not hooks then return fn(argument), nil end
    report('LR_WORKER_PROBE_' .. name .. '_STARTED')
    local start = LrDate.currentTime()
    local ok, value = LrTasks.pcall(fn, argument)
    local elapsed = (LrDate.currentTime() - start) * 1000
    if not ok then
        local counts = { idleMs = elapsed }
        Diagnostics.exception(counts, value)
        report('LR_WORKER_PROBE_' .. name .. '_FAILED', counts)
        return nil, 'LR_WORKER_UNEXPECTED'
    end
    if elapsed >= 1000 then
        report('LR_WORKER_PROBE_' .. name .. '_SLOW', { idleMs = elapsed })
        LrTasks.yield()
    end
    local read, canceled = LrTasks.pcall(hooks.isCanceled)
    if not read then return nil, 'LR_WORKER_CANCEL_CHECK_FAILED' end
    if canceled then
        report('LR_WORKER_PREFLIGHT_CANCELLED')
        return nil, 'LR_JOB_CANCELLED'
    end
    return value
end

local function run(id, lang, mode, selection, release, hooks, startedAt, report, approval)
    if not validId(id) then return nil, 'LR_WORKER_INVALID_ID' end
    if not WIN_ENV then return nil, 'LR_WORKER_WINDOWS_REQUIRED' end
    local exe = LrPathUtils.child(LrPathUtils.child(_PLUGIN.path, 'bin'), 'PreviewGeneratorWorker.exe')
    if not safeExe(exe) then return nil, 'LR_WORKER_UNSAFE_PATH' end
    local exeType, exeError = probe(hooks, report, 'EXE', LrFileUtils.exists, exe)
    if exeError then return nil, exeError end
    if exeType ~= 'file' then return nil, 'LR_WORKER_MISSING' end

    local temp, pathError = probe(hooks, report, 'TEMP_PATH', LrPathUtils.getStandardFilePath, 'temp')
    if pathError then return nil, pathError end
    if type(temp) ~= 'string' or not LrPathUtils.isAbsolute(temp) then
        return nil, 'LR_WORKER_TEMP_UNAVAILABLE'
    end
    local tempType, tempError = probe(hooks, report, 'TEMP_FOLDER', LrFileUtils.exists, temp)
    if tempError then return nil, tempError end
    if tempType ~= 'directory' then return nil, 'LR_WORKER_TEMP_UNAVAILABLE' end
    local base = LrPathUtils.child(temp, 'preview-' .. id)
    if mode == 'check' or mode == 'install' then
        return runUpdate(exe, temp, base .. '.result', id, lang, mode, release)
    elseif mode == 'diagnostics' then
        return runDiagnostics(exe, temp, base .. '.result', id)
    end
    report('LR_WORKER_TEMP_READY')
    if selection then
        report('LR_WORKER_TEMP_PATH_KEY_STARTED')
        local start = LrDate.currentTime()
        local sameFolder = Catalog.pathKey(temp) == Catalog.pathKey(selection.folder)
        report('LR_WORKER_TEMP_PATH_KEY_DONE', { idleMs = (LrDate.currentTime() - start) * 1000 })
        if sameFolder then return nil, 'LR_WORKER_TEMP_IS_SOURCE' end
    end
    local path, resultPath, progressPath = base .. '.json', base .. '.result', base .. '.progress'
    local failedPath, cancelPath = base .. '.failed', base .. '.cancel'
    local suffixes = { 'json', 'result', 'progress', 'failed', 'cancel' }
    local roles = { 1, 4, 5, 6, 2 }
    for index, suffix in ipairs(suffixes) do
        if hooks and hooks.checkingTemp and not LrTasks.pcall(hooks.checkingTemp, index, #suffixes) then
            return nil, 'LR_EXPORT_PROGRESS_UNAVAILABLE'
        end
        local exists, err = probe(hooks, report, suffix:upper(), LrFileUtils.exists, base .. '.' .. suffix)
        if err then return nil, err end
        if exists then return nil, 'LR_WORKER_TEMP_COLLISION', reportCollision(report, roles[index]) end
    end
    if hooks and hooks.beforeWrite then
        report('LR_WORKER_SOURCE_RECHECK_STARTED')
        local start = LrDate.currentTime()
        local current, issue, detail = hooks.beforeWrite()
        report('LR_WORKER_SOURCE_RECHECK_DONE', { idleMs = (LrDate.currentTime() - start) * 1000 })
        if not current then return nil, issue, detail end
    end
    report('LR_WORKER_JOB_WRITE_STARTED')
    local job = jobJson(lang, mode, selection, approval)
    local saved, saveError, detail = writeJob(path, job, 1, report)
    if not saved then return nil, saveError, detail end
    report('LR_WORKER_JOB_READY')

    -- CALL waits for the GUI executable and preserves its exit status in cmd.exe.
    local workerCommand = 'call "' .. exe .. '" --job ' .. id
    local command = commandInTemp(temp, workerCommand)
    if not command then report('LR_WORKER_TEMP_INHERITED') end
    local function execute()
        report('LR_WORKER_PROCESS_CALL_STARTED')
        return LrTasks.execute(command or workerCommand)
    end
    local executed, exitCode
    if hooks then
        executed, exitCode = runConversion(execute, progressPath, cancelPath, id, hooks, startedAt)
    else
        executed, exitCode = LrTasks.pcall(execute)
    end
    if executed and type(exitCode) == 'number' then
        report('LR_WORKER_PROCESS_EXITED', { exitCode = exitCode })
    else
        report('LR_WORKER_PROCESS_CALL_FAILED')
    end
    -- Exit 2 can indicate a collision reserving the result file.
    if not executed or type(exitCode) ~= 'number' or exitCode == 9009 or exitCode == 2 then
        discardJob(path, job)
        return nil, 'LR_WORKER_PROCESS_FAILED'
    end
    local checked, resultType = LrTasks.pcall(LrFileUtils.exists, resultPath)
    if not checked then return nil, 'LR_WORKER_RESULT_UNREADABLE' end
    if resultType ~= 'file' then
        discardJob(path, job)
        if exitCode ~= 0 then return nil, 'LR_WORKER_PROCESS_FAILED' end
        return nil, 'LR_WORKER_RESULT_MISSING'
    end
    local result, code = readResult(resultPath, mode, id)
    if not result then return nil, code end
    report('LR_WORKER_RESULT_READ')
    if exitCode ~= 0 and result.status ~= 'ERROR' then return nil, 'LR_WORKER_PROCESS_FAILED' end
    if result.status == 'REVIEW' then
        if approval then return nil, 'LR_SOURCE_REVIEW_STALE' end
        report(result.code)
        if hooks and hooks.isCanceled() then return nil, 'LR_JOB_CANCELLED' end
        local strings = Strings[lang]
        local path = LrPathUtils.child(selection.folder, selection.previewDirectory or '.previews-local')
        local info = path .. '\n\n' .. result.message .. '\n\n' .. strings.sourceReviewHint
        local answer = LrDialogs.confirm(strings.sourceReviewTitle, info, strings.sourceReviewAction, strings.cancel)
        if answer ~= 'ok' then return nil, 'LR_JOB_CANCELLED' end
        if hooks and hooks.recheckSource then
            local refreshed, issue, reason = hooks.recheckSource()
            if not refreshed then return nil, issue, reason end
            selection = refreshed
        end
        report('LR_SOURCE_REVIEW_APPROVED')
        return run(id, lang, mode, selection, release, hooks, startedAt, report, result.token)
    end
    if mode == 'source_folder' and result.status == 'OK' and result.code == 'LR_JOB_DONE' then
        local counts = result.counts
        local expected = selection and selection.photos and #selection.photos
        if not counts or counts.verified ~= counts.total or (expected and counts.total ~= expected) then
            result = { status = 'ERROR', code = 'LR_OUTPUT_UNVERIFIED', id = id, report = result.report }
        end
    end
    if result.status == 'ERROR' then
        result.failedNames = failedNames(failedPath)
    end
    return result
end
function Worker.wasCanceled(result, code)
    return code == 'LR_JOB_CANCELLED'
        or (result and result.status == 'ERROR' and result.code == 'LR_JOB_CANCELLED')
end

function Worker.run(id, lang, mode, selection, release, hooks)
    local start = LrDate.currentTime()
    local stage = (mode == 'install' or mode == 'check') and 'updates'
        or (mode == 'diagnostics' and 'diagnostics' or 'worker')
    local measureLog = stage == 'worker' and hooks ~= nil
    local previousLogMs
    local function report(code, values, elapsed)
        if previousLogMs then
            local withTiming = { previousWorkerLogMs = previousLogMs }
            if values then
                for key, value in pairs(values) do withTiming[key] = value end
            end
            values = withTiming
        end
        -- Carry this write's duration forward in the same worker's next event.
        local before = (measureLog or elapsed == nil) and LrDate.currentTime()
        Diagnostics.log(id, stage, code, elapsed or (before - start) * 1000, values)
        if measureLog then previousLogMs = (LrDate.currentTime() - before) * 1000 end
    end
    local counts
    if mode == 'open_folder' then
        counts = {}
        Diagnostics.paths(counts, nil, selection.folder)
    elseif selection then
        counts = { total = #selection.photos, quality = selection.quality or 80 }
    end
    -- Take the snapshot before logging the act of creating it.
    if mode ~= 'diagnostics' then report('LR_WORKER_STARTED', counts, 0) end
    local ok, result, code, detail = LrTasks.pcall(run, id, lang, mode, selection, release, hooks, start, report)
    if not ok then result, code, detail = nil, 'LR_WORKER_UNEXPECTED', nil end
    report(code or (result and result.code), counts)
    return result, code, detail
end

function Worker.openFolder(id, lang, path)
    return Worker.run(id, lang, 'open_folder', { folder = path })
end

return Worker
