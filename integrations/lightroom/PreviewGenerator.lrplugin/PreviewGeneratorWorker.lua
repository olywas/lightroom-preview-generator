local LrFileUtils = import 'LrFileUtils'
local LrPathUtils = import 'LrPathUtils'
local LrTasks = import 'LrTasks'
local uuidAvailable, LrUUID = pcall(import, 'LrUUID')
local Catalog = require 'PreviewGeneratorCatalog'
local versionAvailable, pluginVersion = pcall(require, 'PreviewGeneratorVersion')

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
        records[#records + 1] = string.format('{"name":%s,"rating":%d,"selected":%s}',
            jsonString(photo.name), photo.rating, photo.selected and 'true' or 'false')
    end
    return head .. ',"folder":' .. jsonString(selection.folder)
        .. ',"destination":' .. (destination and jsonString(destination) or 'null')
        .. ',"quality":80,"photos":[' .. table.concat(records, ',') .. ']}\n'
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

local function jobMatches(path, body)
    local read, bytes = LrTasks.pcall(LrFileUtils.readFile, path)
    return read and bytes == body
end

local function publishJob(path, staging)
    if LrFileUtils.exists(path) then return 'LR_WORKER_TEMP_COLLISION' end
    local failed = ioFailed(LrTasks.pcall(LrFileUtils.move, staging, path))
    local published = LrFileUtils.exists(path)
    if not published then return 'LR_WORKER_JOB_MOVE_FAILED' end
    if failed or published ~= 'file' or LrFileUtils.exists(staging) then
        return 'LR_WORKER_TEMP_COLLISION'
    end
end

local function writeJob(path, staging, body)
    local opened, file = LrTasks.pcall(io.open, staging, 'wb')
    if not opened or not file then
        if staging:find('[\128-\255]') then return nil, 'LR_WORKER_TEMP_PATH_WRITE_FAILED' end
        return nil, 'LR_WORKER_JOB_OPEN_FAILED'
    end

    local function discard(code)
        LrTasks.pcall(function()
            if LrFileUtils.exists(staging) == 'file' then LrFileUtils.delete(staging) end
        end)
        return nil, code
    end

    local writeFailed = ioFailed(LrTasks.pcall(function() return file:write(body) end))
    local closeFailed = ioFailed(LrTasks.pcall(function() return file:close() end))
    if writeFailed then return discard('LR_WORKER_JOB_WRITE_FAILED') end
    if closeFailed then return discard('LR_WORKER_JOB_CLOSE_FAILED') end
    if not jobMatches(staging, body) then return discard('LR_WORKER_JOB_READBACK_FAILED') end

    local moved, moveError = LrTasks.pcall(publishJob, path, staging)
    if not moved then return discard('LR_WORKER_JOB_MOVE_FAILED') end
    if moveError then return discard(moveError) end
    if not jobMatches(path, body) then return nil, 'LR_WORKER_JOB_PUBLISH_VERIFY_FAILED' end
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

local function runUpdate(exe, resultPath, id, lang, mode, release)
    if lang ~= 'en' and lang ~= 'pl' then return nil, 'LR_WORKER_CLI_ARGUMENTS_INVALID' end
    if not versionAvailable or not validVersion(pluginVersion) then return nil, 'LR_UPDATE_VERSION_MISMATCH' end
    if mode == 'install' and not validRelease(release) then return nil, 'LR_WORKER_RESULT_INVALID' end
    if LrFileUtils.exists(resultPath) then return nil, 'LR_WORKER_TEMP_COLLISION' end

    -- Quote the complete Windows command. The only operands are validated ASCII tokens.
    local args = ' --' .. mode .. ' ' .. id .. ' ' .. lang .. ' ' .. pluginVersion
    if mode == 'install' then args = args .. ' ' .. release end
    local executed, exitCode = LrTasks.pcall(LrTasks.execute, '""' .. exe .. '"' .. args .. '"')
    if not executed or type(exitCode) ~= 'number' or exitCode == 9009 then
        return nil, 'LR_WORKER_CLI_START_FAILED'
    end
    -- Exit 2 includes failure to create the result. A file at that path may belong to another invocation.
    if exitCode == 2 then return nil, 'LR_WORKER_CLI_TRANSPORT_FAILED' end
    if exitCode ~= 0 and exitCode ~= 1 then return nil, 'LR_WORKER_CLI_EXIT_FAILED' end
    if LrFileUtils.exists(resultPath) ~= 'file' then
        if exitCode == 1 then return nil, 'LR_WORKER_CLI_ERROR_WITHOUT_RESULT' end
        return nil, 'LR_WORKER_RESULT_MISSING'
    end
    local result, code = readResult(resultPath, mode, id)
    if not result then return nil, code end
    if (exitCode == 1) ~= (result.status == 'ERROR') then return nil, 'LR_WORKER_RESULT_INVALID' end
    return result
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

function Worker.run(id, lang, mode, selection, destination, release, updateProgress)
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
        return runUpdate(exe, base .. '.result', id, lang, mode, release)
    end
    if selection and Catalog.pathKey(temp) == Catalog.pathKey(selection.folder) then
        return nil, 'LR_WORKER_TEMP_IS_SOURCE'
    end
    if destination and (not LrPathUtils.isAbsolute(destination) or LrFileUtils.exists(destination) ~= 'directory') then
        return nil, 'LR_WORKER_DESTINATION_UNAVAILABLE'
    end

    local path, staging, resultPath, progressPath = base .. '.json', base .. '.tmp', base .. '.result', base .. '.progress'
    local failedPath = base .. '.failed'
    if LrFileUtils.exists(path) or LrFileUtils.exists(staging) or LrFileUtils.exists(resultPath)
        or LrFileUtils.exists(progressPath) or LrFileUtils.exists(failedPath) then
        return nil, 'LR_WORKER_TEMP_COLLISION'
    end
    local job = jobJson(lang, mode, selection, destination)
    local saved, saveError = writeJob(path, staging, job)
    if not saved then return nil, saveError end

    local stopWatching = updateProgress and watchProgress(progressPath, updateProgress)
    -- Lightroom's Windows shell needs a second pair of quotes around the full command line.
    local executed, exitCode = LrTasks.pcall(LrTasks.execute, '""' .. exe .. '" --job ' .. id .. '"')
    if stopWatching then stopWatching() end
    if LrFileUtils.exists(resultPath) ~= 'file' then
        if not executed or exitCode ~= 0 then
            -- A process that failed to start never claimed this job. Preserve changed contents.
            LrTasks.pcall(function()
                if LrFileUtils.exists(path) == 'file' and LrFileUtils.readFile(path) == job then
                    LrFileUtils.delete(path)
                end
            end)
            return nil, 'LR_WORKER_PROCESS_FAILED'
        end
        return nil, 'LR_WORKER_RESULT_MISSING'
    end
    local result, code = readResult(resultPath, mode, id)
    if not result then return nil, code end
    if (not executed or exitCode ~= 0) and result.status ~= 'ERROR' then return nil, 'LR_WORKER_PROCESS_FAILED' end
    if result.status == 'ERROR' and result.code == 'LR_JOB_INCOMPLETE' then
        result.failedNames = failedNames(failedPath)
    end
    return result
end

return Worker
