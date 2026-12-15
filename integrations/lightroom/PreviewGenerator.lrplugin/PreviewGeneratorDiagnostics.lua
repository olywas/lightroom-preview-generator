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
local segment, writing
local stages = {
    catalog = true, export = true, generate = true, progress = true, render = true, retry = true,
    statistics = true, updates = true, worker = true,
}
local counterKeys = {
    'total', 'exported', 'failed', 'skipped', 'quality', 'entryCount', 'fileCount', 'folderCount', 'originalCount',
    'rawCount', 'jpegCount', 'xmpCount', 'otherCount', 'catalogCount', 'pickedCount',
    'rejectedCount', 'ratedCount', 'selectedCount', 'selectedRatedCount', 'selectedVirtualCount', 'selectedUnknownCount',
}
local statusKeys = { 'entryStatus', 'diskStatus', 'catalogStatus', 'membershipStatus', 'ratingsStatus', 'flagsStatus', 'selectionStatus' }
local knownStatuses = { complete = true, partial = true, unavailable = true }
local function uuid(id)
    return type(id) == 'string' and id:match('^%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$')
end

local function boundedInteger(value)
    return type(value) == 'number' and value >= 0 and value <= 2147483647 and math.floor(value + 0.5)
end

local function record(id, stage, code, elapsedMs, counts, unixTime)
    if not stages[stage] then stage = 'unknown' end
    if code ~= 'OK' and (type(code) ~= 'string' or #code > 96 or not code:match('^LR_[A-Z0-9_]+$')) then
        code = 'LR_DIAGNOSTICS_UNKNOWN_CODE'
    end
    local fields = {
        component,
        string.format('"version":"%s","stage":"%s","code":"%s","unix_time":%.0f',
            version, stage, code, math.floor(unixTime)),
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
    if previous then LrTasks.pcall(function() previous.file:close() end) end
    return previous
end

local function append(row, unixTime)
    if segment and segment.bytes + #row > segmentBytes then closeSegment() end
    if not segment then
        local folder = directory()
        if not folder then return false end
        local name = string.format('lightroom-%.0f.jsonl', unixTime * 1000)
        local path = LrFileUtils.chooseUniqueFileName(LrPathUtils.child(folder, name))
        -- Only write to a newly created file. A pre-existing path can never be opened for writing.
        local file = io.open(path, 'wbx')
        if not file then return false end
        segment = { file = file, path = path, folder = folder, bytes = 0 }
    end
    local written, writeError = segment.file:write(row)
    if written == false or (written == nil and writeError ~= nil) then return false end
    local flushed, flushError = segment.file:flush()
    if flushed == false or (flushed == nil and flushError ~= nil) then return false end
    if segment.bytes == 0 and not rotate(segment.folder, segment.path) then return false end
    segment.bytes = segment.bytes + #row
    return true
end

function Diagnostics.log(id, stage, code, elapsedMs, counts)
    if writing then return nil, 'LR_DIAGNOSTICS_WRITE_FAILED' end
    writing = true
    local row
    local ok, written = LrTasks.pcall(function()
        local unixTime = LrDate.timeToPosixDate(LrDate.currentTime())
        row = record(id, stage, code, elapsedMs, counts, unixTime)
        return append(row, unixTime)
    end)
    if not ok or not written then
        local previous = closeSegment()
        if previous and previous.bytes == 0 then
            LrTasks.pcall(function()
                local actual = LrFileUtils.readFile(previous.path)
                if type(actual) == 'string' and actual == row:sub(1, #actual) then
                    LrFileUtils.delete(previous.path)
                end
            end)
        end
    end
    writing = false
    if ok and written then return true end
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

function Diagnostics.sectionsForTopOfDialog(f)
    return {
        {
            title = LOC '$$$/PreviewGenerator/Diagnostics/Title=Diagnostics',
            f:static_text {
                title = LOC '$$$/PreviewGenerator/Diagnostics/Hint=Logs stay on this computer. You can share them manually.',
            },
            f:push_button {
                title = LOC '$$$/PreviewGenerator/Diagnostics/Open=Show diagnostics folder',
                action = Diagnostics.open,
            },
        },
    }
end

return Diagnostics
