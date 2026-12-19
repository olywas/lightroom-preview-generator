assert(_VERSION == 'Lua 5.1', 'Diagnostics require Lua 5.1')

local plugin = '/PreviewGenerator.lrplugin/'
local home = 'C:\\Fake Profile'
local logs = home .. '\\AppData\\Local\\PreviewGenerator\\Logs'
local eventId = '20ad9e2b-6e16-4443-82df-359f2d806588'
local private = 'D:\\Prywatna sesja\\zdjecie.CR3'
local temp = home .. '\\AppData\\Local\\Temp'
local pluginPath = 'C:\\Program Files\\Preview Generator\\PreviewGenerator.lrplugin'
local exe = pluginPath .. '\\bin\\PreviewGeneratorWorker.exe'
local resultPath = temp .. '\\preview-' .. eventId .. '.result'
local reportPath = home .. '\\AppData\\Local\\PreviewGenerator\\Reports\\diagnostics-' .. eventId .. '.json'

local function successReply(path)
    return 'OK\nLR_DIAGNOSTICS_REPORT_READY\nZapisano raport.\n\n' .. path .. '\n'
end

local function sandbox(options)
    options = options or {}
    local files, messages, revealed, folders = {}, {}, {}, { [temp] = true }
    local commands, tasks, dialogs, bezels = {}, {}, {}, {}
    local serial = 0
    local function listFiles(dir)
        assert(dir == logs)
        return function(_, previous) return next(files, previous) end
    end
    local modules = {
        LrDate = { currentTime = function() return 1.25 end, timeToPosixDate = function(time) return time + 978307200 end },
        LrTasks = {
            pcall = pcall,
            startAsyncTask = function(action, name)
                if name == 'Preview Generator diagnostics report' and options.queued then
                    tasks[#tasks + 1] = action
                else action() end
            end,
            execute = function(command)
                commands[#commands + 1] = command
                local prefix = 'set "TMP=' .. temp .. '"&&set "TEMP=' .. temp .. '"&&call "' .. exe .. '"'
                assert(command == prefix .. ' --diagnostics ' .. eventId, 'Nieoczekiwane polecenie mostka diagnostyki')
                if options.missingResult then return 0 end
                files[resultPath] = { body = options.reply or successReply(reportPath), mtime = 10 }
                if not options.missingReport then files[reportPath] = { body = '{}', mtime = 10 } end
                return options.exitCode or 0
            end,
        },
        LrApplication = { versionTable = function()
            if options.noVersion then error(private) end
            return { major = 15, minor = 1, revision = 2, build_version = private }
        end },
        LrBinding = {},
        LrFunctionContext = {},
        LrPrefs = {},
        LrStringUtils = {},
        LrUUID = { generateUUID = function() return eventId end },
        LrLocalization = { currentLanguage = function() return options.lang or 'pl' end },
        LrDialogs = {
            message = function(title, body) messages[#messages + 1] = { title, body } end,
            showBezel = function(message) bezels[#bezels + 1] = message end,
            presentModalDialog = function(args) dialogs[#dialogs + 1] = args end,
        },
        LrView = {
            osFactory = function()
                return setmetatable({}, { __index = function(_, key)
                    if key == 'control_spacing' then return function() return 8 end end
                    return function(_, args) return args end
                end })
            end,
        },
        LrShell = { revealInShell = function(path)
            if options.revealError and path == reportPath then error(private) end
            revealed[#revealed + 1] = path
        end },
        LrPathUtils = {
            getStandardFilePath = function(which)
                if which == 'temp' then return temp end
                assert(which == 'home')
                return home
            end,
            child = function(base, child) return base .. '\\' .. child end,
            isAbsolute = function(path) return path:match('^%a:\\') ~= nil end,
            leafName = function(path) return path:match('[^\\]+$') end,
        },
        LrFileUtils = {
            exists = function(path)
                return (files[path] or path == exe) and 'file' or folders[path] and 'directory' or false
            end,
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
        if options.openFailures and options.openFailures > 0 then
            options.openFailures = options.openFailures - 1
            return nil, private, 13
        end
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
    local environment = setmetatable({
        WIN_ENV = options.windows ~= false, io = { open = openExclusive }, _PLUGIN = { path = pluginPath },
    }, { __index = _G })
    environment.import = function(name) return assert(modules[name], name) end
    environment.LOC = function(key) return key:match('=(.*)$') end
    local loaded = {}
    local function load(name)
        if not loaded[name] then loaded[name] = setfenv(assert(loadfile(plugin .. name .. '.lua')), environment)() end
        return loaded[name]
    end
    environment.require = load
    return load, files, revealed, messages, { commands = commands, tasks = tasks, dialogs = dialogs, bezels = bezels }
end

do
    for _, unavailable in ipairs { false, true } do
        local load, files = sandbox { noVersion = unavailable }
        local d = load('PreviewGeneratorDiagnostics')
        local source = '\\\\NAS\\Prywatna sesja\\Żółć'
        local counts = {}
        d.paths(counts, source, 'T:\\Klient\\.previews-local')
        d.exception(counts, 'PreviewGeneratorExport.lua:120: Access denied ' .. private)
        assert(d.log(eventId, 'export', 'LR_EXPORT_UNEXPECTED', 3, counts))
        local _, file = next(files)
        assert(file.body:find('"lightroom_version":"' .. (unavailable and 'unknown' or '15.1.2') .. '"', 1, true))
        for _, tag in ipairs {
            '"sourceUnc":1', '"sourceDrive":0', '"sourceNonAscii":1', '"sourceDepth":3',
            '"sourcePathLength":25', '"targetDrive":1', '"targetUnc":0', '"defaultPreviewFolder":1',
            '"sdkException":1', '"sdkLine":120', '"sdkReason":2',
        } do assert(file.body:find(tag, 1, true), tag) end
        for _, secret in ipairs { 'Prywatna', 'Klient', 'NAS', 'Żółć', 'denied', 'lua:120' } do
            assert(not file.body:find(secret, 1, true))
        end
    end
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
    assert(file.body:find('"unix_ms":978307201250', 1, true))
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
    local counts = {
        renditionCount = 8, renditionRows = 8, sessionPhotoCount = 0, skipRenderCount = 8,
        dialogSelectedCount = 8, activeSelectedCount = 8, sourceMode = 1, sourceDestination = 0,
        collisionRename = 1, useSubfolder = 1, originalFormat = 1, filterPresent = 0,
        snapshotMatched = 1, selectionRecovered = 0, exportFailed = 1,
        unknownCounter = 50, sourceFolder = private,
    }
    assert(diagnostics.log(eventId, 'export', 'LR_EXPORT_SOURCE_SELECTION_INCOMPLETE', 55, counts))
    assert(diagnostics.log(eventId, 'export', 'LR_EXPORT_SOURCE_UNVERIFIED', 60, {
        dialogSelectedCount = private, renditionRows = math.huge, skipRenderCount = -1,
    }))

    local _, file = next(files)
    local first, second = file.body:match('([^\n]+)\n([^\n]+)\n')
    local counters = assert(first:match('"counts":(%b{})'), 'Export diagnostics must preserve numeric counts')
    assert(first:find('"stage":"export"', 1, true))
    for key, value in pairs(counts) do
        if key ~= 'unknownCounter' and key ~= 'sourceFolder' then
            assert(counters:find(('"%s":%d'):format(key, value), 1, true), 'Missing export count ' .. key)
        end
    end
    assert(not file.body:find('unknownCounter', 1, true))
    assert(not file.body:find('sourceFolder', 1, true))
    assert(not file.body:find('Prywatna', 1, true))
    assert(not second:find('"counts"', 1, true), 'Invalid count values must be omitted')
end

do
    local load, files = sandbox()
    local diagnostics = load('PreviewGeneratorDiagnostics')
    assert(diagnostics.log(eventId, 'progress', 'LR_WORKER_HEARTBEAT', 60008,
        { processed = 0, total = 100, idleMs = 60000, previousWorkerLogMs = 5 }))
    assert(diagnostics.log(eventId, 'worker', 'LR_WORKER_PROCESS_EXITED', 61000,
        { exitCode = 1, previousWorkerLogMs = 24000 }))
    assert(diagnostics.log(eventId, 'worker', 'LR_WORKER_RESULT_READ', 61001, { previousWorkerLogMs = private }))
    local _, file = next(files)
    assert(file.body:find('"stage":"progress","code":"LR_WORKER_HEARTBEAT"', 1, true))
    for _, field in ipairs { '"total":100', '"processed":0', '"idleMs":60000' } do
        assert(file.body:find(field, 1, true))
    end
    assert(file.body:find('"stage":"worker","code":"LR_WORKER_PROCESS_EXITED"', 1, true))
    assert(file.body:find('"exitCode":1', 1, true))
    assert(file.body:find('"previousWorkerLogMs":24000', 1, true))
    assert(select(2, file.body:gsub('"previousWorkerLogMs"', '')) == 1)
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

do
    local load, files = sandbox { openFailures = 2 }
    local diagnostics = load('PreviewGeneratorDiagnostics')
    local laterId = '20ad9e2b-6e16-4443-82df-359f2d806589'
    assert(not diagnostics.log(eventId, 'export', 'LR_EXPORT_STARTED', 12))
    assert(not diagnostics.log(laterId, 'worker', 'LR_WORKER_STARTED', 18))
    assert(diagnostics.log(laterId, 'worker', 'LR_WORKER_TEMP_READY', 20))
    assert(diagnostics.log(laterId, 'worker', 'LR_WORKER_JOB_READY', 30))
    local _, file = next(files)
    local failure = assert(file.body:match('[^\n]+"code":"LR_DIAGNOSTICS_WRITE_FAILED"[^\n]+'))
    assert(failure:find('"event_id":"' .. eventId .. '"', 1, true))
    assert(failure:find('"stage":"diagnostics"', 1, true))
    for _, field in ipairs { '"diagnosticLogFailures":2', '"ioRole":3', '"ioOperation":1', '"ioFailureKind":1', '"luaErrno":13' } do
        assert(failure:find(field, 1, true), field)
    end
    assert(not file.body:find('Prywatna', 1, true))
    assert(select(2, file.body:gsub('LR_DIAGNOSTICS_WRITE_FAILED', '')) == 1)
    assert(file.body:find('LR_WORKER_TEMP_READY', 1, true) and file.body:find('LR_WORKER_JOB_READY', 1, true))
end

local function reportButton(load)
    local diagnostics = load('PreviewGeneratorDiagnostics')
    local factory = {
        push_button = function(_, value) return value end,
        static_text = function(_, value) return value end,
        row = function(_, value) return value end,
    }
    local section = diagnostics.sectionsForTopOfDialog(factory)[1]
    for _, view in ipairs(section) do
        if view.title == 'Save diagnostic report' then return view end
    end
    error('Brakuje przycisku eksportu raportu w Menedżerze wtyczek')
end

local function hasError(dialog, code)
    if not dialog then return false end
    for _, field in ipairs(dialog.contents) do
        if field.value == code .. '  ' .. eventId then return true end
    end
    return false
end

do
    local load, files, revealed, _, state = sandbox { queued = true, lang = 'en' }
    local exportMarker = temp .. '\\preview-11223344-abcd-4567-89ab-000000000033.cancel'
    files[exportMarker] = { body = 'cancel', mtime = 1 }
    local button = reportButton(load)
    button.action()
    button.action()
    assert(#state.tasks == 1 and #state.commands == 0, 'Raport ma jedno własne zadanie wykonywane poza wywołaniem UI')
    state.tasks[1]()
    assert(#state.commands == 1 and revealed[1] == reportPath and #state.dialogs == 0)
    assert(state.bezels[#state.bezels] == 'Diagnostic report saved on this computer.')
    assert(files[reportPath] and not files[resultPath], 'Plik raportu powinien zostać, a plik odpowiedzi zniknąć')
    assert(files[exportMarker].body == 'cancel', 'Diagnostyka nie może ingerować w sygnały eksportu')
end

do
    local invalid = {
        { missingReport = true },
        { reply = successReply('D:\\Foreign\\diagnostics-' .. eventId .. '.json') },
        { reply = successReply(home .. '\\AppData\\Local\\PreviewGenerator\\Reports\\..\\Reports\\diagnostics-' .. eventId .. '.json') },
        { reply = successReply(reportPath):sub(1, -2) },
        { reply = successReply(reportPath), exitCode = 1 },
    }
    for _, options in ipairs(invalid) do
        local load, _, revealed, _, state = sandbox(options)
        reportButton(load).action()
        assert(#revealed == 0 and hasError(state.dialogs[1], 'LR_WORKER_RESULT_INVALID'))
    end

    local load, files, revealed, _, state = sandbox { revealError = true }
    reportButton(load).action()
    assert(files[reportPath] and #revealed == 0)
    assert(hasError(state.dialogs[1], 'LR_DIAGNOSTICS_REPORT_OPEN_FAILED'))
end

for _, code in ipairs {
    'LR_DIAGNOSTICS_LOG_DIRECTORY_FAILED', 'LR_DIAGNOSTICS_REPORT_DIRECTORY_FAILED',
    'LR_DIAGNOSTICS_REPORT_LOCK_FAILED', 'LR_DIAGNOSTICS_REPORT_BUILD_FAILED',
    'LR_DIAGNOSTICS_REPORT_CREATE_FAILED', 'LR_DIAGNOSTICS_REPORT_FLUSH_FAILED',
} do
    for _, lang in ipairs { 'pl', 'en' } do
        local load, _, revealed, _, state = sandbox {
            lang = lang, exitCode = 1, reply = 'ERROR\n' .. code .. '\nforeign\n\n\n',
        }
        reportButton(load).action()
        local dialog = state.dialogs[1]
        assert(#revealed == 0 and hasError(dialog, code))
        local text = load('PreviewGeneratorStrings')[lang][code]
        assert(text and dialog.contents[1].title == text)
    end
end

do
    local load, _, revealed, _, state = sandbox {
        lang = 'en', exitCode = 1,
        reply = 'ERROR\nLR_DIAGNOSTICS_REPORT_WRITE_FAILED\nSyntetyczny błąd.\n\n\n',
    }
    reportButton(load).action()
    local dialog = state.dialogs[1]
    assert(#revealed == 0 and hasError(dialog, 'LR_DIAGNOSTICS_REPORT_WRITE_FAILED'))
    assert(dialog.contents[1].title:find('Could not save', 1, true))
    assert(not dialog.contents[1].title:find('Syntetyczny', 1, true))
end

do
    local load, files, revealed, _, state = sandbox()
    files[resultPath] = { body = 'cudza zawartość', mtime = 1 }
    reportButton(load).action()
    assert(#revealed == 0 and #state.commands == 0)
    assert(hasError(state.dialogs[1], 'LR_WORKER_TEMP_COLLISION'))
    assert(files[resultPath].body == 'cudza zawartość')

    local start, missingFiles, opened, _, missing = sandbox { missingResult = true }
    reportButton(start).action()
    assert(#opened == 0 and not missingFiles[resultPath])
    assert(hasError(missing.dialogs[1], 'LR_WORKER_RESULT_MISSING'))
end

print('OK: private, bounded and manually accessible local diagnostics (Lua 5.1)')
print('OK: local JSON report transport, independent scheduling, safe reveal and localized errors (Lua 5.1)')
