assert(_VERSION == 'Lua 5.1', 'Diagnostics require Lua 5.1')

local plugin = '/PreviewGenerator.lrplugin/'
local home = 'C:\\Fake Profile'
local logs = home .. '\\AppData\\Local\\PreviewGenerator\\Logs'
local eventId = '20ad9e2b-6e16-4443-82df-359f2d806588'
local private = 'D:\\Prywatna sesja\\zdjecie.CR3'

local function sandbox(options)
    options = options or {}
    local files, messages, revealed, folders = {}, {}, {}, {}
    local serial = 0
    local function listFiles(dir)
        assert(dir == logs)
        return function(_, previous) return next(files, previous) end
    end
    local modules = {
        LrDate = { currentTime = function() return 1.25 end, timeToPosixDate = function(time) return time + 978307200 end },
        LrTasks = { pcall = pcall, startAsyncTask = function(action) action() end },
        LrDialogs = { message = function(title, body) messages[#messages + 1] = { title, body } end },
        LrShell = { revealInShell = function(path) revealed[#revealed + 1] = path end },
        LrPathUtils = {
            getStandardFilePath = function(which) assert(which == 'home'); return home end,
            child = function(base, child) return base .. '\\' .. child end,
            isAbsolute = function(path) return path:match('^%a:\\') ~= nil end,
            leafName = function(path) return path:match('[^\\]+$') end,
        },
        LrFileUtils = {
            exists = function(path) return files[path] and 'file' or folders[path] and 'directory' or false end,
            createAllDirectories = function(path) assert(path == logs); folders[path] = true end,
            chooseUniqueFileName = function(path)
                if not files[path] then return path end
                return path:gsub('%.jsonl$', '-' .. (serial + 1) .. '.jsonl')
            end,
            fileAttributes = function(path)
                local file = assert(files[path])
                return { fileSize = #file.body, fileModificationDate = file.mtime }
            end,
            files = listFiles,
            readFile = function(path) return assert(files[path]).body end,
            delete = function(path) files[path] = nil; return true end,
        },
    }
    local function openExclusive(path, mode)
        assert(path:sub(1, #logs + 1) == logs .. '\\', 'Log outside local diagnostics directory')
        assert(mode == 'wbx', 'Creation must refuse to overwrite existing files')
        if options.openError then error(private) end
        if files[path] then return nil, 'File exists' end
        serial = serial + 1
        local file = { mtime = serial, body = '' }
        files[path] = file
        return {
            write = function(_, body)
                if options.writeError then error(private) end
                file.body = file.body .. body
                return true
            end,
            flush = function() return true end,
            close = function() return true end,
        }
    end
    local environment = setmetatable({ WIN_ENV = options.windows ~= false, io = { open = openExclusive } }, { __index = _G })
    environment.import = function(name) return assert(modules[name], name) end
    environment.LOC = function(key) return key:match('=(.*)$') end
    local function load(name)
        return setfenv(assert(loadfile(plugin .. name .. '.lua')), environment)()
    end
    environment.require = load
    return load, files, revealed, messages
end

do
    local load, files, revealed = sandbox()
    local diagnostics = load('PreviewGeneratorDiagnostics')
    assert(diagnostics.log(eventId, 'export', 'LR_EXPORT_OUTPUT_MISSING', 21.6, {
        exported = 8, failed = 1, total = 9, quality = 80, folder = private, [private] = 50,
    }))
    local path, file = next(files)
    assert(file.body:find('"event_id":"' .. eventId .. '"', 1, true))
    assert(file.body:find('"code":"LR_EXPORT_OUTPUT_MISSING"', 1, true))
    assert(file.body:find('"stage":"export"', 1, true))
    assert(file.body:find('"unix_time":978307201', 1, true))
    assert(file.body:find('"elapsed_ms":22', 1, true))
    assert(file.body:find('"quality":80', 1, true))
    assert(file.body:find('"exported":8', 1, true))
    local manifest = load('Info')
    local version = manifest.VERSION
    assert(file.body:find(('"version":"%d.%d.%d"'):format(version.major, version.minor, version.revision), 1, true))
    assert(file.body:sub(-1) == '\n' and not file.body:find('Prywatna', 1, true))

    assert(diagnostics.log(private, private, private, -1, { failed = private }))
    assert(file.body:find('LR_DIAGNOSTICS_UNKNOWN_CODE', 1, true))
    assert(not file.body:find('Prywatna', 1, true), 'Untrusted texts must never reach diagnostic files')
    assert(select(2, file.body:gsub('\n', '')) == 2, 'Two events produce two newline-separated JSON records')

    assert(manifest.LrPluginInfoProvider == 'PreviewGeneratorDiagnostics.lua')
    assert(#manifest.LrLibraryMenuItems == 3 and manifest.LrLibraryMenuItems[3].file == 'OpenDiagnostics.lua')
    load('OpenDiagnostics')
    assert(revealed[1] == path, 'Menu reveals the log in the local diagnostics directory')
    local view = { push_button = function(_, value) return value end, static_text = function(_, value) return value end }
    local sections = diagnostics.sectionsForTopOfDialog(view)
    sections[1][2].action()
    assert(revealed[2] == path, 'Plug-in Manager reveals the same diagnostic destination')
end

do
    local load, files = sandbox()
    local diagnostics = load('PreviewGeneratorDiagnostics')
    assert(diagnostics.log(eventId, 'progress', 'LR_EXPORT_PROGRESS_UNAVAILABLE', 8))
    local _, file = next(files)
    assert(file.body:find('"stage":"progress","code":"LR_EXPORT_PROGRESS_UNAVAILABLE"', 1, true))
    assert(file.body:find('"event_id":"' .. eventId .. '"', 1, true))
end

do
    local load, files = sandbox()
    local diagnostics = load('PreviewGeneratorDiagnostics')
    local workerReport = logs .. '\\job-' .. eventId .. '.json'
    local foreign = logs .. '\\lightroom-1000000000.jsonl'
    files[workerReport] = { body = 'Worker data', mtime = 1 }
    files[foreign] = { body = 'Other data', mtime = 1 }
    for i = 1, 1500 do
        assert(diagnostics.log(eventId, 'render', 'OK', i, { exported = i }))
    end
    local bytes, segments = 0, 0
    for path, file in pairs(files) do
        if path ~= workerReport and path ~= foreign then
            assert(#file.body <= 65536, 'A diagnostic segment must stay bounded')
            bytes = bytes + #file.body
            segments = segments + 1
        end
    end
    assert(segments > 1 and segments <= 4 and bytes <= 262144, 'Rotate a bounded number of segments')
    assert(files[workerReport].body == 'Worker data' and files[foreign].body == 'Other data', 'Preserve reports and foreign files')
end

do
    for _, failure in ipairs { { openError = true }, { writeError = true } } do
        local load, files, _, messages = sandbox(failure)
        local diagnostics = load('PreviewGeneratorDiagnostics')
        local oldest = logs .. '\\lightroom-1000000000.jsonl'
        for i = 0, 3 do
            files[logs .. '\\lightroom-' .. (1000000000 + i) .. '.jsonl'] = {
                body = '{"component":"PreviewGeneratorLightroom","code":"OK"}\n', mtime = i + 1,
            }
        end
        local ok, code = diagnostics.log(eventId, 'statistics', 'OK', 500, { originalCount = 990 })
        assert(not ok and code == 'LR_DIAGNOSTICS_WRITE_FAILED', 'Unwritable disk must return a stable code')
        assert(#messages == 0, 'Writing a log in the background does not open a dialog')
        assert(files[oldest], 'A failed new segment must preserve older diagnostics')
    end
    local load, files, _, messages = sandbox { windows = false }
    local diagnostics = load('PreviewGeneratorDiagnostics')
    assert(not diagnostics.log(eventId, 'export', 'OK'))
    assert(next(files) == nil)
    diagnostics.open()
    assert(messages[1][2]:find('LR_DIAGNOSTICS_OPEN_FAILED', 1, true))
end

print('OK: private, bounded and manually accessible local diagnostics (Lua 5.1)')
