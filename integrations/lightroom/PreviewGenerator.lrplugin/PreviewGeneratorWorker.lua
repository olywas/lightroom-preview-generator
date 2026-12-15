local LrFileUtils = import 'LrFileUtils'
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

local function jobJson(lang, mode, selection, destination)
    local head = '{"version":1,"lang":' .. jsonString(lang) .. ',"mode":' .. jsonString(mode)

    local records = {}
    for _, photo in ipairs(selection.photos) do
        local extra = ''
        if mode == 'folder_export' or mode == 'source_folder' then
            extra = ',"flag":' .. tostring(photo.flag or 'null')
                .. ',"ai":' .. (photo.ai == nil and 'null' or tostring(photo.ai))
            if mode == 'folder_export' and photo.rendered_name then
                extra = extra .. ',"rendered_name":' .. jsonString(photo.rendered_name)
            end
        end
        records[#records + 1] = string.format('{"name":%s,"rating":%s,"selected":%s%s}',
            jsonString(photo.name), tostring(photo.rating or 'null'), photo.selected and 'true' or 'false', extra)
    end
    local output = mode == 'source_folder' and ',"full_snapshot":true,"preview_directory":' .. jsonString(selection.previewDirectory)
        or ',"destination":' .. (destination and jsonString(destination) or 'null')
    return head .. ',"folder":' .. jsonString(selection.folder) .. output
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

local function ioFailed(ok, result, detail, number)
    -- A bare nil leaves the outcome unconfirmed. Verify the file before using it.
    return not ok or result == false or (result == nil and (detail ~= nil or number ~= nil))
end

local function discardJob(path, body, allowPartial)
    LrTasks.pcall(function()
        if LrFileUtils.exists(path) ~= 'file' then return end
        local bytes = LrFileUtils.readFile(path)
        if type(bytes) == 'string' and (bytes == body or (allowPartial and bytes == body:sub(1, #bytes))) then
            LrFileUtils.delete(path)
        end
    end)
end

local function writeJob(path, body)
    -- Lightroom's Windows Lua runtime passes the exclusive binary mode to fopen.
    local opened, file = LrTasks.pcall(io.open, path, 'wbx')
    if not opened or not file then
        if LrFileUtils.exists(path) then return nil, 'LR_WORKER_TEMP_COLLISION' end
        if path:find('[\128-\255]') then return nil, 'LR_WORKER_TEMP_PATH_WRITE_FAILED' end
        return nil, 'LR_WORKER_JOB_OPEN_FAILED'
    end

    local writeFailed = ioFailed(LrTasks.pcall(function() return file:write(body) end))
    local closeFailed = ioFailed(LrTasks.pcall(function() return file:close() end))
    if writeFailed or closeFailed then
        discardJob(path, body, true)
        return nil, writeFailed and 'LR_WORKER_JOB_WRITE_FAILED' or 'LR_WORKER_JOB_CLOSE_FAILED'
    end
    local read, bytes = LrTasks.pcall(LrFileUtils.readFile, path)
    if not read or bytes ~= body then
        discardJob(path, body, true)
        return nil, 'LR_WORKER_JOB_READBACK_FAILED'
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

local function parseResult(body, mode, id)
    if type(body) ~= 'string' or #body > 16384 then return nil end
    local status, code, message, folder, report, tail = body:match('^([^\n]+)\n([^\n]+)\n([^\n]+)\n([^\n]*)\n([^\n]*)(.*)$')
    if not status or not code:match('^[A-Z0-9_]+$') or #code > 96 then return nil end
    if (message .. folder .. report):find('[%z\1-\31\127]') then return nil end
    local release
    if mode == 'check' and status == 'UPDATE' then
        release = tail:match('^\n([^\n]+)\n?$')
        if not validRelease(release) then return nil end
    else
        if tail ~= '' and tail ~= '\n' then return nil end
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
    return { status = status, code = code, message = message, folder = folder, report = report, release = release, id = id }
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
    local result = parseResult(body, mode, id)
    if not result then return nil, 'LR_WORKER_RESULT_INVALID' end
    return result
end

-- cmd.exe receives only a validated executable, the SDK temp directory and ASCII tokens.
-- The two SETs are scoped to this child shell. No change to Windows or Lightroom.
local function safeUpdateTemp(path)
    return not path:find('[%z\1-\31\127"%%!&|<>%^]') and #path <= 1800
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

    if not safeUpdateTemp(temp) then return nil, 'LR_UPDATE_TEMP_UNSAFE' end
    local args = ' --' .. mode .. ' ' .. id .. ' ' .. lang .. ' ' .. pluginVersion
    if mode == 'install' then args = args .. ' ' .. release end
    local command = 'set "TMP=' .. temp .. '"&&set "TEMP=' .. temp .. '"&&"' .. exe .. '"' .. args
    if #command > 8000 then return nil, 'LR_UPDATE_TEMP_UNSAFE' end
    local executed, exitCode = LrTasks.pcall(LrTasks.execute, command)
    if not executed or type(exitCode) ~= 'number' or exitCode == 9009 then
        return nil, 'LR_WORKER_CLI_START_FAILED'
    end
    -- Exit 2 includes failure to create the result. A file at that path may belong to another invocation.
    if exitCode == 2 then return nil, 'LR_WORKER_CLI_TRANSPORT_FAILED' end
    if exitCode ~= 0 and exitCode ~= 1 then return nil, 'LR_WORKER_CLI_EXIT_FAILED' end
    return awaitUpdate(resultPath, mode, id, exitCode)
end

local function failedNames(path)
    if LrFileUtils.exists(path) ~= 'file' then return nil end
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

local function watchProgress(path, update)
    local watching = true
    LrTasks.pcall(LrTasks.startAsyncTask, function()
        local lastDone, lastTotal = -1, 0
        while watching do
            local ok, sample = LrTasks.pcall(function()
                if LrFileUtils.exists(path) == 'file' then return LrFileUtils.readFile(path) end
            end)
            if watching and ok and type(sample) == 'string' and #sample <= 33 then
                local done, total = sample:match('^([0-9]+)/([0-9]+)\n?$')
                done, total = tonumber(done), tonumber(total)
                if done and total and total > 0 and total <= 9007199254740991 and done <= total
                    and done >= lastDone and (done ~= lastDone or total ~= lastTotal) then
                    lastDone, lastTotal = done, total
                    LrTasks.pcall(update, done, total)
                end
            end
            if watching then LrTasks.sleep(0.35) end
        end
    end, 'Preview Generator progress')
    return function() watching = false end
end

local function run(id, lang, mode, selection, destination, release, updateProgress)
    if not validId(id) then return nil, 'LR_WORKER_INVALID_ID' end
    if not WIN_ENV then return nil, 'LR_WORKER_WINDOWS_REQUIRED' end
    local exe = LrPathUtils.child(LrPathUtils.child(_PLUGIN.path, 'bin'), 'PreviewGeneratorWorker.exe')
    if not safeExe(exe) then return nil, 'LR_WORKER_UNSAFE_PATH' end
    if LrFileUtils.exists(exe) ~= 'file' then return nil, 'LR_WORKER_MISSING' end

    local temp = LrPathUtils.getStandardFilePath('temp')
    if type(temp) ~= 'string' or not LrPathUtils.isAbsolute(temp) or LrFileUtils.exists(temp) ~= 'directory' then
        return nil, 'LR_WORKER_TEMP_UNAVAILABLE'
    end
    local base = LrPathUtils.child(temp, 'preview-' .. id)
    if mode == 'check' or mode == 'install' then
        return runUpdate(exe, temp, base .. '.result', id, lang, mode, release)
    end
    if selection and Catalog.pathKey(temp) == Catalog.pathKey(selection.folder) then
        return nil, 'LR_WORKER_TEMP_IS_SOURCE'
    end
    if destination and (not LrPathUtils.isAbsolute(destination) or LrFileUtils.exists(destination) ~= 'directory') then
        return nil, 'LR_WORKER_DESTINATION_UNAVAILABLE'
    end

    local path, resultPath, progressPath = base .. '.json', base .. '.result', base .. '.progress'
    local failedPath = base .. '.failed'
    if LrFileUtils.exists(path) or LrFileUtils.exists(resultPath)
        or LrFileUtils.exists(progressPath) or LrFileUtils.exists(failedPath) then
        return nil, 'LR_WORKER_TEMP_COLLISION'
    end
    local job = jobJson(lang, mode, selection, destination)
    local saved, saveError = writeJob(path, job)
    if not saved then return nil, saveError end

    local stopWatching = updateProgress and watchProgress(progressPath, updateProgress)
    -- Lightroom's Windows shell needs a second pair of quotes around the full command line.
    local executed, exitCode = LrTasks.pcall(LrTasks.execute, '""' .. exe .. '" --job ' .. id .. '"')
    if stopWatching then stopWatching() end
    -- Exit 2 can indicate a collision reserving the result file.
    if not executed or type(exitCode) ~= 'number' or exitCode == 9009 or exitCode == 2 then
        discardJob(path, job)
        return nil, 'LR_WORKER_PROCESS_FAILED'
    end
    if LrFileUtils.exists(resultPath) ~= 'file' then
        if exitCode ~= 0 then
            discardJob(path, job)
            return nil, 'LR_WORKER_PROCESS_FAILED'
        end
        return nil, 'LR_WORKER_RESULT_MISSING'
    end
    local result, code = readResult(resultPath, mode, id)
    if not result then return nil, code end
    if exitCode ~= 0 and result.status ~= 'ERROR' then return nil, 'LR_WORKER_PROCESS_FAILED' end
    if result.status == 'ERROR' and result.code == 'LR_JOB_INCOMPLETE' then
        result.failedNames = failedNames(failedPath)
    end
    return result
end

function Worker.run(id, lang, mode, selection, destination, release, updateProgress)
    local start = LrDate.currentTime()
    local stage = (mode == 'install' or mode == 'check') and 'updates' or 'worker'
    local counts = selection and { total = #selection.photos, quality = selection.quality or 80 }
    Diagnostics.log(id, stage, 'LR_WORKER_STARTED', 0, counts)
    local ok, result, code = LrTasks.pcall(run, id, lang, mode, selection, destination, release, updateProgress)
    if not ok then result, code = nil, 'LR_WORKER_UNEXPECTED' end
    Diagnostics.log(id, stage, code or (result and result.code), (LrDate.currentTime() - start) * 1000, counts)
    return result, code
end

return Worker
