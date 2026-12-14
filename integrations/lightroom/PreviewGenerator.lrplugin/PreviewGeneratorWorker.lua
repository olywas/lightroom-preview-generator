local LrFileUtils = import 'LrFileUtils'
local LrPathUtils = import 'LrPathUtils'
local LrTasks = import 'LrTasks'
local uuidAvailable, LrUUID = pcall(import, 'LrUUID')
local Catalog = require 'PreviewGeneratorCatalog'

local Worker = {}

local function jsonString(value)
    local escaped = value:gsub('[%z\1-\31\\"]', function(char)
        if char == '\\' or char == '"' then return '\\' .. char end
        return string.format('\\u%04x', string.byte(char))
    end)
    return '"' .. escaped .. '"'
end

local function jobJson(lang, mode, selection, destination, release)
    local head = '{"version":1,"lang":' .. jsonString(lang) .. ',"mode":' .. jsonString(mode)
    if mode == 'check' then return head .. '}\n' end
    if mode == 'install' then return head .. ',"release":' .. jsonString(release) .. '}\n' end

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

local function writeJob(path, staging, body)
    local file = io.open(staging, 'wb')
    if not file then
        if staging:find('[\128-\255]') then return nil, 'LR_WORKER_TEMP_PATH_WRITE_FAILED' end
        return nil, 'LR_WORKER_WRITE_FAILED'
    end
    local wrote, written = pcall(file.write, file, body)
    local closed, closeResult = pcall(file.close, file)
    if wrote and written and closed and closeResult then
        local moved, moveResult = LrTasks.pcall(LrFileUtils.move, staging, path)
        if moved and moveResult then return true end
    end
    LrTasks.pcall(LrFileUtils.delete, staging)
    if LrFileUtils.exists(path) then return nil, 'LR_WORKER_TEMP_COLLISION' end
    return nil, 'LR_WORKER_WRITE_FAILED'
end

local function validRelease(hash)
    return type(hash) == 'string' and #hash == 64 and hash:match('^[0-9A-Fa-f]+$')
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
    if mode == 'install' and not validRelease(release) then return nil, 'LR_WORKER_RESULT_INVALID' end

    local temp = LrPathUtils.getStandardFilePath('temp')
    if type(temp) ~= 'string' or not LrPathUtils.isAbsolute(temp) or LrFileUtils.exists(temp) ~= 'directory' then
        return nil, 'LR_WORKER_TEMP_UNAVAILABLE'
    end
    if selection and Catalog.pathKey(temp) == Catalog.pathKey(selection.folder) then
        return nil, 'LR_WORKER_TEMP_IS_SOURCE'
    end
    if destination and (not LrPathUtils.isAbsolute(destination) or LrFileUtils.exists(destination) ~= 'directory') then
        return nil, 'LR_WORKER_DESTINATION_UNAVAILABLE'
    end

    local base = LrPathUtils.child(temp, 'preview-' .. id)
    local path, staging, resultPath, progressPath = base .. '.json', base .. '.tmp', base .. '.result', base .. '.progress'
    local failedPath = base .. '.failed'
    if LrFileUtils.exists(path) or LrFileUtils.exists(staging) or LrFileUtils.exists(resultPath)
        or LrFileUtils.exists(progressPath) or LrFileUtils.exists(failedPath) then
        return nil, 'LR_WORKER_TEMP_COLLISION'
    end
    local job = jobJson(lang, mode, selection, destination, release)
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
    local body = readAndRemove(resultPath)
    if not body then return nil, 'LR_WORKER_RESULT_UNREADABLE' end
    local result = parseResult(body, mode, id)
    if not result then return nil, 'LR_WORKER_RESULT_INVALID' end
    if (not executed or exitCode ~= 0) and result.status ~= 'ERROR' then return nil, 'LR_WORKER_PROCESS_FAILED' end
    if result.status == 'ERROR' and result.code == 'LR_JOB_INCOMPLETE' then
        result.failedNames = failedNames(failedPath)
    end
    return result
end

return Worker
