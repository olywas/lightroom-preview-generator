assert(_VERSION == 'Lua 5.1', 'Test wymaga Lua 5.1')

local plugin = '/PreviewGenerator.lrplugin/'
local manifestChunk = loadfile(plugin .. 'Info.lua')
assert(manifestChunk, 'Brakuje manifestu Preview Generator, więc nie da się uruchomić poleceń w Bibliotece')
function LOC(string) return string:match('=(.*)$') end
local manifest = manifestChunk()
local provider = manifest.LrExportServiceProvider
local preset = assert(loadfile(plugin .. 'ExportPresets/Oryginały RAW + WebP.lrtemplate'))
local presetEnv = {}
setfenv(preset, presetEnv)()
local exportPreset = assert(presetEnv.s)
assert(exportPreset.type == 'Export' and exportPreset.title == 'Oryginały RAW + WebP')
assert(exportPreset.value.exportServiceProvider == manifest.LrToolkitIdentifier)
assert(exportPreset.value.format == 'ORIGINAL')
assert(not exportPreset.value.renamingTokensOn)

for key in pairs(exportPreset.value) do
    assert(not key:match('^LR_'), 'The saved .lrtemplate uses keys without the SDK prefix')
end
local version = string.format('%d.%d.%d', manifest.VERSION.major, manifest.VERSION.minor, manifest.VERSION.revision)
assert(manifest.LrPluginName == 'Preview Generator', 'Unexpected plug-in name')
for _, command in ipairs(manifest.LrLibraryMenuItems) do
    assert(command.title:match('^Preview Generator '), command.title)
end
assert(manifest.LrSdkVersion >= 15 and manifest.LrSdkMinimumVersion <= 15)
assert(#manifest.LrLibraryMenuItems == 3, 'Biblioteka ma zawierać generowanie, sprawdzanie aktualizacji i diagnostykę')

local source = '\\\\NAS\\Sesja & Żuraw'
local temp = 'C:\\Users\\Żółć\\Temp'
local defaultPluginPath = 'C:\\Program Files\\PreviewGenerator\\PreviewGenerator.lrplugin'
local destination = 'E:\\Katalog podglądów & !100%'
local output = source .. '\\.previews-local'
local selectionFile = output .. '\\manifest-00000000000000000001.json'
local legacy = source .. '\\.kadrproof-previews'
local legacyImages = legacy .. '\\webp'
local legacySelection = legacy .. '\\lightroom-selection.json'
local reportFile = 'C:\\Logs\\report.txt'
local hash = string.rep('a1', 32)
local photos = {
    { source .. '\\żuraw.CR3', 5 },
    { source .. '\\A.jpg' },
}
local catalogPhotos = {
    photos[1], photos[2],
    { source .. '\\w-katalogu.ARW', 1, true },
    { source .. '\\w-katalogu.ARW', 3 },
    { source .. '\\brak.CR3', 4 },
    { source .. '\\film.MP4', 5 },
}
local inFolder = {
    photos[1][1], photos[2][1], source .. '\\poza-katalogiem.NEF',
    source .. '\\w-katalogu.ARW', source .. '\\film.MP4', source .. '\\plik.xmp',
}
local serial = 0
local nativeOpen = io.open

local function read(path)
    local file = nativeOpen(path, 'rb')
    if not file then return nil end
    local bytes = file:read('*a')
    file:close()
    return bytes
end

local function put(path, bytes)
    local file = assert(nativeOpen(path, 'wb'))
    assert(file:write(bytes))
    assert(file:close())
end

local function contains(value, substring)
    assert(value and value:find(substring, 1, true), 'Brakuje treści: ' .. substring .. ' w ' .. tostring(value))
end

local function find(view, predicate)
    if predicate(view) then return view end
    for _, child in ipairs(view) do
        local found = find(child, predicate)
        if found then return found end
    end
end

local function simulate(options)
    options = options or {}
    local temp = options.temp or temp
    local source = options.source or source
    local function sandbox(path)
        assert(path:sub(1, #temp + 1) == temp .. '\\', 'Nieoczekiwany dostęp do pliku ' .. path)
        return '/test-output/' .. path:sub(#temp + 2)
    end
    local selected = options.photos or photos
    local folderFiles = options.files or inFolder
    local prefs = options.prefs or {}
    local result = { jobs = {}, dialogs = {}, confirms = {}, opened = {}, prefs = prefs, batchCalls = 0,
        metadataRows = 0, parentCalls = 0, leafCalls = 0, lowerCalls = 0, targetCalls = 0, listed = 0,
        folderCalls = 0, outputChecks = 0,
        progress = 0, progressDone = 0, portions = {}, captions = {}, tasks = {}, bezels = {}, clock = 0 }
    local exportFiles = {}
    local reenterExport
    local canceled = options.cancelBeforeLaunch or false
    local processTask
    local insideProcess = false
    local function progressScope(modal)
        result.progress = result.progress + 1
        local doneCalled = false
        return {
            isCanceled = function()
                if options.cancelReadError and #result.jobs > 0 then error('SDK nie odczytał anulowania') end
                return canceled
            end,
            setCancelable = function(_, value)
                result[modal and 'modalCancelable' or 'exportCancelable'] = value
            end,
            setIndeterminate = function() assert(modal, 'Indeterminate wymaga postępu modalnego w Lightroomie') end,
            setCaption = function(_, value)
                assert(not insideProcess, 'Podpis aktualizuje właściciel paska postępu')
                result.captions[#result.captions + 1] = value
            end,
            setPortionComplete = function(_, done, total)
                assert(not insideProcess, 'Pasek aktualizuje jego właściciel')
                assert(not doneCalled, 'Odczyt postępu nie działa po ukończeniu')
                if options.progressUpdateError then error('SDK nie przyjął postępu') end
                result.portions[#result.portions + 1] = { done, total }
            end,
            done = function()
                assert(not doneCalled, 'Pasek powinien zakończyć się raz')
                doneCalled = true
                result.progressDone = result.progressDone + 1
            end,
        }
    end
    for _, path in ipairs(options.existingOutputs or {}) do exportFiles[path:lower()] = 'file' end
    for _, path in ipairs(options.existingOutputDirectories or {}) do exportFiles[path:lower()] = 'directory' end
    local function pack(...) return { n = select('#', ...), ... } end
    local function taskPcall(action, ...)
        if not insideProcess then return pcall(action, ...) end
        -- Lua 5.1 pcall cannot suspend. Lightroom's protected call can.
        local call = coroutine.create(action)
        local reply = pack(coroutine.resume(call, ...))
        while reply[1] and coroutine.status(call) ~= 'dead' do
            coroutine.yield()
            reply = pack(coroutine.resume(call))
        end
        return unpack(reply, 1, reply.n)
    end
    local catalog = {}
    local firstActive = selected[1]
    if options.noSelection then firstActive = nil end
    local pluginPath = options.pluginPath or defaultPluginPath
    local exe = pluginPath .. '\\bin\\PreviewGeneratorWorker.exe'

    function catalog:getTargetPhoto()
        if options.changeActive and result.targetCalls > 0 then return {} end
        return firstActive
    end

    function catalog:getTargetPhotos()
        result.targetCalls = result.targetCalls + 1
        return selected -- SDK zwraca cały pasek, gdy nie ma zaznaczenia.
    end

    function catalog:batchGetRawMetadata(selection, keys)
        result.batchCalls = result.batchCalls + 1
        result.metadataRows = result.metadataRows + #selection
        if options.batchError or (options.folderBatchError and selection ~= selected) then
            error('syntetyczny błąd SDK; D:\\prywatny-katalog')
        end
        local batch = {}
        for _, photo in ipairs(selection) do
            if not photo.missingMetadata then
                local raw = { path = photo[1], rating = photo[2], isVirtualCopy = photo[3] == true, pickStatus = photo[4] }
                batch[photo] = {}
                for _, key in ipairs(keys) do batch[photo][key] = raw[key] end
            end
        end
        return batch
    end

    if not options.noFolderApi then
        function catalog:getFolderByPath(path)
            result.folderCalls = result.folderCalls + 1
            assert(path == source or path == temp, 'SDK powinno pobierać wyłącznie folder oryginałów')
            return { getPhotos = function(_, includeChildren)
                assert(includeChildren == false, 'Pobieranie zdjęć ma pominąć podfoldery')
                return options.catalogPhotos or catalogPhotos
            end }
        end
    end

    local function fileType(path)
        local exportedType = exportFiles[path:lower()]
        if exportedType then return exportedType end
        if path == exe then return not options.missingExe and 'file' end
        if path == output then
            result.outputChecks = result.outputChecks + 1
            return not options.legacy and 'directory'
        end
        if path == source or path == destination or path == temp
            or (options.legacy and (path == legacy or path == legacyImages)) then return 'directory' end
        if options.legacy and path == legacySelection then return 'file' end
        if path == selectionFile or path == reportFile then return 'file' end
        if path:sub(1, #temp + 1) == temp .. '\\' then
            return read(sandbox(path)) and 'file' or false
        end
        return false
    end

    local function modal(args)
        result.dialogs[#result.dialogs + 1] = args
        local settings = find(args.contents, function(view) return view.checked_value == 'generate' end)
        if settings then
            result.config = args
            local props = args.contents.bind_to_object
            if options.mode then props[settings.value] = options.mode end
            local auto = find(args.contents, function(view) return view.kind == 'checkbox' end)
            result.defaultAuto = auto and props[auto.value]
            if options.auto ~= nil then props[auto.value] = options.auto end
            if options.changeDestination then
                local choose = find(args.contents, function(view)
                    return view.kind == 'push_button' and view.title:find('miejsce', 1, true)
                end)
                assert(choose, 'Brakuje przycisku wyboru folderu')
                choose.action()
                if options.resetDestination then
                    local reset = find(args.contents, function(view)
                        return view.kind == 'push_button' and view.title:find('domyślne', 1, true)
                    end)
                    assert(reset, 'Brakuje przycisku przywrócenia domyślnego folderu')
                    reset.action()
                end
            end
            assert(#result.jobs == 0, 'Worker wystartował przed potwierdzeniem ustawień')
            return options.cancel and 'cancel' or 'ok'
        end
        result.summary = args
        if args.otherVerb and options.retryPreviews and not result.retried then
            result.retried = true
            return 'other'
        end
        for _, target in ipairs(options.open or {}) do
            local button = find(args.contents, function(view) return view.kind == 'push_button' and view.title == target end)
            assert(button, 'Brakuje przycisku ' .. target)
            button.action()
        end
        return 'ok'
    end

    local delayed
    local function resumeProcess()
        if processTask and coroutine.status(processTask) ~= 'dead' then
            insideProcess = true
            local ok, err = coroutine.resume(processTask)
            insideProcess = false
            assert(ok, err)
        end
    end
    local function runWorker(cmd)
        local env = 'set "TMP=' .. temp .. '"&&set "TEMP=' .. temp .. '"&&'
        local explicitTemp = cmd:sub(1, #env) == env
        if cmd:find(' --check ', 1, true) or cmd:find(' --install ', 1, true) then
            assert(cmd:sub(1, #env) == env, 'Aktualizator musi używać katalogu SDK, także przy innym TMP Windows')
            cmd = '"' .. cmd:sub(#env + 1) .. '"'
        elseif explicitTemp then
            cmd = cmd:sub(#env + 1)
        end
        local waitPrefix = 'call '
        local waitsForProcess = cmd:sub(1, #waitPrefix) == waitPrefix
        if waitsForProcess then cmd = '"' .. cmd:sub(#waitPrefix + 1) .. '"' end
        local prefix = '""' .. exe .. '" '
        assert(cmd:sub(1, #prefix) == prefix and cmd:sub(-1) == '"', 'Polecenie ma wskazywać worker z bieżącej wtyczki')
        local args = cmd:sub(#prefix + 1, -2)
        local action, id, fields = args:match('^%-%-([a-z]+) ([a-fA-F0-9%-]+)(.*)$')
        assert(id and #id == 36, 'Polecenie Windows ma przekazywać UUID')
        local base = '/test-output/preview-' .. id
        local bytes, mode, cliLang, cliVersion, release
        if action == 'job' then
            assert(fields == '', 'Polecenie --job ma przekazywać wyłącznie UUID')
            bytes = assert(read(base .. '.json'), 'Worker nie otrzymał zlecenia')
            assert(not result.jobFileOpen, 'Worker wystartował przed zamknięciem pliku zlecenia')
            mode = bytes:match('"mode":"([^"]+)"')
        else
            assert(action == 'check' or action == 'install', 'Nieznany tryb workera')
            assert(not read(base .. '.json') and not read(base .. '.tmp'), 'Mostek CLI nie tworzy pliku zadania')
            cliLang, cliVersion, release = fields:match('^ ([a-z]+) ([0-9.]+) ?([a-fA-F0-9]*)$')
            assert(cliLang == 'en' or cliLang == 'pl')
            assert(cliVersion == (options.pluginVersion or version))
            assert((action == 'check' and release == '') or (action == 'install' and #release == 64))
            mode = action
        end
        if mode == 'generate' or mode == 'export' or mode == 'folder_export' or mode == 'source_folder' then
            assert(insideProcess, 'Konwersja powinna wykonywać się w osobnym zadaniu')
        end
        result.jobs[#result.jobs + 1] = { cmd = cmd, mode = mode, body = bytes, id = id, base = base,
            action = action, cliLang = cliLang, cliVersion = cliVersion, release = release,
            waitsForProcess = waitsForProcess, explicitTemp = explicitTemp }
        if reenterExport then
            local secondExport = reenterExport
            reenterExport = nil
            secondExport()
        end
        if options.failFirstExport and #result.jobs == 1
            and (mode == 'export' or mode == 'folder_export' or mode == 'source_folder') then return 9009 end
        if options.launchFailure then
            if options.launchFailure == 'changed' then put(base .. '.json', 'cudza zawartość') end
            return 9009
        end
        if options.jobTransportCollision then
            put(base .. '.result', 'cudza zawartość')
            return 2
        end
        if action == 'job' then assert(os.remove(base .. '.json'), 'To worker usuwa otrzymane zlecenie') end
        if options.nativeCheck then
            assert(action == 'check')
            put(base .. '.result', runInstalledCheck(id, cliLang, cliVersion))
            return 0
        end
        if options.native then
            put(base .. '.result', runInstalledWorker(id, bytes))
            return 0
        end
        if options.executeError then return 13 end
        if options.updateLaunchError then error('D:\\prywatny-katalog: uruchomienie') end
        if options.collidingResult then put(base .. '.result', 'cudza zawartość') end
        local function checkCancel()
            local request = read(base .. '.cancel')
            if not request then return false end
            assert(request == 'cancel' or request == '')
            result.cancelSignals = (result.cancelSignals or 0) + 1
            if options.alreadyCommitted then return false end
            for _ = 1, options.cancelReplyDelay or 0 do coroutine.yield() end
            os.remove(base .. '.progress')
            put(base .. '.result', 'ERROR\nLR_JOB_CANCELLED\nPrzerwano.\n\n\n')
            return true
        end
        local canCancel = result.exportCancelable or result.modalCancelable
        local cancelDuringThisJob = not options.cancelOnRetry or #result.jobs == 2
        if options.cancelBeforeProgress and cancelDuringThisJob and canCancel then canceled = true end
        if insideProcess and action == 'job' then
            coroutine.yield()
            if checkCancel() then return 1 end
        end
        if options.progress then
            for index, value in ipairs(options.progress) do
                put(base .. '.progress', value)
                if options.cancelAtSample == index and cancelDuringThisJob and canCancel then canceled = true end
                if insideProcess then
                    coroutine.yield()
                    if checkCancel() then return 1 end
                    for _ = 1, options.pauseAfterSample and options.pauseAfterSample[index] or 0 do
                        coroutine.yield()
                        if checkCancel() then return 1 end
                    end
                end
            end
            assert(os.remove(base .. '.progress'), 'To worker usuwa plik postępu')
        end
        local response = options.responses and options.responses[mode]
        if response == nil then
            if mode == 'check' then
                response = 'UNCONFIGURED\nUPDATES_CHANNEL_UNCONFIGURED\nBrak kanału.\n\n\n'
            elseif mode == 'source_folder' then
                local _, count = bytes:gsub('"selected":', '')
                local directory = bytes:match('"preview_directory":"([^"]+)"') or '.previews-local'
                local produced = options.wrongResult and destination or source .. '\\' .. directory
                response = ('OK\nLR_JOB_DONE\nWebP: %d.\n%s\n\n'):format(count, produced)
            elseif mode == 'export' or mode == 'folder_export' then
                local _, count = bytes:gsub('"selected":', '')
                response = ('OK\nLR_JOB_DONE\nWebP: %d.\n%s\n\n'):format(count, options.wrongResult and output or destination .. '\\.previews-local')
            else
                response = 'OK\nLR_WORKER_OK\nNowe 4 · istniejące 0 · błędy 0\n' .. (options.legacy and legacy or output) .. '\n\n'
            end
        end
        if options.deferred and response then
            delayed = {base = base, response = response, step = 0}
        elseif response and not options.missingResult then put(base .. '.result', response) end
        if options.failed then put(base .. '.failed', options.failed) end
        if options.cancelAtCompletion and canCancel then canceled = true end
        return options.exitCode or 0
    end

    local sdk = {
        LrColor = function(r, g, b) return {r, g, b} end,
        LrDate = { currentTime = function() return result.clock end },
        LrApplication = { activeCatalog = function()
            assert(not options.check, 'Sprawdzanie aktualizacji nie może odczytywać katalogu')
            return catalog
        end },
        LrLocalization = { currentLanguage = function() return options.lang or 'pl' end },
        LrPrefs = { prefsForPlugin = function() return prefs end },
        LrUUID = { generateUUID = function()
            serial = serial + 1
            return options.id or string.format('01234567-abcd-4567-89ab-%012x', serial)
        end },
        LrFunctionContext = {
            postAsyncTaskWithContext = function(_, action) action({}) end,
        },
        LrProgressScope = function(args)
            if options.exportProgressError then error('syntetyczny błąd tworzenia postępu SDK') end
            assert(args.title and args.functionContext and args.functionContext.addCleanupHandler)
            result.standaloneProgress = true
            return progressScope()
        end,
        LrTasks = {
            yield = function() result.yields = (result.yields or 0) + 1 end,
            startAsyncTask = function(action, name)
                if name == 'Preview Generator worker' then
                    if options.startWorkerError then error('SDK nie uruchomił zadania') end
                    processTask = coroutine.create(action)
                else result.tasks[#result.tasks + 1] = action end
            end,
            sleep = function(delay)
                result.waits = (result.waits or 0) + 1
                assert(delay > 0 and result.waits < 2500, 'Oczekiwanie musi się skończyć')
                result.clock = result.clock + delay
                resumeProcess()
                if delayed then
                    delayed.step = delayed.step + 1
                    local path = delayed.base .. '.result'
                    if delayed.step == 2 then put(path, '') end
                    if delayed.step == 3 then put(path, 'CURRENT\nLR_UPDATE_CURRENT\nZA WCZEŚNIE\n\n') end
                    if delayed.step == 4 then put(path, delayed.response) end
                end
            end,
            pcall = taskPcall,
            execute = runWorker,
        },
        LrDialogs = {
            presentModalDialog = modal,
            showBezel = function(message) result.bezels[#result.bezels + 1] = message end,
            runOpenPanel = function(args)
                assert(args.canChooseDirectories and not args.canChooseFiles and not args.allowsMultipleSelection)
                if options.cancelOpenPanel then return nil end
                return { destination }
            end,
            confirm = function(title, info, action)
                result.confirms[#result.confirms + 1] = { title = title, info = info, action = action }
                return options.confirm == true and 'ok' or 'cancel'
            end,
            message = function(title, info, style) result.message = { title = title, info = info, style = style } end,
            showModalProgressDialog = function(args)
                assert(args.functionContext)
                result.modalCancelable = not args.cannotCancel
                return progressScope(true)
            end,
        },
        LrView = {
            bind = function(key) return key end,
            osFactory = function()
                return setmetatable({}, { __index = function(_, key)
                    if key == 'control_spacing' or key == 'label_spacing' then return function() return 8 end end
                    return function(_, args) args.kind = key; return args end
                end })
            end,
        },
        LrBinding = { makePropertyTable = function() return {} end },
        LrPathUtils = {
            standardizePath = function(path) return path end,
            replaceExtension = function(path, extension) return (path:gsub('%.[^.]+$', '.' .. extension)) end,
            getStandardFilePath = function(which)
                assert(which == 'temp')
                return temp
            end,
            child = function(base, child) return base .. '\\' .. child end,
            leafName = function(name)
                result.leafCalls = result.leafCalls + 1
                return name:match('([^/\\]+)$')
            end,
            parent = function(name)
                result.parentCalls = result.parentCalls + 1
                return name:match('^(.*)[/\\][^/\\]+$')
            end,
            extension = function(name) return name:match('%.([^/\\.]+)$') or '' end,
            isAbsolute = function(name) return name:match('^\\\\') or name:match('^%a:[/\\]') end,
        },
        LrStringUtils = { lower = function(value)
            result.lowerCalls = result.lowerCalls + 1
            return value:gsub('Ż', 'ż'):lower()
        end },
        LrFileUtils = {
            exists = fileType,
            readFile = function(path)
                if options.ioFailure == 'readback' and path:match('%.json$') then
                    error('D:\\prywatny-katalog: odczyt')
                end
                if options.progressReadError and path:match('%.progress$') and not result.progressReadError then
                    result.progressReadError = true
                    error('SDK nie odczytał zapisywanego pliku postępu')
                end
                return read(sandbox(path))
            end,
            files = function(folder)
                result.listed = result.listed + 1
                assert(folder == source or folder == temp)
                local i = 0
                return function()
                    i = i + 1
                    if options.scanError and i == 2 then error('syntetyczny błąd odczytu folderu') end
                    return folderFiles[i]
                end
            end,
            directoryEntries = function(folder)
                assert(folder == source or folder == temp)
                local entries = options.directoryEntries or folderFiles
                local i = 0
                return function()
                    i = i + 1
                    return entries[i]
                end
            end,
            delete = function(path) return os.remove(sandbox(path)) end,
            move = function(from, to)
                if options.rejectMove then return false, 'D:\\prywatny-katalog: przeniesienie' end
                return os.rename(sandbox(from), sandbox(to))
            end,
        },
        LrShell = { revealInShell = function(path) result.opened[#result.opened + 1] = path end },
    }

    if options.noUuid then sdk.LrUUID = nil end
    function import(name) return assert(sdk[name], 'Nieznany moduł SDK ' .. name) end
    _PLUGIN = { path = pluginPath }
    WIN_ENV = not options.otherPlatform
    io.open = function(path, mode)
        if options.ioOpenError then return nil, 'symulowany błąd otwarcia pliku przez io.open' end
        if options.ioFailure == 'open' then error('D:\\prywatny-katalog: otwarcie') end
        local localPath = sandbox(path)
        if path:match('%.cancel$') and options.cancelFileFailures then
            result.cancelFileAttempts = (result.cancelFileAttempts or 0) + 1
            if result.cancelFileAttempts <= options.cancelFileFailures then
                return nil, 'symulowany błąd zapisu żądania zatrzymania'
            end
        end
        if options.collisionOnOpen and path:match('%.json$') then put(localPath, 'cudza zawartość') end
        local file, err, errno = nativeOpen(localPath, mode)
        if not file then return nil, err, errno end
        result.jobFileOpen = true
        result.jobFilePath = localPath
        return {
            write = function(_, body)
                if options.ioFailure == 'write' then return nil, 'D:\\prywatny-katalog: zapis', 13 end
                if options.ioFailure == 'truncated' then body = body:sub(1, -3) end
                local written = assert(file:write(body))
                if options.ioReturnNil ~= 'write' then return written end
            end,
            close = function()
                local closed = assert(file:close())
                result.jobFileOpen = false
                if options.ioFailure == 'replaced' then put(localPath, 'cudza zawartość') end
                if options.ioFailure == 'close' then error('D:\\prywatny-katalog: zamknięcie') end
                if options.ioReturnNil ~= 'close' then return closed end
            end,
        }
    end
    local oldRequire = require
    result.logs = {}
    local modules = {}
    local function captureLog(id, stage, code, ms, counts)
        result.logs[#result.logs+1] = { id = id, stage = stage, code = code, ms = ms, counts = counts }
        return true
    end
    function require(name)
        if name == 'PreviewGeneratorVersion' and options.pluginVersion then return options.pluginVersion end
        modules[name] = modules[name] or dofile(plugin .. name:gsub('%.lua$', '') .. '.lua')
        return modules[name]
    end
    local diagnostics = require 'PreviewGeneratorDiagnostics'
    diagnostics.open, diagnostics.log = function() end, captureLog
    if options.exportRenditions then
        local service = assert(manifest.LrExportServiceProvider, 'Brakuje dostawcy eksportu w oknie Eksport Lightrooma')
        assert(service.title == 'Preview Generator' and not service.builtInPresetsDir)
        assert(manifest.LrToolkitIdentifier == 'com.previewgenerator.lightroom')
        local provider = dofile(plugin .. service.file)
        local observers = {}
        local settings = {
            previewQuality = options.quality,
            previewScope = options.scope or (not options.useDefaultScope and 'selected' or nil),
            pgAI = options.savedAi,
            previewDirectory = options.previewDirectory,
            stopOnReject = options.stopOnReject,
            addObserver = function(_, key, owner, callback) observers[key] = callback; result.observerOwner = owner end,
            removeObserver = function(_, key, owner) assert(result.observerOwner == owner); observers[key] = nil end,
            LR_export_destinationType = options.destinationType or 'specificFolder',
            LR_export_destinationPathPrefix = options.destinationPrefix or destination,
            LR_export_useSubfolder = options.useSubfolder,
            LR_export_destinationPathSuffix = options.destinationSuffix,
            LR_exportFiltersFromThisPlugin = options.exportFilters,
            LR_collisionHandling = 'overwrite',
            LR_format = 'JPEG',
            LR_renamingTokensOn = true,
            LR_useWatermark = true,
            LR_removeLocationMetadata = true,
            LR_embeddedMetadataOption = 'copyrightOnly',
            LR_reimportExportedPhoto = true,
            LR_includeVideoFiles = true,
        }
        if options.mockStats then
            require('PreviewGeneratorCatalog').exportStats = function() return options.mockStats end
        end
        if not options.skipDialog then provider.startDialog(settings) end
        if options.liveDestinationPrefix then
            settings.LR_export_destinationPathPrefix = options.liveDestinationPrefix
            observers.LR_export_destinationPathPrefix()
        end
        if options.ai then
            settings.pgAI = options.ai
            if observers.pgAI then observers.pgAI() end
        end
        result.observers = observers
        local sections = not options.skipDialog and provider.sectionsForTopOfDialog(sdk.LrView.osFactory(), settings)
        result.sections, result.settings, result.provider = sections, settings, provider
        assert(result.listed == 0 and result.targetCalls == 0 and result.batchCalls == 0 and #result.jobs == 0)
        assert(#result.dialogs == 0 and #result.confirms == 0, 'Otwieranie Eksportu ma odbywać się bez dodatkowych okien')

        if not options.dialogOnly then
            local function copySettings()
                local copy = {}
                for key, value in pairs(settings) do
                    local kind = type(value)
                    if kind == 'string' or kind == 'number' or kind == 'boolean' then copy[key] = value end
                end
                return copy
            end
            if options.exportDialogResult then
                for _, action in ipairs(result.tasks) do action() end
                result.tasks = {}
                provider.endDialog(settings, options.exportDialogResult)
                if options.ticketAge then result.clock = result.clock + options.ticketAge end
                if options.moveAfterApproval then firstActive[1] = 'D:\\Nowa sesja\\A.CR3' end
                if options.photosAfterDialog then
                    firstActive = options.photosAfterDialog[1]
                    -- With no active photo the SDK still exposes the filmstrip.
                    selected = firstActive and options.photosAfterDialog or options.catalogPhotos or selected
                end
            end
            if options.copyExportSettings then settings = copySettings() end
            provider.updateExportSettings(settings)
            local renditions = {}
            result.waited, result.renderCalls = 0, 0
            result.skipped = 0
            for index, row in ipairs(options.exportRenditions) do
                renditions[index] = {
                    photo = row.photo,
                    destinationPath = row.path,
                    wasSkipped = row.skipped == true,
                    skipRender = function(self)
                        assert(result.renderCalls == 0, 'skipRender musi poprzedzić start potoku Adobe')
                        self.wasSkipped = not row.refuseSkip
                        result.skipped = result.skipped + 1
                        if options.cancelAtSkip == index and result.exportCancelable then canceled = true end
                    end,
                    waitForRender = function(self)
                        assert(not self.wasSkipped, 'Kod próbował czekać na pominięty plik')
                        assert(#result.jobs == 0, 'Worker ruszył przed końcem renderowania Adobe')
                        result.waited = result.waited + 1
                        canceled = options.cancelAt == index
                        if row.failed then return false, 'Niedostępny dysk z oryginałami' end
                        local path = row.actualPath or row.path
                        if not row.missing then exportFiles[path:lower()] = 'file' end
                        return true, path
                    end,
                }
            end

            local function iterator(limit, stopIfCanceled)
                local index = 0
                return function()
                    index = index + 1
                    if (stopIfCanceled and canceled) or (limit and index > limit) then return nil end
                    if stopIfCanceled and options.renderIteratorError == index then
                        error('syntetyczny błąd renderowania; D:\\prywatny-katalog')
                    end
                    if renditions[index] then return index, renditions[index] end
                end
            end

            local session = {
                catalog = options.otherExportCatalog and setmetatable({}, { __index = catalog }) or catalog,
                countRenditions = function()
                    if options.hideSkipped and result.skipped > 0 then return 0 end
                    return #renditions
                end,
                renditions = function() return iterator() end,
                photosToExport = function()
                    local index = 0
                    return function()
                        index = index + 1
                        if options.hideSkipped and result.skipped > 0 then return nil end
                        if renditions[index] then return renditions[index].photo end
                        if index == #renditions + 1 then return options.unrepresentedPhoto end
                    end
                end,
            }
            local exportContext = {
                exportSession = session,
                propertyTable = settings,
                configureProgress = function(_, args)
                    -- Lightroom Classic rejects zero even though the SDK reference shows [0..1].
                    local portion = args.renderPortion
                    assert(portion == nil or (type(portion) == 'number' and portion > 0 and portion <= 1),
                        'configureProgress: args.renderPortion must be a number between 0 and 1')
                    if options.exportProgressError then error('syntetyczny błąd tworzenia postępu SDK') end
                    result.renderPortion = portion
                    return progressScope()
                end,
                renditions = function(_, args)
                    result.renderCalls = result.renderCalls + 1
                    assert(result.progress == 1, 'Brakuje natywnego postępu Lightrooma przed renderowaniem')
                    assert(args.stopIfCanceled, 'Lightroom powinien przerwać iterację po anulowaniu')
                    return iterator(options.truncateAt, args.stopIfCanceled)
                end,
            }
            local function runExport()
                local cleanup = {}
                provider.processRenderedPhotos({
                    addCleanupHandler = function(_, handler) cleanup[#cleanup + 1] = handler end,
                }, exportContext)
                for _, handler in ipairs(cleanup) do handler() end
            end
            if options.reenterExport then reenterExport = runExport end
            local replay = options.repeatExport and copySettings()
            runExport()
            if replay then
                exportContext.propertyTable = replay
                runExport()
            end
        end
    else
        dofile(plugin .. manifest.LrLibraryMenuItems[options.check and 2 or 1].file)
    end
    if processTask then assert(coroutine.status(processTask) == 'dead', 'Worker został bez właściciela') end
    if options.finishTasks then
        for _, action in ipairs(result.tasks) do action() end
    end
    require = oldRequire
    io.open = nativeOpen
    return result
end

local function viewText(args)
    local text = { args.title or '' }
    find(args.contents, function(view)
        if view.visible == false then return end
        for _, key in ipairs({ 'title', 'value' }) do
            if type(view[key]) == 'string' then text[#text + 1] = view[key] end
        end
    end)
    return table.concat(text, '\n')
end

local function rejected(result, code)
    assert(#result.jobs == 0, 'Błędne dane uruchomiły workera')
    if result.summary then contains(viewText(result.summary), code)
    else contains(result.message and result.message.info, code) end
end

local passed = 0
local function test(name, action)
    action()
    passed = passed + 1
    print('OK: ' .. name)
end

local function importSample()
    local files, folderPhotos = {}, {}
    for index = 1, 990 do
        local path = source .. string.format('\\Kadr-%04d.CR3', index)
        files[index] = path
        if index <= 707 then folderPhotos[index] = { path, index <= 2 and 5 or 0 } end
    end
    for index = 1, 10 do
        files[#files + 1] = source .. string.format('\\Kadr-%04d.xmp', index)
        files[#files + 1] = source .. string.format('\\Telef-%04d.HEIC', index)
        files[#files + 1] = source .. string.format('\\Obrobka-%04d.tiff', index)
        files[#files + 1] = source .. string.format('\\Klip-%04d.MP4', index)
    end
    return { photos = { folderPhotos[1] }, catalogPhotos = folderPhotos, files = files, cancel = true }
end

test('zakres 990 RAW/JPEG spośród 1030 plików jest oddzielony od zaznaczenia i ocen Lightrooma', function()
    local sample = importSample()
    local result = simulate(sample)
    local view = viewText(result.config)
    contains(view, 'Folder: 990 plików RAW/JPEG z 1030')
    contains(view, 'Pominięte ze względu na format: 40')
    contains(view, 'Zaznaczenie w Lightroomie: 1')
    contains(view, 'Oceny odczytane z Lightrooma: 707 z 990 · 2 z gwiazdkami')
    assert(#result.jobs == 0, 'Anulowanie nie może uruchomić generowania')
    local english = importSample()
    english.lang = 'en'
    local translated = viewText(simulate(english).config)
    contains(translated, 'Folder: 990 RAW/JPEG files out of 1030')
    contains(translated, '40 skipped by file type')
    contains(translated, 'Selected in Lightroom: 1')
    contains(translated, 'Lightroom ratings read: 707 of 990 · 2 with stars')
end)

test('zgodne ścieżki katalogu nie wymagają ponownego rozdzielania folderu i nazwy', function()
    local result = simulate(importSample())
    print(string.format('Próbka 707/1/990/1030 · metadane %d · parent %d · leafName %d · lower %d',
        result.metadataRows, result.parentCalls, result.leafCalls, result.lowerCalls))
    assert(result.metadataRows == 707, 'Ponownie odczytano metadane zaznaczonych zdjęć')
    assert(result.parentCalls <= 1 and result.leafCalls <= 1031, 'Powtórne rozdzielenie gotowych ścieżek obciąża SDK')
    assert(result.listed == 1 and result.outputChecks == 1, 'Nie powtarzaj zapytań do dysku')
end)

test('gdy zaznaczenie pokrywa cały folder, oceny są gotowe bez kolejnych zapytań do katalogu', function()
    local result = simulate { photos = photos, files = { photos[1][1], photos[2][1] }, folderBatchError = true }
    assert(result.folderCalls == 0 and result.metadataRows == 2, 'Zbędny odczyt ocen całego folderu')
    contains(viewText(result.config), 'Oceny odczytane z Lightrooma: 2 z 2 · 1 z gwiazdkami')
end)

test('niedostępny wiersz oraz nieważna ocena nie ukrywają innych prawidłowych ocen', function()
    local sample = {
        photos = { photos[1] },
        catalogPhotos = {
            photos[1], { inFolder[2], missingMetadata = true }, { inFolder[3], 7 },
            { source .. '/W-Katalogu.Arw', 3 },
        },
    }
    local result = simulate(sample)
    local view = viewText(result.config)
    contains(view, 'Odczyt ocen z folderu jest niepełny')
    contains(view, 'Oceny odczytane z Lightrooma: 2 z 4 · 2 z gwiazdkami')
    contains(result.jobs[1].body, [["name":"w-katalogu.ARW","rating":3,"selected":false]])
    assert(not result.jobs[1].body:find('"name":"A.jpg"', 1, true))
    assert(not result.jobs[1].body:find('"name":"poza-katalogiem.NEF"', 1, true))
end)

test('błąd listowania folderu jest odrębny od błędu odczytu zaznaczenia', function()
    rejected(simulate { scanError = true }, 'LR_SELECTION_FOLDER_SCAN_FAILED')
end)

test('prowadzi od zaznaczenia do folderu wyniku, zliczając również zdjęcia spoza katalogu', function()
    local result = simulate { open = { 'Otwórz folder' } }
    assert(result.batchCalls == 2 and result.listed == 1, 'Odczyt folderu i zaznaczenia ma być zbiorczy')
    contains(viewText(result.config), 'Folder: 4 pliki RAW/JPEG z 6')
    contains(viewText(result.config), 'Zaznaczenie w Lightroomie: 2')
    contains(viewText(result.config), '2 z gwiazdkami')
    assert(not viewText(result.config):find('Pełny odczyt', 1, true))
    contains(viewText(result.summary), 'Nowe 4')
    contains(viewText(result.summary), 'sprawdzanie aktualizacji wyłączone')
    assert(result.opened[1] == selectionFile and #result.opened == 1)
    assert(result.defaultAuto == false and #result.jobs == 1 and #result.tasks == 0)
    assert(result.progress == 1 and result.progressDone == 1)
    assert(not read(result.jobs[1].base .. '.result'), 'Plik wyniku ma być usunięty po odczycie')
    put('/test-output/generate.json', result.jobs[1].body)
end)

test('oryginał spoza zaznaczenia bez gwiazdek przekazuje ocenę 0', function()
    local result = simulate { catalogPhotos = { { source .. '\\w-katalogu.ARW' } } }
    contains(result.jobs[1].body, [["name":"w-katalogu.ARW","rating":0,"selected":false]])
    contains(viewText(result.config), 'Oceny odczytane z Lightrooma: 3 z 4 · 1 z gwiazdkami')
end)

test('przy niedostępnym API folderu zachowuje tylko metadane jawnego zaznaczenia', function()
    for _, options in ipairs({ { noFolderApi = true }, { folderBatchError = true } }) do
        local result = simulate(options)
        contains(viewText(result.config), 'Oceny odczytane z Lightrooma: 2 z 4 · 1 z gwiazdkami')
        contains(viewText(result.config), 'Odczytano oceny zaznaczonych zdjęć')
        local body = result.jobs[1].body
        contains(body, [["name":"żuraw.CR3","rating":5,"selected":true]])
        assert(not body:find('"selected":false', 1, true))
    end
end)

test('źródło UNC i cel ze znakami specjalnymi trafiają wyłącznie do JSON', function()
    local result = simulate { changeDestination = true }
    contains(result.jobs[1].body, [["destination":"E:\\Katalog podglądów & !100%"]])
    assert(not result.jobs[1].cmd:find('Żuraw', 1, true) and not result.jobs[1].cmd:find('100%', 1, true))
end)

test('powrót do domyślnego celu wysyła null', function()
    local result = simulate { changeDestination = true, resetDestination = true }
    contains(result.jobs[1].body, '"destination":null')
end)

test('anulowanie dialogu systemowego zachowuje domyślne miejsce zapisu', function()
    local result = simulate { changeDestination = true, cancelOpenPanel = true }
    contains(result.jobs[1].body, '"destination":null')
end)

test('pokazuje i otwiera folder zestawu starszej sesji', function()
    local result = simulate { legacy = true, open = { 'Otwórz folder' } }
    assert(result.config.contents.bind_to_object.target == legacy, 'Pokaż folder całego zestawu')
    assert(result.opened[1] == legacySelection, 'Eksplorator ma otworzyć katalog zestawu')
end)

test('Anuluj przerywa przed zapisem i nie włącza sprawdzania automatycznego', function()
    local result = simulate { cancel = true, auto = true }
    assert(#result.jobs == 0 and #result.dialogs == 1 and #result.tasks == 0)
end)

test('brak aktywnego zdjęcia nie zamienia całego paska w selekcję', function()
    local result = simulate { noSelection = true }
    rejected(result, 'LR_SELECTION_EMPTY')
    assert(result.targetCalls == 0 and result.batchCalls == 0)
end)

test('zmiana aktywnego zdjęcia blokuje niespójny odczyt', function()
    rejected(simulate { changeActive = true }, 'LR_SELECTION_CHANGED')
end)

test('zaznaczenie obejmujące kilka folderów jest odrzucane', function()
    rejected(simulate { photos = { photos[1], { 'C:\\Sesja\\B.CR3', 1 } } }, 'LR_SELECTION_MIXED_FOLDERS')
end)

test('wirtualna kopia nie staje się selekcją oryginału', function()
    rejected(simulate { photos = { { photos[1][1], 3, true } } }, 'LR_SELECTION_VIRTUAL_COPY')
end)

test('odrzucone są niejednoznaczne nazwy różniące się wielkością liter', function()
    rejected(simulate { photos = { photos[1], { source .. '\\ŻURAW.CR3', 2 } } }, 'LR_SELECTION_DUPLICATE_NAME')
end)

test('blokuje niedostępny oryginał lub nieobsługiwane rozszerzenie', function()
    rejected(simulate { photos = { { source .. '\\missing.CR3', 3 } } }, 'LR_SELECTION_SOURCE_MISSING')
    rejected(simulate { photos = { { source .. '\\plik.xmp', 3 } } }, 'LR_SELECTION_SOURCE_UNSUPPORTED')
end)

test('blokuje nieprawidłową ocenę i ścieżkę względną', function()
    rejected(simulate { photos = { { photos[1][1], 5.5 } } }, 'LR_SELECTION_INVALID_RATING')
    rejected(simulate { photos = { { 'R.CR3', 3 } } }, 'LR_SELECTION_INVALID_PATH')
end)

test('błąd SDK ma kod bez prywatnej ścieżki', function()
    local result = simulate { batchError = true }
    rejected(result, 'LR_SELECTION_READ_FAILED')
    local body = result.summary and viewText(result.summary) or result.message.info
    assert(not body:find('prywatny-katalog', 1, true))
end)

test('nie zapisuje w katalogu tymczasowym używanym jako folder oryginałów', function()
    local path = temp .. '\\oryginał.CR3'
    rejected(simulate { photos = { { path, 1 } }, files = { path } }, 'LR_WORKER_TEMP_IS_SOURCE')
end)

test('odświeżenie ocen jest osobnym zleceniem i nie żąda zastąpienia selekcji', function()
    local result = simulate { mode = 'ratings' }
    assert(result.jobs[1].mode == 'ratings' and #result.confirms == 0)
end)

test('zastąpienie selekcji uruchamia worker tylko po osobnym potwierdzeniu', function()
    local canceled = simulate { mode = 'replace' }
    assert(#canceled.jobs == 0 and #canceled.confirms == 1)
    local accepted = simulate { mode = 'replace', confirm = true }
    assert(accepted.jobs[1].mode == 'replace' and #accepted.confirms == 1)
end)

test('nie próbuje uruchomić workera z niebezpiecznej ścieżki, z błędnym UUID ani na macOS', function()
    for _, symbol in ipairs({ '%', '!', '&', '^', '"', '\n' }) do
        rejected(simulate { pluginPath = 'C:\\PreviewGenerator' .. symbol .. 'Package' }, 'LR_WORKER_UNSAFE_PATH')
    end
    rejected(simulate { id = 'abc&xyz' }, 'LR_WORKER_INVALID_ID')
    rejected(simulate { otherPlatform = true }, 'LR_WORKER_WINDOWS_REQUIRED')
end)

test('brak pliku wykonywalnego blokuje uruchomienie', function()
    rejected(simulate { missingExe = true }, 'LR_WORKER_MISSING')
end)

test('worker otrzymuje zamknięte zlecenie zapisane bezpośrednio bez przenoszenia', function()
    local result = simulate { rejectMove = true }
    assert(#result.jobs == 1, 'Nie uruchomiono workera bez przenoszenia zlecenia')
    assert(result.jobFilePath == result.jobs[1].base .. '.json', 'Zapis utworzył plik pośredni')
    assert(not read(result.jobs[1].base .. '.tmp'))
end)

test('zlecenie dociera do workera, gdy zapis lub zamknięcie zwróci nil po sukcesie', function()
    for _, step in ipairs({ 'write', 'close' }) do
        local result = simulate { temp = 'C:\\Temp', ioReturnNil = step }
        assert(#result.jobs == 1, step .. ' odrzuciło w pełni zapisane zlecenie')
        contains(result.jobs[1].body, '"name":"żuraw.CR3"')
        assert(result.jobs[1].body:sub(-3) == ']}\n' and not read(result.jobs[1].base .. '.tmp'))
    end
end)

test('błędy zapisu mają kody etapów, bez prywatnych danych i uruchamiania workera', function()
    local cases = {
        { 'open', 'LR_WORKER_JOB_OPEN_FAILED' },
        { 'write', 'LR_WORKER_JOB_WRITE_FAILED' },
        { 'close', 'LR_WORKER_JOB_CLOSE_FAILED' },
        { 'truncated', 'LR_WORKER_JOB_READBACK_FAILED' },
        { 'readback', 'LR_WORKER_JOB_READBACK_FAILED' },
        { 'replaced', 'LR_WORKER_JOB_READBACK_FAILED' },
    }
    for _, case in ipairs(cases) do
        local result = simulate { temp = 'C:\\Temp', ioFailure = case[1] }
        rejected(result, case[2])
        local summary = viewText(result.summary)
        contains(summary, '01234567-abcd-4567-89ab-')
        assert(not summary:find('prywatny-katalog', 1, true) and not summary:find('C:\\Temp', 1, true))
        local base = string.format('/test-output/preview-01234567-abcd-4567-89ab-%012x', serial)
        assert(not read(base .. '.tmp'))
        if case[1] == 'replaced' then
            assert(read(base .. '.json') == 'cudza zawartość')
        elseif case[1] == 'readback' then
            assert(read(base .. '.json'), 'Plik o niepotwierdzonej zawartości musi pozostać')
        else
            assert(not read(base .. '.json'))
        end
    end
end)

test('błąd otwarcia pliku w katalogu TEMP z Unicode daje bezpieczną wskazówkę', function()
    local result = simulate { ioOpenError = true }
    rejected(result, 'LR_WORKER_TEMP_PATH_WRITE_FAILED')
    contains(viewText(result.summary), 'TEMP i TMP')
end)

test('kolizja przed sprawdzeniem i przy otwieraniu nie nadpisuje ani nie usuwa cudzego pliku', function()
    local id = '01234567-abcd-4567-89ab-00000000c011'
    local base = '/test-output/preview-' .. id
    put(base .. '.json', 'wcześniejsze zlecenie')
    rejected(simulate { id = id }, 'LR_WORKER_TEMP_COLLISION')
    assert(not read(base .. '.tmp') and read(base .. '.json') == 'wcześniejsze zlecenie')
    assert(os.remove(base .. '.json'))
    rejected(simulate { id = id, collisionOnOpen = true }, 'LR_WORKER_TEMP_COLLISION')
    assert(not read(base .. '.tmp') and read(base .. '.json') == 'cudza zawartość')
end)

test('nieuruchomiony worker oddaje własne zlecenie do posprzątania, zachowuje cudze dane', function()
    local result = simulate { launchFailure = 'unchanged' }
    contains(viewText(result.summary), 'LR_WORKER_PROCESS_FAILED')
    assert(not read(result.jobs[1].base .. '.json'), 'Pozostało nieodebrane własne zlecenie')
    local collision = simulate { launchFailure = 'changed' }
    contains(viewText(collision.summary), 'LR_WORKER_PROCESS_FAILED')
    assert(read(collision.jobs[1].base .. '.json') == 'cudza zawartość')
end)

test('worker bez dostępu do pliku wyniku pozostawia cudzy wynik i sprząta własne zlecenie', function()
    local result = simulate { jobTransportCollision = true }
    contains(viewText(result.summary), 'LR_WORKER_PROCESS_FAILED')
    local base = result.jobs[1].base
    assert(read(base .. '.result') == 'cudza zawartość' and not read(base .. '.json'))
end)

test('pokazuje liczbowy postęp i pomija błędne lub cofnięte wartości', function()
    local result = simulate { progress = { '0/3', '4/3', '1/3\n', '1/3', '0/3', 'oops', '3/3' } }
    assert(#result.portions == 2, 'Poprawne próbki postępu nie dotarły do SDK')
    assert(result.portions[1][1] == 1 and result.portions[1][2] == 4)
    assert(result.portions[2][1] == 3 and result.portions[2][2] == 4)
    contains(result.captions[1], '0 / 3')
    contains(result.captions[2], '1 / 3')
end)

test('kod błędu i identyfikator workera dają się skopiować, raport otwiera się na żądanie', function()
    local result = simulate {
        exitCode = 1,
        responses = { generate = 'ERROR\nPREVIEW_WRITE_FAILED\nSprawdź katalog zapisu.\n\n' .. reportFile .. '\n' },
        open = { 'Pokaż raport' },
    }
    contains(viewText(result.summary), 'Sprawdź katalog zapisu.')
    local copy = find(result.summary.contents, function(view)
        return view.kind == 'edit_field' and type(view.value) == 'string' and view.value:find('PREVIEW_WRITE_FAILED', 1, true)
    end)
    assert(copy, 'Kod błędu musi być kopiowalny')
    contains(copy.value, result.jobs[1].id)
    assert(result.opened[1] == reportFile)
end)

test('niepełne generowanie pokazuje kopiowalną listę nazw i zachęca do wznowienia', function()
    local failed = 'żuraw.CR3\nze spacją 1.NEF\n'
    local result = simulate {
        exitCode = 1,
        responses = { generate = 'ERROR\nLR_JOB_INCOMPLETE\nNiepełny zestaw.\n\n' .. reportFile .. '\n' },
        failed = failed,
    }
    local field = find(result.summary.contents, function(view)
        return view.kind == 'edit_field' and type(view.value) == 'string' and view.value:find('żuraw.CR3', 1, true)
    end)
    assert(field and field.value == 'żuraw.CR3\nze spacją 1.NEF', 'Pole ma zawierać tylko nazwy plików')
    contains(viewText(result.summary), 'gotowe podglądy zostaną pominięte')
    assert(not read(result.jobs[1].base .. '.failed'), 'Plik nieudanych nazw ma być usunięty po odczycie')
end)

test('pomija niedozwolone ścieżki w wyniku i nie czyta listy przy innych błędach', function()
    local failed = 'żuraw.CR3\nC:\\Users\\prywatny-katalog\\A.NEF\n'
    local result = simulate {
        exitCode = 1,
        responses = { generate = 'ERROR\nLR_JOB_INCOMPLETE\nNiepełny zestaw.\n\n\n' },
        failed = failed,
    }
    assert(not viewText(result.summary):find('prywatny-katalog', 1, true))
    local otherError = simulate {
        exitCode = 1,
        responses = { generate = 'ERROR\nLR_JOB_OTHER\nBłąd.\n\n\n' },
        failed = failed,
    }
    assert(not viewText(otherError.summary):find('żuraw.CR3', 1, true))
    assert(read(otherError.jobs[1].base .. '.failed') == failed)
end)

test('nie myli błędnego procesu, niepoprawnego wyniku ani statusu sukcesu przy kodzie wyjścia błędu', function()
    local failed = simulate { executeError = true }
    contains(viewText(failed.summary), 'LR_WORKER_PROCESS_FAILED')
    assert(failed.progress == failed.progressDone)
    local malformed = simulate { responses = { generate = 'OK\nLR_WORKER_OK\n' } }
    contains(viewText(malformed.summary), 'LR_WORKER_RESULT_INVALID')
    assert(not read(malformed.jobs[1].base .. '.result'))
    local mismatched = simulate { exitCode = 7 }
    contains(viewText(mismatched.summary), 'LR_WORKER_PROCESS_FAILED')
end)

test('ręczne sprawdzenie działa bez katalogu i możliwości zapisu zlecenia, wysyła metadane w EN', function()
    local result = simulate { check = true, ioFailure = 'write', lang = 'en-US',
        responses = { check = 'CURRENT\nUPDATES_CURRENT\nUp to date.\n\n\n' } }
    local job = assert(result.jobs[1], 'Sprawdzenie aktualizacji powinno działać bez zapisu pliku w Lua')
    assert(job.action == 'check' and job.cliLang == 'en' and job.cliVersion == version and not job.body)
    contains(viewText(result.summary), 'Up to date.')
    assert(result.batchCalls == 0 and result.listed == 0)
end)

test('wynik po powrocie z procesu czeka na pełny zapis sprawdzenia i pobrania', function()
    local result = simulate { check = true, confirm = true, deferred = true, temp = 'D:\\Temp SDK (Żółć)',
        responses = {check = 'UPDATE\nLR_UPDATE_AVAILABLE\nNowa wersja.\n\n\n' .. hash .. '\n',
                     install = 'OK\nLR_UPDATE_DOWNLOADED\nPobrano.\n\n\n'} }
    assert(#result.jobs == 2 and result.jobs[2].release == hash and result.waits == 8)
    contains(viewText(result.summary), 'Pobrano.')
    for _, job in ipairs(result.jobs) do assert(not read(job.base .. '.result')) end
end)

test('odrzuca rozwijane zmienne i cudzysłów w ścieżce przed wywołaniem powłoki', function()
    for _, path in ipairs { 'D:\\Tmp%PATH%', 'C:\\Temp"&&echo test', 'C:\\Tmp!PATH!', 'D:\\Tmp\nstart' } do
        rejected(simulate { check = true, temp = path }, 'LR_UPDATE_TEMP_UNSAFE')
    end
end)

test('pełny komunikat błędu od klienta zachowuje kod także przy asynchronicznym starcie', function()
    local result = simulate { check = true, exitCode = 0, responses = {
        check = 'ERROR\nLR_UPDATE_NETWORK\nBrak połączenia.\n\n\n' } }
    contains(viewText(result.summary), 'LR_UPDATE_NETWORK')
    assert(#result.jobs == 1 and #result.confirms == 0)
end)

test('odpowiedź niepełna i zakończenie z błędem nie mogą potwierdzić sukcesu', function()
    for _, case in ipairs {
        { 0, 'CURRENT\nLR_UPDATE_CURRENT\nUcięty wynik.\n\n' },
        { 1, 'CURRENT\nLR_UPDATE_CURRENT\nPozorny sukces.\n\n\n' },
    } do
        local result = simulate { check = true, exitCode = case[1], responses = {check = case[2]} }
        contains(viewText(result.summary), 'LR_WORKER_RESULT_INVALID')
        assert(#result.confirms == 0)
    end
end)

test('potwierdzenie aktualizacji przekazuje wyłącznie zidentyfikowane wydanie', function()
    local response = 'UPDATE\nUPDATES_AVAILABLE\nDostępna wersja 0.2.0. Usprawniono odczyt ocen.\n\n\n' .. hash .. '\n'
    local canceled = simulate { check = true, responses = { check = response } }
    assert(#canceled.jobs == 1 and #canceled.confirms == 1)
    contains(canceled.confirms[1].info, 'Usprawniono odczyt ocen.')
    local accepted = simulate { check = true, confirm = true, ioOpenError = true, responses = { check = response } }
    assert(#accepted.jobs == 2 and accepted.jobs[2].mode == 'install')
    local job = accepted.jobs[2]
    assert(job.action == 'install' and job.cliLang == 'pl' and job.cliVersion == version and job.release == hash and not job.body)
end)

test('nie uruchamia aktualizacji, gdy wersja wczytanej wtyczki nie jest bezpiecznym argumentem', function()
    rejected(simulate { check = true, pluginVersion = '0.1.0&x' }, 'LR_UPDATE_VERSION_MISMATCH')
end)

test('nieudane sprawdzanie pokazuje uruchomioną wersję i nie blokuje kolejnej próby', function()
    local result = simulate { check = true, updateLaunchError = true, responses = { check = false } }
    contains(viewText(result.summary), 'Wersja w Lightroomie · ' .. version)
    contains(viewText(result.summary), 'Nie udało się sprawdzić wersji na GitHubie.')
    assert(result.prefs.lastCheckDay == nil and result.prefs.lastCheckStatus == 'ERROR')
    local second = simulate { prefs = result.prefs, auto = true, finishTasks = true }
    assert(#second.jobs == 2 and second.jobs[2].mode == 'check')
end)

test('odróżnia nowszą wersję lokalną i nie używa pamięci innej wersji', function()
    local result = simulate { check = true, responses = {
        check = 'CURRENT\nLR_UPDATE_LOCAL_NEWER\nNowsza wersja lokalna.\n\n\n' } }
    assert(result.prefs.lastCheckStatus == 'LOCAL_NEWER' and result.prefs.lastCheckVersion == version)
    local same = simulate { prefs = result.prefs, auto = true, finishTasks = true }
    contains(viewText(same.summary), 'nowszą od wydania na GitHubie')
    result.prefs.lastCheckVersion = '0.1.0'
    local other = simulate { prefs = result.prefs, auto = true, finishTasks = true }
    assert(#other.jobs == 2)
end)

test('kod diagnostyczny aktualizacji rozróżnia uruchomienie, wyjście programu i brak wyniku', function()
    for _, failure in ipairs {
        { { updateLaunchError = true }, 'LR_WORKER_CLI_START_FAILED' },
        { { launchFailure = true }, 'LR_WORKER_CLI_START_FAILED' },
        { { exitCode = 2, collidingResult = true }, 'LR_WORKER_CLI_TRANSPORT_FAILED' },
        { { exitCode = 1 }, 'LR_WORKER_CLI_ERROR_WITHOUT_RESULT' },
        { { exitCode = 37 }, 'LR_WORKER_CLI_EXIT_FAILED' },
        { { exitCode = 0 }, 'LR_UPDATE_RESULT_TIMEOUT' },
    } do
        local options, code = failure[1], failure[2]
        options.check = true
        options.responses = { check = false }
        local result = simulate(options)
        local job = assert(result.jobs[1])
        local text = viewText(result.summary)
        contains(text, code)
        contains(text, job.id)
        assert(not text:find('prywatny-katalog', 1, true))
        if options.collidingResult then assert(read(job.base .. '.result') == 'cudza zawartość') end
    end
end)

test('pokazuje poprawną odpowiedź, gdy przed instalacją wersja jest już aktualna lub kanał wyłączono', function()
    for _, reply in ipairs {
        { 'CURRENT', 'LR_UPDATE_CURRENT', 'The plug-in is up to date.' },
        { 'UNCONFIGURED', 'LR_UPDATE_UNCONFIGURED', 'The update channel is not configured.' },
    } do
        local result = simulate { check = true, confirm = true, lang = 'en', responses = {
            check = 'UPDATE\nLR_UPDATE_AVAILABLE\nVersion 0.2.0 is available. Improved rating reads.\n\n\n' .. hash .. '\n',
            install = table.concat(reply, '\n') .. '\n\n\n',
        } }
        assert(#result.jobs == 2 and result.jobs[2].mode == 'install')
        contains(result.confirms[1].info, 'Improved rating reads.')
        contains(viewText(result.summary), reply[3])
        assert(result.prefs.lastCheckStatus == reply[1])
    end
end)

test('widoczny aktualizator przejmuje postęp bez drugiego okna z fałszywym wynikiem', function()
    local responses = {
        check = 'UPDATE\nLR_UPDATE_AUTO_AVAILABLE\nPreview Generator 1.7.1\n\n\n' .. hash .. '\n',
        install = 'OK\nLR_UPDATE_WINDOW_OPEN\nOtwarto aktualizator.\n\n\n',
    }
    local result = simulate { check = true, confirm = true, responses = responses }
    assert(#result.confirms == 1 and #result.jobs == 2 and result.jobs[2].mode == 'install')
    assert(not result.summary and result.prefs.lastCheckStatus == 'UPDATE')
end)

test('jedna zgoda pobiera i zleca instalację po zamknięciu, bez otwierania folderu', function()
    local responses = {
        check = 'UPDATE\nLR_UPDATE_AUTO_AVAILABLE\nPreview Generator 1.7.0\n\n\n' .. hash .. '\n',
        install = 'OK\nLR_UPDATE_QUEUED\nPoczekam na zamknięcie Lightrooma.\n\n\n',
    }
    local result = simulate { check = true, confirm = true, responses = responses }
    assert(#result.confirms == 1 and #result.jobs == 2 and result.jobs[2].mode == 'install')
    assert(result.confirms[1].action == 'Aktualizuj')
    assert(result.prefs.lastCheckStatus == 'QUEUED')
    contains(viewText(result.summary), 'Poczekam na zamknięcie')
    assert(not viewText(result.summary):find('Otwórz folder', 1, true))
    local canceled = simulate { check = true, confirm = false, responses = responses }
    assert(#canceled.jobs == 1)
    local waiting = simulate { check = true, responses = {check = 'CURRENT\nLR_UPDATE_QUEUED\nOczekuje.\n\n\n'} }
    assert(#waiting.jobs == 1 and #waiting.confirms == 0 and waiting.prefs.lastCheckStatus == 'QUEUED')
end)

test('aktualizacja bez poprawnego SHA-256 nie wywołuje instalatora', function()
    local result = simulate {
        check = true, confirm = true,
        responses = { check = 'UPDATE\nUPDATES_AVAILABLE\nNowa wersja.\n\n\nniepoprawny\n' },
    }
    assert(#result.jobs == 1 and #result.confirms == 0)
    contains(viewText(result.summary), 'LR_WORKER_RESULT_INVALID')
end)

test('sprawdzanie w tle jest dobrowolne, nie blokuje generowania i odbywa się raz dziennie', function()
    local result = simulate { auto = true, finishTasks = true }
    assert(#result.tasks == 1 and #result.jobs == 2 and #result.confirms == 0)
    assert(#result.bezels == 0)
    assert(result.jobs[1].mode == 'generate' and result.jobs[2].mode == 'check', 'Generowanie nie ma czekać na sieć')
    assert(result.defaultAuto == false)
    local second = simulate { prefs = result.prefs }
    assert(second.defaultAuto == true and #second.jobs == 1 and #second.tasks == 0)
    contains(viewText(second.summary), 'kanał aktualizacji nieskonfigurowany')
end)

test('pokazuje powiadomienie PL i EN także po zamknięciu wyniku generowania', function()
    local response = 'UPDATE\nLR_UPDATE_AVAILABLE\nNew release.\n\n\n' .. hash .. '\n'
    for _, sample in ipairs {
        { 'pl', 'trwa sprawdzanie w tle', 'dostępna aktualizacja' },
        { 'en', 'checking in the background', 'update available' },
    } do
        local result = simulate { auto = true, finishTasks = true, lang = sample[1], responses = { check = response } }
        contains(viewText(result.summary), sample[2])
        assert(#result.bezels == 1 and #result.confirms == 0)
        contains(result.bezels[1], sample[3])
    end
end)

test('brak modułu UUID nie powoduje błędu ładowania i nie tworzy zlecenia', function()
    rejected(simulate { noUuid = true }, 'LR_WORKER_INVALID_ID')
end)

local function exportRow(name, rating, origin)
    return { photo = { (origin or source) .. '\\' .. name, rating }, path = destination .. '\\' .. name }
end

test('wersja w menu i sprawdzanie po eksporcie korzystają z wczytanego wydania', function()
    contains(manifest.LrLibraryMenuItems[2].title, version)
    local prefs = { autoCheck = true }
    local options = { exportRenditions = { exportRow('A.CR3', 4) }, prefs = prefs, finishTasks = true }
    local first = simulate(options)
    assert(#first.jobs == 2 and first.jobs[1].mode == 'export' and first.jobs[2].mode == 'check')
    assert(prefs.lastCheckVersion == version)
    assert(#simulate(options).jobs == 1)
    options.prefs = { autoCheck = false }
    assert(#simulate(options).jobs == 1)
end)

test('T: liczby Lightrooma, folderu i wyboru AI są niezależne od zaznaczenia', function()
    for _, lang in ipairs { 'pl', 'en' } do
        local stats = { folders = { 'T:\\RAWY ALL' }, entryCount = 446, folderCount = 1, fileCount = 445,
            rawCount = 442, jpegCount = 0, xmpCount = 2, otherCount = 1, otherExtensions = { txt = 1 },
            originalCount = 442, catalogCount = 396, ratedCount = 208, ratings = { 200, 8, 0, 0, 0 },
            pickedCount = 0, rejectedCount = 0, selectedCount = 37, selectedRatedCount = 37,
            selectedVirtualCount = 0, selectedUnknownCount = 0,
            entryStatus = 'complete', diskStatus = 'complete', selectionStatus = 'complete',
            membershipStatus = 'complete', ratingsStatus = 'complete', flagsStatus = 'complete', catalogStatus = 'complete' }
        local args = { exportRenditions = {}, dialogOnly = true, lang = lang,
            finishTasks = true, mockStats = stats, scope = 'source' }
        local r = simulate(args)
        local s = r.settings
        local labels = lang == 'pl' and { 'Zdjęcia na dysku', 'W katalogu', 'Z gwiazdkami', 'Preselekcja AI', 'Podglądy WebP' }
            or { 'Photos on disk', 'In catalog', 'Starred', 'AI shortlist', 'WebP previews' }
        local sourceNote = lang == 'pl' and 'AI według importu do katalogu' or 'AI based on catalog import'
        local metrics = r.sections[1][1][1]
        local width = (#labels - 1) * metrics.spacing
        for i, label in ipairs(labels) do
            assert(metrics[i][1].title == label, 'Myląca etykieta licznika: ' .. metrics[i][1].title)
            width = width + metrics[i][1].width
        end
        assert(width <= 500, 'Liczniki wychodzą poza dotychczasową szerokość panelu')
        assert(s.pgCatalog == '396', 'Katalog zawiera 396 oryginałów')
        assert(s.pgPhotos == '442' and s.pgRated == '208' and s.pgWebP == '442')
        contains(s.pgInventory, '446')
        contains(s.pgDetails, '445')
        contains(s.pgDetails, 'TXT 1')
        contains(s.pgContext, lang == 'pl' and 'Zaznaczone w Lightroomie: 37' or 'Selected in Lightroom: 37')
        contains(s.pgContext, lang == 'pl' and 'Poza katalogiem: 46' or 'Outside catalog: 46')
        assert(s.pgRejected == '0' and s.pgAI == 'auto' and s.pgPicked == '396')
        assert(s.pgAINote == sourceNote)
        for _, sample in ipairs {
            { mode = 'flags', picked = '0', note = '' },
            { mode = 'keep', picked = '—', note = '' },
            { mode = 'import', picked = '396', note = sourceNote },
            { mode = 'auto', picked = '396', note = sourceNote },
        } do
            s.pgAI = sample.mode
            r.observers.pgAI()
            assert(s.pgPicked == sample.picked and s.pgAINote == sample.note)
            assert(s.pgWebP == '442' and s.pgCatalog == '396' and s.pgRated == '208')
        end
        s.previewScope = 'selected'
        r.observers.previewScope()
        assert(not s.pgAIEnabled and s.pgWebP == '37' and s.pgPicked == '—' and s.pgAINote == '')
        stats.membershipStatus, stats.catalogStatus = 'partial', 'partial'
        local partial = simulate(args).settings
        assert(partial.pgPicked == '—' and partial.pgCatalog == '≥396')
        stats.membershipStatus, stats.flagsStatus = 'complete', 'unavailable'
        local missingFlags = simulate(args).settings
        assert(missingFlags.pgCatalog == '396' and missingFlags.pgPicked == '396')
        assert(missingFlags.pgRated == '208' and missingFlags.pgRejected == '—')
        stats.entryStatus, stats.entryError = 'partial', 'LR_EXPORT_STATS_ENTRIES_CHANGED'
        local changed = simulate(args).settings
        assert(changed.pgPicked == '—')
        contains(changed.pgDetails, 'LR_EXPORT_STATS_ENTRIES_CHANGED')
        contains(changed.pgInventory, lang == 'pl' and 'Odśwież' or 'Refresh')
        stats.entryStatus, stats.entryError = 'complete', nil
        stats.catalogError = 'LR_EXPORT_FOLDER_PATH_MISMATCH'
        local mismatch = simulate(args).settings
        assert(mismatch.pgPicked == '—' and mismatch.pgWebP == '0')
        contains(mismatch.pgMessage, lang == 'pl' and 'mapowanie' or 'mapped drive')
        stats.catalogError = nil
        stats.folders[2] = 'T:\\Other'
        assert(simulate(args).settings.pgPicked == '—')
    end
end)

test('eksport z kopiami zachowuje postęp Lightrooma, a podglądy u źródła mają własny postęp', function()
    local rows = { exportRow('A.CR3'), exportRow('B.CR3') }
    local previews = simulate {
        scope = 'source', exportRenditions = rows, files = { rows[1].photo[1], rows[2].photo[1] },
        catalogPhotos = { rows[1].photo, rows[2].photo }, progress = { '1/2', '2/2' },
    }
    assert(previews.standaloneProgress and not previews.renderPortion)
    assert(previews.skipped == 2 and previews.renderCalls == 0 and previews.waited == 0)
    assert(#previews.jobs == 1 and previews.jobs[1].mode == 'source_folder')
    assert(previews.progressDone == 1 and previews.exportCancelable == true)
    assert(#previews.portions == 2 and previews.portions[1][1] == 1/3 and previews.portions[2][1] == 2/3)

    local copies = simulate { exportRenditions = rows, progress = { '1/2', '2/2' } }
    assert(not copies.standaloneProgress and copies.renderPortion == 0.65)
    assert(copies.renderCalls == 1 and copies.waited == 2 and #copies.jobs == 1)
    assert(copies.progressDone == 1 and copies.exportCancelable == true)
    assert(#copies.portions == 2 and math.abs(copies.portions[1][1] - (0.65 + 0.35/3)) < 0.00001
        and math.abs(copies.portions[2][1] - (0.65 + 2*0.35/3)) < 0.00001)
end)

test('anuluje eksport WebP u źródła i po kopiowaniu, w trakcie lub przed pierwszą próbką', function()
    local rows = { exportRow('A.CR3'), exportRow('B.CR3') }
    for _, scope in ipairs { 'source', 'selected' } do
        local args = { scope = scope, exportRenditions = rows, files = { rows[1].photo[1], rows[2].photo[1] },
            catalogPhotos = { rows[1].photo, rows[2].photo }, lang = 'en', progress = { '1/3\n', '2/3', '3/3' } }
        for _, beforeProgress in ipairs { false, true } do
            args.cancelBeforeProgress = beforeProgress
            args.cancelAtSample = not beforeProgress and 2 or nil
            local result = simulate(args)
            assert(result.cancelSignals == 1 and #result.jobs == 1 and #result.dialogs == 0)
            assert(result.progress == 1 and result.progressDone == 1)
            assert(result.logs[#result.logs].code == 'LR_EXPORT_CANCELED')
            assert(not read(result.jobs[1].base .. '.cancel'), 'Anulowanie pozostawiło plik sygnału')
            if beforeProgress then
                assert(#result.portions == 0)
            else
                assert(#result.portions >= 1)
                assert(result.captions[2] == 'Previews processed · 1 / 3')
            end
        end
    end
end)

test('anuluje ponowienie WebP i Bibliotekę bez nowego dialogu błędu', function()
    local retry = simulate { exportRenditions = { exportRow('A.CR3') }, failFirstExport = true,
        retryPreviews = true, cancelOnRetry = true, progress = { '1/3', '2/3', '3/3' }, cancelAtSample = 2 }
    assert(#retry.jobs == 2 and #retry.dialogs == 1 and retry.waited == 1 and retry.cancelSignals == 1)
    assert(retry.progress == 2 and retry.progressDone == 2 and #retry.portions >= 1)
    assert(not read(retry.jobs[2].base .. '.cancel'))

    local library = simulate { cancelBeforeProgress = true }
    assert(#library.jobs == 1 and #library.dialogs == 1 and library.cancelSignals == 1 and not library.summary)
    assert(library.progressDone == 1 and not read(library.jobs[1].base .. '.cancel'))
    local beforeLaunch = simulate { cancelBeforeLaunch = true }
    assert(#beforeLaunch.jobs == 0 and not beforeLaunch.summary)
    assert(beforeLaunch.progressDone == 1)
end)

test('potwierdza pełny wynik mimo kliknięcia anulowania po zapisie', function()
    local rows = { exportRow('A.CR3') }
    local afterResult = simulate { exportRenditions = rows, cancelAtCompletion = true }
    assert(not afterResult.cancelSignals)
    local afterCommit = simulate { exportRenditions = rows, progress = { '1/1' }, cancelAtSample = 1,
        alreadyCommitted = true }
    assert(afterCommit.cancelSignals == 1)
    for _, result in ipairs { afterResult, afterCommit } do
        assert(#result.jobs == 1 and #result.dialogs == 1)
        assert(result.progressDone == 1 and result.logs[#result.logs].code == 'LR_JOB_DONE')
        assert(not read(result.jobs[1].base .. '.cancel'))
    end
end)

test('błąd uruchomienia asynchronicznego workera zamyka pasek i sprząta zlecenie', function()
    local result = simulate { startWorkerError = true }
    rejected(result, 'LR_WORKER_PROCESS_FAILED')
    assert(result.progressDone == 1 and not read(result.jobFilePath))
end)

test('błędy odczytu i wyświetlania są rejestrowane, a zadanie nadal można anulować', function()
    local result = simulate { progress = { '1/3', '2/3', '3/3' }, cancelAtSample = 3,
        progressReadError = true, progressUpdateError = true }
    local seen = {}
    for _, row in ipairs(result.logs) do seen[row.code] = row.id end
    assert(seen.LR_WORKER_PROGRESS_READ_FAILED == result.jobs[1].id)
    assert(seen.LR_WORKER_PROGRESS_DISPLAY_FAILED == result.jobs[1].id)
    assert(result.cancelSignals == 1 and not result.summary and result.progressDone == 1)

    local cancelCheck = simulate { progress = { '1/3', '2/3', '3/3' }, cancelReadError = true }
    local failures = 0
    for _, row in ipairs(cancelCheck.logs) do
        if row.code == 'LR_WORKER_CANCEL_CHECK_FAILED' then failures = failures + 1 end
    end
    assert(failures == 1 and #cancelCheck.portions == 3 and cancelCheck.summary and cancelCheck.progressDone == 1)
end)

test('przejściowy błąd zapisu żądania ma kod z ID i ponawianie aż do odpowiedzi workera', function()
    local samples = {}
    for index = 1, 25 do samples[index] = ('%d/25'):format(index) end
    local result = simulate { lang = 'en', progress = samples, cancelAtSample = 1, cancelFileFailures = 1 }
    assert(result.cancelFileAttempts == 2 and result.cancelSignals == 1 and not result.summary)
    assert(not read(result.jobs[1].base .. '.cancel') and result.progressDone == 1)
    contains(result.captions[1], 'Could not send the stop request')
    contains(result.captions[1], 'LR_WORKER_CANCEL_SIGNAL_FAILED')
    contains(result.captions[1], result.jobs[1].id)
    assert(result.captions[2] == 'Stopping WebP generation…')
end)

test('konwersja czeka na proces GUI i przekazuje ten sam katalog TEMP co Lightroom', function()
    local result = simulate {}
    assert(result.jobs[1].waitsForProcess, 'Powłoka musi czekać na zakończenie silnika GUI')
    assert(result.jobs[1].explicitTemp, 'Mostek i silnik muszą używać tego samego katalogu tymczasowego')
    local special = simulate { temp = 'D:\\Temp !100%' }
    assert(special.jobs[1].waitsForProcess and not special.jobs[1].explicitTemp and special.summary)
end)

test('brak postępu pozostawia heartbeat i ślad wznowienia oraz końca procesu', function()
    local result = simulate { lang = 'en', progress = { '1/3', '2/3', '3/3' }, pauseAfterSample = { 650 } }
    local entries, heartbeats = {}, 0
    for _, row in ipairs(result.logs) do
        assert(row.id == result.jobs[1].id)
        entries[row.code] = row
        if row.code == 'LR_WORKER_HEARTBEAT' then heartbeats = heartbeats + 1 end
    end
    assert(entries.LR_WORKER_PROCESS_CALL_STARTED, 'Brakuje śladu wejścia do wywołania procesu')
    assert(heartbeats >= 2, 'Brakuje regularnego sygnału aktywności')
    assert(entries.LR_WORKER_NO_PROGRESS.counts.processed == 1)
    assert(entries.LR_WORKER_NO_PROGRESS.counts.total == 3)
    assert(entries.LR_WORKER_PROGRESS_RESUMED.counts.processed == 2)
    assert(entries.LR_WORKER_PROCESS_EXITED.counts.exitCode == 0)
    assert(entries.LR_WORKER_RESULT_READ and result.progressDone == 1)
    local captions = table.concat(result.captions, '\n')
    contains(captions, 'No new progress')
    contains(result.captions[#result.captions], '3 / 3')
end)

test('po anulowaniu Lightroom loguje oczekiwanie i nie ogłasza końca przed odpowiedzią', function()
    local result = simulate { lang = 'en', cancelBeforeProgress = true, cancelReplyDelay = 130 }
    local entries = {}
    for index, row in ipairs(result.logs) do entries[row.code] = index end
    assert(entries.LR_WORKER_CANCEL_REQUESTED and entries.LR_WORKER_CANCEL_SIGNAL_SENT,
        'Brakuje śladu kliknięcia i wysłania sygnału')
    assert(entries.LR_CANCEL_PENDING and entries.LR_CANCEL_PENDING < entries.LR_JOB_CANCELLED)
    assert(entries.LR_WORKER_CANCEL_SIGNAL_SENT < entries.LR_CANCEL_PENDING)
    local captions = table.concat(result.captions, '\n')
    contains(captions, 'Waiting for Preview Generator to stop')
    assert(result.cancelSignals == 1 and not result.summary and result.progressDone == 1)
end)

test('zamyka pasek po końcu procesu, nawet gdy pełny wynik nie dotarł', function()
    local missing = simulate { missingResult = true }
    contains(viewText(missing.summary), 'LR_WORKER_RESULT_MISSING')
    assert(missing.progressDone == 1)
    local split = simulate { responses = { generate = 'OK\nLR_WORKER_OK\nCzęściowy wynik.\n\n' } }
    contains(viewText(split.summary), 'LR_WORKER_RESULT_INVALID')
    assert(split.progressDone == 1)
end)

test('blokada zapisu pokazuje właściwy następny krok, identyfikator i ścieżkę raportu', function()
    local cases = {
        { 'pl', 'LR_DESTINATION_LOCKED', 'wstrzymaj synchronizację' },
        { 'en', 'LR_DESTINATION_WRITE_FAILED', 'free space and write permissions' },
    }
    for _, case in ipairs(cases) do
        local lang, code, hint = unpack(case)
        local result = simulate { lang = lang, exportRenditions = { exportRow('A.CR3') }, exitCode = 1,
            responses = { export = 'ERROR\n' .. code .. '\nKomunikat silnika.\n\n' .. reportFile .. '\n' } }
        local summary = viewText(result.summary)
        contains(summary, hint)
        contains(summary, code .. '  ' .. result.jobs[1].id)
        contains(summary, reportFile)
        assert(result.progressDone == 1 and #result.jobs == 1)
    end
end)

test('anulowanie podglądów u źródła pomija wszystkie kopie i zamyka postęp bez uruchamiania workera', function()
    local rows = { exportRow('A.CR3'), exportRow('B.CR3') }
    local result = simulate { scope = 'source', exportRenditions = rows, cancelAtSkip = 1 }
    assert(result.skipped == 2 and result.renderCalls == 0 and result.waited == 0 and result.listed == 0)
    assert(result.progress == 1 and result.progressDone == 1)
    assert(#result.jobs == 0 and #result.dialogs == 0 and #result.portions == 0)
    assert(result.logs[#result.logs].code == 'LR_EXPORT_CANCELED')
end)

test('błąd uruchomienia postępu SDK kończy oba eksporty czytelnym komunikatem i bez kopii', function()
    for _, scope in ipairs { 'source', 'selected' } do
        local result = simulate { scope = scope, exportRenditions = { exportRow('A.CR3') }, exportProgressError = true }
        rejected(result, 'LR_EXPORT_PROGRESS_UNAVAILABLE')
        assert(result.renderCalls == 0 and result.waited == 0)
        assert(result.logs[#result.logs].code == 'LR_EXPORT_PROGRESS_UNAVAILABLE')
        local c = result.logs[#result.logs].counts
        assert(c and c.exportFailed == 1 and c.sdkException == 1 and c.sdkReason == 7)
    end
end)

test('37 zaznaczonych nie ogranicza 396 potwierdzonych i 442 podglądów u źródła', function()
    local files, photos, rows = {}, {}, {}
    for i = 1, 442 do
        local row = exportRow(string.format('IMG_%04d.CR3', i), i <= 208 and 2 or 0, 'T:\\RAWY ALL')
        row.photo[4] = 0
        files[i] = row.photo[1]
        if i <= 396 then photos[i] = row.photo end
        if i <= 37 then rows[i] = row end
    end
    local args = { source = 'T:\\RAWY ALL', exportRenditions = rows, scope = 'source', ai = 'import', files = files, catalogPhotos = photos }
    local response = simulate(args)
    local body = assert(response.jobs[1], response.summary and viewText(response.summary) or 'full-folder job missing').body
    assert(response.yields == 1 and response.waited == 0 and response.renderCalls == 0)
    local function occurrences(text, word)
        local _, n = text:gsub(word, '')
        return n
    end
    assert(occurrences(body, '"name":') == 442 and occurrences(body, '"selected":true') == 37)
    assert(occurrences(body, '"ai":true') == 396 and occurrences(body, '"rating":2') == 208)
    assert(occurrences(body, '"flag":%-1') == 0)
    args.ai = 'keep'
    local refresh = simulate(args)
    assert(occurrences(refresh.jobs[1].body, '"ai":null') == 442)
end)

test('preselekcja przy źródle oznacza 707 pozycji z katalogu i wysyła wszystkie 998 do WebP', function()
    local folder = 'T:\\RAWY ALL'
    local files, catalog = {}, {}
    for i = 1, 998 do
        local path = folder .. string.format('\\AI_%04d.CR3', i)
        files[i] = path
        if i <= 604 or i >= 896 then
            local rating = i >= 271 and i <= 604 and 2 or 0
            if i == 1 or i == 998 then rating = nil end
            catalog[#catalog + 1] = { path, rating, false, 0 }
        end
    end
    local selected = catalog[707]
    local errors = {}
    local function expect(label, actual, expected)
        if actual ~= expected then
            errors[#errors + 1] = label .. ': oczekiwano ' .. tostring(expected) .. ', jest ' .. tostring(actual)
        end
    end
    for _, sample in ipairs {
        { name = 'domyślny eksport', panelAi = '707', marked = 707 },
        { name = 'zapisane Not specified z 1.8.2', savedAi = 'unknown', panelAi = '707', marked = 707 },
        { name = 'zapisane Not specified z 1.8.2 bez okna', savedAi = 'unknown', skipDialog = true, marked = 707 },
        { name = 'preset 1.8.2 wczytany po otwarciu okna', ai = 'unknown', panelAi = '707', marked = 707 },
        { name = 'jawne zachowanie oznaczeń', ai = 'keep', panelAi = '—', marked = 0 },
    } do
        local result = simulate {
            source = folder, files = files, catalogPhotos = catalog, photos = { selected },
            exportRenditions = { { photo = selected } }, useDefaultScope = true,
            savedAi = sample.savedAi, skipDialog = sample.skipDialog, ai = sample.ai, lang = 'en', finishTasks = true,
        }
        if not sample.skipDialog then
            local settings = result.settings
            assert(settings.pgAtSource and settings.previewScope == 'source')
            contains(settings.pgContext, 'Selected in Lightroom: 1')
            contains(settings.pgContext, 'Outside catalog: 291')
            expect(sample.name .. ' / tryb AI', settings.pgAI, sample.ai == 'keep' and 'keep' or 'auto')
            expect(sample.name .. ' / pliki na dysku', settings.pgPhotos, '998')
            expect(sample.name .. ' / w katalogu', settings.pgCatalog, '707')
            expect(sample.name .. ' / AI', settings.pgPicked, sample.panelAi)
            expect(sample.name .. ' / WebP', settings.pgWebP, '998')
            expect(sample.name .. ' / ocenione', settings.pgRated, '334')
            expect(sample.name .. ' / odrzucone', settings.pgRejected, '0')

            local refresh = assert(find(result.sections[1], function(view)
                return view.kind == 'push_button' and view.title == 'Refresh'
            end))
            local previousScans = result.listed
            refresh.action()
            result.tasks[#result.tasks]()
            assert(result.listed > previousScans, 'Odświeżenie ma ponownie odczytać dysk')
            expect(sample.name .. ' / AI po odświeżeniu', settings.pgPicked, sample.panelAi)
            expect(sample.name .. ' / WebP po odświeżeniu', settings.pgWebP, '998')
        end

        assert(result.skipped == 1 and result.waited == 0 and result.renderCalls == 0)
        assert(#result.jobs == 1 and result.jobs[1].mode == 'source_folder')
        local job = decodeTestJob(result.jobs[1].body)
        assert(job.folder == folder and job.full_snapshot and job.destination == nil)
        assert(#job.photos == 998)
        local inCatalog, sent, marked, incorrectAI = {}, {}, 0, 0
        for _, photo in ipairs(catalog) do inCatalog[photo[1]:sub(#folder + 2)] = photo end
        for _, photo in ipairs(job.photos) do
            assert(not sent[photo.name], 'Zdjęcie przekazane dwukrotnie: ' .. photo.name)
            sent[photo.name] = true
            local catalogPhoto = inCatalog[photo.name]
            assert(photo.selected == (catalogPhoto == selected), 'Nieprawidłowe zaznaczenie: ' .. photo.name)
            assert(photo.rating == (catalogPhoto and (catalogPhoto[2] or 0)), 'Nieprawidłowa ocena: ' .. photo.name)
            assert(photo.flag == (catalogPhoto and 0), 'Nieprawidłowa ręczna flaga: ' .. photo.name)
            if photo.ai == true then marked = marked + 1 end
            local expectedAI
            if sample.ai ~= 'keep' then expectedAI = catalogPhoto ~= nil end
            if photo.ai ~= expectedAI then incorrectAI = incorrectAI + 1 end
        end
        for _, path in ipairs(files) do
            assert(sent[path:sub(#folder + 2)], 'Brak oryginału w zleceniu: ' .. path)
        end
        expect(sample.name .. ' / AI w zleceniu', marked, sample.marked)
        expect(sample.name .. ' / błędne oznaczenia AI', incorrectAI, 0)
    end
    assert(#errors == 0, '\n' .. table.concat(errors, '\n'))
end)

test('pełny import zachowuje oznaczenia AI przy automatyce, do czasu jawnego wyboru importu', function()
    local row = exportRow('A.CR3', 5)
    row.photo[4] = 0
    local other = { source .. '\\B.CR3', 0, false, 0 }
    local args = { exportRenditions = { row }, photos = { row.photo }, useDefaultScope = true,
        files = { row.photo[1], other[1] }, catalogPhotos = { row.photo, other }, finishTasks = true }
    local automatic = simulate(args)
    assert(automatic.settings.pgPicked == '—' and automatic.settings.pgWebP == '2')
    local job = decodeTestJob(assert(automatic.jobs[1]).body)
    assert(#job.photos == 2 and job.photos[1].ai == nil and job.photos[2].ai == nil)
    contains(automatic.jobs[1].body, '"ai_source":"preserved"')

    args.ai = 'import'
    local explicit = simulate(args)
    assert(explicit.settings.pgPicked == '2' and explicit.settings.pgWebP == '2')
    job = decodeTestJob(assert(explicit.jobs[1]).body)
    assert(#job.photos == 2 and job.photos[1].ai == true and job.photos[2].ai == true)
    contains(explicit.jobs[1].body, '"ai_source":"catalog_import"')
end)

test('automatyczna preselekcja wykrywa zmianę spisu katalogu przed przekazaniem zlecenia', function()
    local row = exportRow('A.CR3', 5)
    row.photo[4] = 0
    rejected(simulate {
        exportRenditions = { row }, photos = { row.photo }, useDefaultScope = true, skipDialog = true,
        files = { row.photo[1], source .. '\\B.CR3' }, directoryEntries = { row.photo[1] },
        catalogPhotos = { row.photo },
    }, 'LR_EXPORT_STATS_ENTRIES_CHANGED')
end)

test('automatyczna preselekcja wykrywa brak oryginału ujętego w Lightroomie', function()
    local row = exportRow('A.CR3', 5)
    row.photo[4] = 0
    rejected(simulate {
        exportRenditions = { row }, photos = { row.photo }, useDefaultScope = true, skipDialog = true,
        files = { row.photo[1], source .. '\\B.CR3' },
        catalogPhotos = { row.photo, { source .. '\\brak.CR3', 0, false, 0 } },
    }, 'LR_EXPORT_STATS_CATALOG_FILE_MISSING')
end)

test('natywny panel nad lokalizacją liczy osobno dysk, flagi, oceny i plan', function()
    for _, lang in ipairs { 'pl', 'en' } do
        local stats = { folders = { source }, fileCount = 1000, rawCount = 986, jpegCount = 4,
            xmpCount = 9, otherCount = 1, otherExtensions = { png = 1 }, originalCount = 990,
            ratedCount = 40, pickedCount = 122, rejectedCount = 44, catalogCount = 707,
            ratings = { 1, 2, 3, 4, 30 }, selectedCount = 24, selectedRatedCount = 9,
            selectedVirtualCount = 0, selectedUnknownCount = 0,
            diskStatus = 'complete', selectionStatus = 'complete', catalogStatus = 'complete' }
        local result = simulate { exportRenditions = {}, dialogOnly = true, lang = lang,
            finishTasks = true, mockStats = stats }
        local s = result.settings
        assert(#result.sections == 1 and result.sections[1].title == 'Preview Generator')
        local slider = find(result.sections[1], function(v) return v.kind == 'slider' end)
        assert(slider.min == 1 and slider.max == 100 and slider.integral and slider.value == 'previewQuality')
        assert(s.previewQuality == 80 and s.pgPercent == '80%')
        assert(result.provider.exportPresetFields[1].key == 'previewQuality')
        contains(s.pgDetails, '1000')
        contains(s.pgDetails, '707 / 990')
        assert(s.pgPhotos == '990' and s.pgWebP == '24' and s.pgRated == '40' and s.pgRejected == '44')
        s.previewScope = 'folder_copy'
        result.observers.previewScope()
        assert(s.pgWebP == '990')
        contains(s.pgMessage, '24')
        assert(s.pgAI == 'auto' and s.pgPicked == '—')
        s.pgAI = 'flags'
        result.observers.pgAI()
        assert(s.pgPicked == '122')
        s.pgAI = 'import'
        result.observers.pgAI()
        assert(s.pgPicked == '707')
        contains(s.pgPath, destination .. '\\.previews-local')
        s.LR_export_useSubfolder, s.LR_export_destinationPathSuffix = true, 'Test'
        result.observers.LR_export_destinationPathSuffix()
        contains(s.pgPath, destination .. '\\Test\\.previews-local')
        s.previewQuality = 73
        result.observers.previewQuality()
        assert(s.pgPercent == '73%')
        result.provider.endDialog(s, 'cancel')
        assert(not next(result.observers))
        stats.diskStatus, stats.catalogStatus, stats.selectionStatus = 'unavailable', 'unavailable', 'partial'
        local incomplete = simulate { exportRenditions = {}, dialogOnly = true, lang = lang,
            finishTasks = true, mockStats = stats }.settings
        contains(incomplete.pgPhotos, '—')
        contains(incomplete.pgPicked, '—')
        contains(incomplete.pgWebP, '—')
    end
end)

test('cały folder oznacza także odrzucone i zdjęcia bez importu. Ponowienie nie kopiuje RAW', function()
    local row = exportRow('A.CR3', 5)
    row.photo[4] = 1
    local args = {
        exportRenditions = { row }, scope = 'folder', ai = 'flags',
        files = { row.photo[1], source .. '\\B.CR3', source .. '\\C.CR3', source .. '\\A.xmp' },
        catalogPhotos = { row.photo, {source .. '\\B.CR3', 0, false, -1} },
        failFirstExport = true, retryPreviews = true,
    }
    local result = simulate(args)
    assert(result.settings.previewScope == 'folder_copy')
    assert(result.renderCalls == 1 and #result.jobs == 2 and result.jobs[1].mode == 'folder_export')
    local body = result.jobs[1].body
    assert(result.jobs[2].body == body)
    contains(body, '"name":"B.CR3","rating":0,"selected":false,"flag":-1,"ai":false')
    contains(body, '"name":"C.CR3","rating":null,"selected":false,"flag":null,"ai":null')
    contains(body, '"name":"A.CR3","rating":5,"selected":true,"flag":1,"ai":true')
    contains(viewText(result.summary), 'WebP: 3.')
    args.stopOnReject = true
    local stopped = simulate(args)
    rejected(stopped, 'LR_EXPORT_FOLDER_REJECTED')
    assert(stopped.renderCalls == 0)
    args.stopOnReject = false
    args.exportRenditions[2] = exportRow('D.CR3', 2, 'D:\\Drugi')
    rejected(simulate(args), 'LR_SELECTION_MIXED_FOLDERS')
end)

local function assertSourceDestination(s)
    assert(s.LR_export_destinationType == 'sourceFolder', 'Eksport u źródła ma wskazywać folder oryginałów')
    assert(s.LR_export_useSubfolder == false, 'Eksport u źródła ma wyłączać podfolder Adobe')
    assert(not s.LR_export_destinationPathPrefix and not s.LR_export_destinationPathSuffix,
        'Eksport u źródła ma usuwać nieużywaną ścieżkę Adobe')
end

test('dołączony preset Oryginały RAW + WebP wybiera źródło bez podfolderu i kopii', function()
    local value = exportPreset.value
    assert(value.previewScope == 'source', 'Dołączony preset ma wybierać podglądy u źródła')
    assert(value.export_destinationType == 'sourceFolder' and value.export_useSubfolder == false)
    assert(value.collisionHandling == 'rename', 'Preset źródłowy zachowuje zdjęcia na etapie planowania')
    local row = exportRow('A.CR3', 3)
    local result = simulate {
        exportRenditions = { row }, scope = value.previewScope, destinationType = value.export_destinationType,
        useSubfolder = value.export_useSubfolder, files = { row.photo[1] }, catalogPhotos = { row.photo },
    }
    assertSourceDestination(result.settings)
    assert(result.skipped == 1 and result.renderCalls == 0 and result.waited == 0)
    assert(#result.jobs == 1 and result.jobs[1].mode == 'source_folder')
end)

test('domyślny eksport zapisuje WebP dla całego folderu RAW u źródła, również bez okna Eksport', function()
    local row = exportRow('A.CR3', 5)
    row.path = nil
    for _, skipDialog in ipairs { false, true } do
        local result = simulate {
            exportRenditions = { row }, useDefaultScope = true, skipDialog = skipDialog,
            destinationType = skipDialog and 'specificFolder' or 'chooseLater',
            destinationPrefix = temp, useSubfolder = true, destinationSuffix = 'Stary eksport', finishTasks = true,
            files = { row.photo[1], source .. '\\B.CR3', source .. '\\C.CR3', source .. '\\A.xmp' },
            catalogPhotos = { row.photo, {source .. '\\B.CR3', 0, false, -1} },
        }
        assert(find(result.provider.exportPresetFields, function(field)
            return field.key == 'previewScope' and field.default == 'source'
        end))
        assertSourceDestination(result.settings)
        if not skipDialog then
            assert(result.settings.previewScope == 'source' and result.settings.pgAtSource)
            assert(result.settings.pgPath == output and result.settings.pgWebP == '3')
        end
        assert(result.skipped == 1 and result.waited == 0 and result.renderCalls == 0)
        assert(#result.jobs == 1 and result.jobs[1].mode == 'source_folder')
        local body = result.jobs[1].body
        contains(body, '"preview_directory":".previews-local"')
        contains(body, '"full_snapshot":true')
        contains(body, '"ai_source":"partial_import"')
        contains(body, '"name":"B.CR3","rating":0,"selected":false,"flag":-1,"ai":true')
        contains(body, '"name":"A.CR3","rating":5,"selected":true')
        contains(body, '"name":"B.CR3","rating":0,"selected":false')
        contains(body, '"name":"C.CR3","rating":null,"selected":false')
        assert(not body:find('"destination"', 1, true) and not body:find('A.xmp', 1, true))
        contains(viewText(result.summary), 'WebP: 3.')
    end
end)

test('po ponownym eksporcie u źródła bieżące oceny trafiają do zlecenia bez kopii', function()
    local row = exportRow('A.CR3', 0)
    local args = {
        exportRenditions = { row }, useDefaultScope = true, files = { row.photo[1] }, catalogPhotos = { row.photo },
    }
    for _, rating in ipairs { 0, 3, 2, 0 } do
        row.photo[2] = rating
        local result = simulate(args)
        assertSourceDestination(result.settings)
        assert(result.skipped == 1 and result.renderCalls == 0 and result.waited == 0)
        local job = decodeTestJob(assert(result.jobs[1]).body)
        assert(job.folder == source and job.destination == nil)
        assert(job.photos[1].rating == rating, 'Zlecenie ma zawierać bieżącą ocenę')
        result.provider.endDialog(result.settings, 'ok')
        assertSourceDestination(result.settings)
        args.destinationType = result.settings.LR_export_destinationType
    end
end)

test('stary tryb całego folderu wraca do źródła przy Temp, wyborze później i folderze oryginałów', function()
    local row = exportRow('A.CR3', 3)
    for _, skipDialog in ipairs { false, true } do
        for _, mode in ipairs { 'specificFolder', 'chooseLater', 'sourceFolder' } do
            local result = simulate {
                exportRenditions = { row }, scope = 'folder', destinationType = mode,
                destinationPrefix = mode == 'specificFolder' and temp or destination,
                useSubfolder = false, skipDialog = skipDialog,
                files = { row.photo[1] }, catalogPhotos = { row.photo },
            }
            assert(result.settings.previewScope == 'source', 'Stara kombinacja presetu ma wrócić do źródła')
            assertSourceDestination(result.settings)
            assert(result.skipped == 1 and result.renderCalls == 0 and result.waited == 0)
            assert(#result.jobs == 1 and result.jobs[1].mode == 'source_folder')
        end
    end
end)

test('stary preset kopii do podfolderu źródła zachowuje lokalizację', function()
    local row = exportRow('A.CR3', 3)
    row.photo[4] = 0
    local copy = source .. '\\Kopie'
    row.path = copy .. '\\A.CR3'
    local result = simulate {
        exportRenditions = { row }, scope = 'folder', destinationType = 'sourceFolder',
        useSubfolder = true, destinationSuffix = 'Kopie',
        files = { row.photo[1] }, catalogPhotos = { row.photo },
        existingOutputDirectories = { copy },
        responses = { folder_export = 'OK\nLR_JOB_DONE\nWebP: 1.\n' .. copy .. '\\.previews-local\n\n' },
    }
    assert(result.settings.previewScope == 'folder_copy' and result.settings.LR_export_useSubfolder)
    assert(result.settings.LR_export_destinationPathSuffix == 'Kopie')
    assert(result.renderCalls == 1 and #result.jobs == 1 and result.jobs[1].mode == 'folder_export',
        viewText(result.summary))
    assert(decodeTestJob(result.jobs[1].body).destination == copy)
end)

test('tryb podglądów u źródła omija renderowanie i wysyła oryginały oraz aktualne metadane do workera', function()
    local row = exportRow('A.CR3', 5)
    row.path = nil
    row.photo[4] = 1
    local args = {
        exportRenditions = { row }, scope = 'source', ai = 'import', destinationType = 'chooseLater',
        files = { row.photo[1], source .. '\\B.CR3', source .. '\\C.CR3', source .. '\\A.xmp' },
        catalogPhotos = { row.photo, {source .. '\\B.CR3', 0, false, -1} },
        previewDirectory = '.previews-local-proba', quality = 73, stopOnReject = true,
    }
    local result = simulate(args)
    assert(result.settings.LR_export_destinationType ~= 'chooseLater', 'Przy źródle nie pytaj o cel kopii')
    assert(result.skipped == 1 and result.waited == 0 and result.renderCalls == 0)
    assert(#result.jobs == 1 and result.jobs[1].mode == 'source_folder')
    local body = result.jobs[1].body
    contains(body, '"quality":73')
    contains(body, '"preview_directory":".previews-local-proba"')
    contains(body, '"full_snapshot":true')
    contains(body, '"ai_source":"catalog_import"')
    contains(body, '"name":"B.CR3","rating":0,"selected":false,"flag":-1,"ai":true')
    contains(body, '"name":"C.CR3","rating":null,"selected":false,"flag":null,"ai":false')
    contains(body, '"name":"A.CR3","rating":5,"selected":true,"flag":1,"ai":true')
    assert(not body:find('"destination"', 1, true) and not body:find('"rendered_name"', 1, true))
    contains(viewText(result.summary), 'WebP: 3.')
    assert(not viewText(result.summary):find('Oryginały: 0 z', 1, true))

    row.photo[2], row.photo[4] = 2, 0
    args.ai, args.previewDirectory = 'flags', ''
    local renewed = simulate(args)
    contains(renewed.jobs[1].body, '"preview_directory":".previews-local"')
    contains(renewed.jobs[1].body, '"ai_source":"flags"')
    contains(renewed.jobs[1].body, '"name":"A.CR3","rating":2,"selected":true,"flag":0,"ai":false')
    contains(renewed.jobs[1].body, '"name":"C.CR3","rating":null,"selected":false,"flag":null,"ai":false')
    args.ai = 'keep'
    row.photo[4] = nil
    local withoutAI = simulate(args)
    contains(withoutAI.jobs[1].body, '"ai_source":"preserved"')
    contains(withoutAI.jobs[1].body, '"name":"A.CR3","rating":2,"selected":true,"flag":null,"ai":null')
    args.ai = 'flags'
    rejected(simulate(args), 'LR_EXPORT_FLAGS_UNKNOWN')
end)

test('sesja źródłowa zapamiętuje listę Adobe przed pominięciem renderowania', function()
    local row = exportRow('A.CR3', 5)
    local result = simulate { exportRenditions = { row }, scope = 'source', photos = { row.photo },
        files = { row.photo[1] }, catalogPhotos = { row.photo }, skipDialog = true, hideSkipped = true }
    assert(#result.jobs == 1 and result.skipped == 1 and result.renderCalls == 0 and result.waited == 0)
    assert(decodeTestJob(result.jobs[1].body).folder == source)
end)

test('wygasłe potwierdzenie i przeniesienie zaznaczonego oryginału nie uruchamiają zapisu', function()
    for _, problem in ipairs { 'moved', 'expired' } do
        local photo = { source .. '\\A.CR3', 5, false, 0 }
        local result = simulate { exportRenditions = {}, scope = 'source', photos = { photo },
            files = { photo[1] }, catalogPhotos = { photo }, exportDialogResult = 'ok',
            ticketAge = problem == 'expired' and 180 or nil, moveAfterApproval = problem == 'moved' }
        rejected(result, problem == 'expired' and 'LR_EXPORT_SOURCE_UNVERIFIED' or 'LR_SELECTION_CHANGED')
        assert(result.renderCalls == 0 and result.waited == 0)
    end
end)

test('pusta sesja kopiowania nie przechodzi na zaznaczenie z katalogu', function()
    local photo = exportRow('A.CR3', 5).photo
    for _, scope in ipairs { 'selected', 'folder_copy' } do
        local result = simulate { exportRenditions = {}, scope = scope, photos = { photo },
            files = { photo[1] }, catalogPhotos = { photo }, exportDialogResult = 'ok' }
        rejected(result, 'LR_EXPORT_NO_OUTPUT')
        assert(result.waited == 0)
    end
end)

test('niepełna sesja u źródła nie przechodzi na zaznaczenie z katalogu', function()
    local row = exportRow('A.CR3', 5)
    local other = exportRow('B.CR3', 2).photo
    for _, renditions in ipairs { {}, { row } } do
        local result = simulate { exportRenditions = renditions, unrepresentedPhoto = other,
            scope = 'source', photos = { row.photo }, files = { row.photo[1], other[1] },
            catalogPhotos = { row.photo, other }, exportDialogResult = 'ok' }
        rejected(result, 'LR_EXPORT_SOURCE_SELECTION_INCOMPLETE')
        assert(result.renderCalls == 0 and result.waited == 0)
    end
end)

test('pusta sesja u źródła po zamknięciu okna eksportuje folder aktywnego zdjęcia', function()
    local photo = { source .. '\\A.CR3', 5, false, 0 }
    local other = { source .. '\\B.CR3', 2, false, 0 }
    local result = simulate { exportRenditions = {}, scope = 'source', photos = { photo },
        files = { photo[1], other[1] }, catalogPhotos = { photo, other }, exportDialogResult = 'ok',
        copyExportSettings = true }
    contains(result.settings.pgContext, 'Zaznaczone w Lightroomie: 1')
    assert(result.settings.pgCatalog == '2', 'Brakuje statystyk odczytanych przed zamknięciem okna')
    assert(result.renderCalls == 0 and result.waited == 0)
    assert(#result.jobs == 1, 'Nie powstało zlecenie podglądów: ' .. (result.summary and viewText(result.summary) or ''))
    assert(result.jobs[1].mode == 'source_folder')
    local job = decodeTestJob(result.jobs[1].body)
    assert(job.folder == source and job.destination == nil and job.full_snapshot and #job.photos == 2)
    assert(job.photos[1].name == 'A.CR3' and job.photos[1].selected and job.photos[1].rating == 5)
    assert(job.photos[2].name == 'B.CR3' and not job.photos[2].selected)
    local event = assert(find(result.logs, function(row) return row.code == 'LR_EXPORT_SOURCE_RECOVERED' end),
        'Brakuje wpisu o odzyskaniu zakresu eksportu')
    assert(event.id == result.jobs[1].id)
    for key, value in pairs { renditionCount = 0, renditionRows = 0, sessionPhotoCount = 0,
        dialogSelectedCount = 1, activeSelectedCount = 1, snapshotMatched = 1, selectionRecovered = 1 } do
        assert(event.counts and event.counts[key] == value, 'Niepoprawny licznik diagnostyczny: ' .. key)
    end
end)

test('pusta sesja Adobe, 1 zaznaczone, 322 w katalogu, 486 RAW, 59 flag i 3 oceny', function()
    local files, catalog = {}, {}
    for i = 1, 486 do
        files[i] = source .. string.format('\\IMG_%04d.CR3', i)
        if i <= 322 then
            catalog[i] = { files[i], i <= 3 and 4 or 0, false, i <= 59 and 1 or 0 }
        end
    end
    local result = simulate { exportRenditions = {}, scope = 'source', photos = { catalog[90] },
        files = files, catalogPhotos = catalog, exportDialogResult = 'ok', copyExportSettings = true }
    assert(#result.jobs == 1 and result.renderCalls == 0 and result.waited == 0)
    local job = decodeTestJob(result.jobs[1].body)
    assert(job.folder == source and job.destination == nil and #job.photos == 486)
    local selected, ai, picked, rated = 0, 0, 0, 0
    for _, item in ipairs(job.photos) do
        if item.selected then
            assert(item.name == 'IMG_0090.CR3')
            selected = selected + 1
        end
        if item.ai == true then ai = ai + 1 end
        if item.flag == 1 then picked = picked + 1 end
        if type(item.rating) == 'number' and item.rating > 0 then rated = rated + 1 end
    end
    assert(selected == 1 and ai == 322 and picked == 59 and rated == 3)
    local counts = result.logs[#result.logs].counts
    assert(counts.sourceUnc == 1 and counts.targetUnc == 1 and counts.defaultPreviewFolder == 1)
end)

test('pusta sesja u źródła bez aktywnego zdjęcia pomija cały filmstrip', function()
    local photo = { source .. '\\A.CR3', 5, false, 0 }
    local other = { source .. '\\B.CR3', 2, false, 0 }
    local result = simulate { exportRenditions = {}, scope = 'source', photos = { photo },
        files = { photo[1], other[1] }, catalogPhotos = { photo, other }, exportDialogResult = 'ok',
        photosAfterDialog = {} }
    contains(result.settings.pgContext, 'Zaznaczone w Lightroomie: 1')
    rejected(result, 'LR_EXPORT_SOURCE_NO_ACTIVE')
    assert(result.renderCalls == 0 and result.waited == 0)
end)

test('pusta sesja u źródła odrzuca zmianę zaznaczenia po zamknięciu okna', function()
    local photo = { source .. '\\A.CR3', 5, false, 0 }
    local other = { source .. '\\B.CR3', 2, false, 0 }
    local foreign = { 'D:\\Inny folder\\C.CR3', 1, false, 0 }
    for _, selection in ipairs { { other }, { photo, foreign } } do
        local result = simulate { exportRenditions = {}, scope = 'source', photos = { photo },
            files = { photo[1], other[1] }, catalogPhotos = { photo, other }, exportDialogResult = 'ok',
            photosAfterDialog = selection }
        contains(result.settings.pgContext, 'Zaznaczone w Lightroomie: 1')
        rejected(result, 'LR_SELECTION_CHANGED')
        assert(result.renderCalls == 0 and result.waited == 0)
    end
end)

test('pusta sesja u źródła wymaga zatwierdzonego okna i zgodnego katalogu', function()
    local photo = { source .. '\\A.CR3', 5, false, 0 }
    for _, options in ipairs { { skipDialog = true }, { exportDialogResult = 'cancel' },
        { exportDialogResult = 'ok', otherExportCatalog = true } } do
        options.exportRenditions, options.scope = {}, 'source'
        options.photos, options.files, options.catalogPhotos = { photo }, { photo[1] }, { photo }
        local result = simulate(options)
        rejected(result, 'LR_EXPORT_SOURCE_UNVERIFIED')
        assert(result.renderCalls == 0 and result.waited == 0)
        local event = result.logs[#result.logs]
        assert(event.code == 'LR_EXPORT_SOURCE_UNVERIFIED' and event.counts and event.counts.exportFailed == 1,
            'Końcowy wpis musi oznaczać nieudany eksport')
    end
end)

test('weryfikacja pustej sesji u źródła pozwala na jedno zlecenie', function()
    local photo = { source .. '\\A.CR3', 5, false, 0 }
    local result = simulate { exportRenditions = {}, scope = 'source', photos = { photo },
        files = { photo[1] }, catalogPhotos = { photo }, exportDialogResult = 'ok', repeatExport = true }
    assert(#result.jobs == 1 and result.jobs[1].mode == 'source_folder')
    contains(viewText(result.summary), 'LR_EXPORT_SOURCE_UNVERIFIED')
    assert(result.renderCalls == 0 and result.waited == 0)
end)

test('aktywna lista filtrów wyklucza odzyskanie zakresu z pustej sesji u źródła', function()
    local photo = { source .. '\\A.CR3', 5, false, 0 }
    local result = simulate { exportRenditions = {}, scope = 'source', photos = { photo },
        files = { photo[1] }, catalogPhotos = { photo }, exportDialogResult = 'ok', exportFilters = { sample = 1 } }
    rejected(result, 'LR_EXPORT_SOURCE_FILTERED')
    assert(result.renderCalls == 0 and result.waited == 0)
end)

test('tryb źródłowy odrzuca błędne dane bez uruchamiania renderowania lub workera', function()
    local row = exportRow('A.CR3', 4)
    local args = { exportRenditions = { row }, scope = 'source', files = { row.photo[1] } }
    for _, name in ipairs { '..', '.previews-local-', '.previews-local--x', '.previews-local-A',
        '.previews-local-x/y', '.previews-local-' .. string.rep('a', 33) } do
        args.previewDirectory = name
        local result = simulate(args)
        rejected(result, 'LR_EXPORT_PREVIEW_DIRECTORY_INVALID')
        assert(result.renderCalls == 0 and result.skipped == 1)
    end
    args.previewDirectory = nil
    local second = exportRow('B.CR3', 2, 'D:\\Drugi')
    args.exportRenditions[2] = second
    rejected(simulate(args), 'LR_SELECTION_MIXED_FOLDERS')
    args.exportRenditions[2] = nil
    args.batchError = true
    rejected(simulate(args), 'LR_EXPORT_METADATA_UNAVAILABLE')
    args.batchError, args.noFolderApi, args.ai = false, true, 'import'
    rejected(simulate(args), 'LR_EXPORT_FOLDER_METADATA_FAILED')
    args.noFolderApi = false
    row.refuseSkip = true
    rejected(simulate(args), 'LR_EXPORT_SKIP_RENDER_FAILED')
end)

test('tryb źródłowy po błędzie kieruje do nowego eksportu i sprawdza folder wyniku', function()
    local row = exportRow('A.CR3', 4)
    local args = {
        exportRenditions = { row }, scope = 'source', photos = { row.photo },
        files = { row.photo[1] }, catalogPhotos = { row.photo },
        previewDirectory = '.previews-local-0_' .. string.rep('a', 30),
        failFirstExport = true, retryPreviews = true,
    }
    local retried = simulate(args)
    assert(retried.skipped == 1 and retried.renderCalls == 0 and #retried.jobs == 1)
    assert(retried.summary.otherVerb == nil)
    contains(viewText(retried.summary), 'Otwórz ponownie Eksport')
    args.failFirstExport, args.retryPreviews, args.wrongResult = false, false, true
    local invalid = simulate(args)
    contains(viewText(invalid.summary), 'LR_WORKER_RESULT_INVALID')
    assert(not invalid.opened[1])

    args.dialogOnly, args.finishTasks, args.wrongResult = true, true, false
    local dialog = simulate(args)
    local scope = find(dialog.sections[1], function(v) return v.kind == 'popup_menu' and v.value == 'previewScope' end)
    assert(find(scope.items, function(v) return v.value == 'source' end))
    local name = find(dialog.sections[1], function(v) return v.kind == 'edit_field' and v.value == 'previewDirectory' end)
    local protect = find(dialog.sections[1], function(v) return v.kind == 'checkbox' and v.value == 'stopOnReject' end)
    assert(name and dialog.settings[name.enabled])
    assert(protect and not dialog.settings[protect.enabled])
    contains(dialog.settings.pgPath, source .. '\\' .. args.previewDirectory)
    dialog.settings.previewDirectory = '..'
    dialog.observers.previewDirectory()
    contains(dialog.settings.LR_cantExportBecause, '.previews-local')
    dialog.settings.previewScope = 'selected'
    dialog.observers.previewScope()
    assert(not dialog.settings[name.enabled])
    assert(dialog.settings[protect.enabled] and dialog.settings.LR_cantExportBecause == nil)
    contains(dialog.settings.pgPath, destination .. '\\.previews-local')
end)

test('ponowne otwarcie eksportu zachowuje ustawienia źródła, a przełączenie na kopie dopuszcza wybór celu', function()
    local dialog = simulate { exportRenditions = {}, dialogOnly = true, lang = 'en', stopOnReject = true,
        scope = 'source', previewDirectory = '.previews-local-proof', destinationType = 'chooseLater',
        quality = 74 }
    local s, provider = dialog.settings, dialog.provider
    local scope = find(dialog.sections[1], function(v) return v.kind == 'popup_menu' and v.value == 'previewScope' end)
    assert(scope.items[1].title == 'At source, no copies')
    assert(scope.items[2].title == 'Entire folder + copies' and scope.items[2].value == 'folder_copy')
    assert(scope.items[3].title == 'Selected + copies')
    local ai = find(dialog.sections[1], function(v) return v.kind == 'popup_menu' and v.value == 'pgAI' end)
    assert(find(ai.items, function(item) return item.value == 'auto' end))
    assert(find(ai.items, function(item) return item.value == 'keep' end))
    contains(s.pgHint, 'Rating changes update the JSON only.')
    local polish = simulate { exportRenditions = {}, dialogOnly = true, useDefaultScope = true, lang = 'pl' }
    contains(polish.settings.pgHint, 'Zmiana ocen odświeża tylko JSON.')
    assertSourceDestination(s)
    provider.endDialog(s, 'ok')
    assertSourceDestination(s)
    provider.startDialog(s)
    assert(s.previewScope == 'source' and s.previewDirectory == '.previews-local-proof' and s.previewQuality == 74)
    assert(s.stopOnReject and s.pgAI == 'auto')
    assertSourceDestination(s)
    s.previewScope = 'folder_copy'
    dialog.observers.previewScope()
    provider.updateExportSettings(s)
    assert(s.LR_export_destinationType == 'chooseLater')
    assert(s.pgCopies and s.stopOnReject)
    provider.endDialog(s, 'cancel')
    assert(not next(dialog.observers))

    local loaded = simulate { exportRenditions = {}, dialogOnly = true, scope = 'source',
        previewDirectory = '.previews-local-proof', destinationPrefix = temp }
    loaded.settings.previewScope = 'folder_copy'
    loaded.observers.previewScope()
    assert(loaded.settings.LR_export_destinationType == 'chooseLater')
    assert(loaded.settings.LR_export_destinationPathPrefix ~= temp)
    loaded.provider.endDialog(loaded.settings, 'cancel')
end)

local function applyDialogSetting(dialog, key, value)
    dialog.settings[key] = value
    dialog.observers[key]()
end

test('planowanie u źródła wybiera rename, a oba tryby kopii zachowują skip', function()
    local dialog = simulate { exportRenditions = {}, dialogOnly = true, scope = 'source' }
    local settings, provider = dialog.settings, dialog.provider
    assert(settings.LR_collisionHandling == 'rename', 'startDialog ustawia obsługę kolizji dla źródła')
    settings.LR_collisionHandling = 'overwrite'
    provider.updateExportSettings(settings)
    assert(settings.LR_collisionHandling == 'rename', 'updateExportSettings ustawia obsługę kolizji dla źródła')
    for _, scope in ipairs { 'selected', 'folder_copy' } do
        applyDialogSetting(dialog, 'previewScope', scope)
        assert(settings.LR_collisionHandling == 'skip', 'Zmiana trybu na kopie przywraca skip')
        settings.LR_collisionHandling = 'overwrite'
        provider.updateExportSettings(settings)
        assert(settings.LR_collisionHandling == 'skip', 'Planowanie kopii zachowuje skip')
        applyDialogSetting(dialog, 'previewScope', 'source')
        assert(settings.LR_collisionHandling == 'rename', 'Powrót do źródła przywraca rename')
    end
end)

test('późne ustawienia lokalizacji z poprzedniego eksportu nie przywracają pytania ani Temp', function()
    local dialog = simulate { exportRenditions = {}, dialogOnly = true, useDefaultScope = true }
    for _, setting in ipairs {
        { 'LR_export_destinationType', 'chooseLater' },
        { 'LR_export_destinationPathPrefix', temp },
        { 'LR_export_useSubfolder', true },
        { 'LR_export_destinationPathSuffix', 'Stary folder' },
        { 'LR_export_destinationType', 'specificFolder' },
    } do
        applyDialogSetting(dialog, setting[1], setting[2])
        assertSourceDestination(dialog.settings)
    end
    dialog.provider.endDialog(dialog.settings, 'ok')
    assertSourceDestination(dialog.settings)
end)

test('późno wczytany stary preset bez osobnego celu wraca do źródła niezależnie od kolejności ustawień', function()
    for _, mode in ipairs { 'chooseLater', 'sourceFolder' } do
        for _, scopeFirst in ipairs { false, true } do
            local dialog = simulate { exportRenditions = {}, dialogOnly = true, useDefaultScope = true }
            if scopeFirst then applyDialogSetting(dialog, 'previewScope', 'folder') end
            applyDialogSetting(dialog, 'LR_export_destinationType', mode)
            if not scopeFirst then applyDialogSetting(dialog, 'previewScope', 'folder') end
            for _, action in ipairs(dialog.tasks) do action() end
            assert(dialog.settings.previewScope == 'source', 'Późno wczytany stary preset ma wrócić do źródła')
            assertSourceDestination(dialog.settings)
        end
    end
end)

test('stary prywatny preset całego folderu z konkretnym celem pozostaje trybem kopii', function()
    for _, scopeFirst in ipairs { false, true } do
        local dialog = simulate { exportRenditions = {}, dialogOnly = true, scope = 'source' }
        local custom = 'D:\\Docelowe kopie'
        if scopeFirst then applyDialogSetting(dialog, 'previewScope', 'folder') end
        applyDialogSetting(dialog, 'LR_export_destinationType', 'specificFolder')
        applyDialogSetting(dialog, 'LR_export_destinationPathPrefix', custom)
        if not scopeFirst then applyDialogSetting(dialog, 'previewScope', 'folder') end
        for _, action in ipairs(dialog.tasks) do action() end
        assert(dialog.settings.previewScope == 'folder_copy', 'Konkretna lokalizacja zachowuje tryb kopii')
        assert(dialog.settings.LR_export_destinationType == 'specificFolder')
        assert(dialog.settings.LR_export_destinationPathPrefix == custom)
    end
end)

test('późne wczytanie własnego presetu kopii zachowuje jego cel po przełączeniu trybu', function()
    local dialog = simulate {
        exportRenditions = {}, dialogOnly = true, useDefaultScope = true, destinationType = 'chooseLater',
    }
    local s = dialog.settings
    local custom = 'D:\\Moje eksporty'
    applyDialogSetting(dialog, 'LR_export_destinationPathPrefix', custom)
    applyDialogSetting(dialog, 'LR_export_destinationPathSuffix', 'Gotowe')
    applyDialogSetting(dialog, 'LR_export_useSubfolder', true)
    applyDialogSetting(dialog, 'LR_export_destinationType', 'specificFolder')
    assertSourceDestination(s)
    applyDialogSetting(dialog, 'previewScope', 'selected')
    dialog.provider.updateExportSettings(s)
    assert(s.LR_export_destinationType == 'specificFolder' and s.LR_export_destinationPathPrefix == custom)
    assert(s.LR_export_useSubfolder and s.LR_export_destinationPathSuffix == 'Gotowe')

    local manual = 'E:\\Inny cel'
    applyDialogSetting(dialog, 'LR_export_destinationPathPrefix', manual)
    applyDialogSetting(dialog, 'previewScope', 'source')
    assertSourceDestination(s)
    applyDialogSetting(dialog, 'previewScope', 'folder_copy')
    dialog.provider.endDialog(s, 'ok')
    assert(s.LR_export_destinationType == 'specificFolder' and s.LR_export_destinationPathPrefix == manual)
    assert(s.LR_export_useSubfolder and s.LR_export_destinationPathSuffix == 'Gotowe')
end)

test('obcy folder podglądów u źródła wskazuje alternatywną nazwę', function()
    local row = exportRow('A.CR3', 4)
    local result = simulate { exportRenditions = { row }, scope = 'source',
        files = { row.photo[1] }, catalogPhotos = { row.photo }, exitCode = 1,
        responses = { source_folder = 'ERROR\nLR_OUTPUT_FOREIGN\nFolder zajęty.\n\n\n' } }
    contains(viewText(result.summary), 'LR_OUTPUT_FOREIGN')
    contains(viewText(result.summary), '.previews-local-nowe')
end)

test('eksport przekazuje wybraną jakość i odrzuca złą jakość lub błędny folder wyniku', function()
    local rows = { exportRow('A.CR3', 4) }
    local result = simulate { exportRenditions = rows, quality = 73 }
    contains(result.jobs[1].body, '"quality":73,')
    contains(viewText(result.summary), 'Oryginały: 1 z 1')
    for _, quality in ipairs { 0, 101, 2.5, 'x' } do
        local bad = simulate { exportRenditions = rows, quality = quality }
        rejected(bad, 'LR_EXPORT_QUALITY_INVALID')
        assert(bad.renderCalls == 0)
    end
    local denied = exportRow('R.CR3', 5)
    denied.photo[4] = -1
    local protected = simulate { exportRenditions = { denied }, stopOnReject = true }
    rejected(protected, 'LR_EXPORT_REJECTED_SELECTED')
    assert(protected.renderCalls == 0)
    rejected(simulate { exportRenditions = rows, stopOnReject = true }, 'LR_EXPORT_FLAGS_UNKNOWN')
    denied.photo[4] = 0
    local accepted = simulate { exportRenditions = { denied }, stopOnReject = true }
    assert(#accepted.jobs == 1 and #accepted.logs >= 3)
    assert(accepted.logs[#accepted.logs].code == 'LR_JOB_DONE')
    assert(accepted.logs[#accepted.logs].id == accepted.jobs[1].id)
    local wrong = simulate { exportRenditions = rows, wrongResult = true }
    contains(viewText(wrong.summary), 'LR_WORKER_RESULT_INVALID')
end)

test('wtyczka wymusza trwały eksport oryginałów bez przemianowania i nadpisania plików', function()
    local result = simulate { exportRenditions = { exportRow('żuraw.CR3', 5) } }
    local provider, settings = result.provider, result.settings
    assert(provider.showSections[1] == 'exportLocation' and provider.showSections[2] == 'fileSettings')
    assert(#provider.showSections == 2 and not provider.canExportToTemporaryLocation and not provider.canExportVideo)
    assert(#provider.allowFileFormats == 1 and provider.allowFileFormats[1] == 'ORIGINAL')
    assert(settings.LR_format == 'ORIGINAL' and settings.LR_collisionHandling == 'skip')
    assert(settings.LR_renamingTokensOn == false and settings.LR_includeVideoFiles == false)
    assert(settings.LR_removeLocationMetadata == false and settings.LR_embeddedMetadataOption == 'all')
    assert(settings.LR_useWatermark == false and settings.LR_reimportExportedPhoto == false)
    assert(settings.LR_export_destinationPathPrefix == destination, 'SDK zachowuje wybrany folder')
    assert(settings.LR_export_destinationType == 'specificFolder')
    assert(#result.jobs == 1 and result.jobs[1].mode == 'export')
end)

test('worker eksportu otrzymuje dokładnie 707 ukończonych zdjęć spośród 990 plików źródłowych', function()
    local rows, files = {}, {}
    for index = 1, 990 do
        local name = ('Kadr-%04d.CR3'):format(index)
        files[index] = source .. '\\' .. name
        if index <= 707 then
            rows[index] = exportRow(name, index == 707 and 5 or nil, index == 1 and 'D:\\Drugi folder' or source)
        end
    end
    local result = simulate { exportRenditions = rows, files = files, lang = 'en' }
    assert(result.waited == 707 and result.metadataRows == 707 and result.batchCalls == 1)
    assert(result.listed == 0 and result.targetCalls == 0 and result.folderCalls == 0)
    assert(#result.jobs == 1 and #result.dialogs == 1 and result.exportCancelable == true)
    local body = result.jobs[1].body
    local _, submitted = body:gsub('"selected":true', '')
    assert(submitted == 707 and not body:find('Kadr-0708', 1, true))
    contains(body, '"version":1,"lang":"en","mode":"export"')
    contains(body, '"folder":"E:\\\\Katalog podglądów & !100%","destination":null,"quality":80')
    contains(body, '{"name":"Kadr-0001.CR3","rating":0,"selected":true}')
    contains(body, '{"name":"Kadr-0707.CR3","rating":5,"selected":true}')
    contains(viewText(result.summary), '707')
    contains(viewText(result.summary), 'WebP: 707.')
end)

test('eksport z błędem i pominięciem pokazuje liczby i nie zapisuje okrojonego zestawu', function()
    local success, skipped, failed = exportRow('A.CR3', 3), exportRow('B.CR3', 2), exportRow('C.CR3', 1)
    skipped.skipped = true
    failed.failed = true
    local result = simulate { exportRenditions = { success, skipped, failed } }
    assert(result.waited == 2)
    rejected(result, 'LR_EXPORT_RENDER_PARTIAL')
    local view = viewText(result.summary)
    contains(view, 'Oryginały: 1 z 3')
    contains(view, 'Pominięte: 1')
    contains(view, 'Błędy eksportu: 1')
    contains(view, 'Nie utworzono podglądów')
end)

test('wszystkie pliki pominięte nie uruchamiają wyszukiwania zastępczego', function()
    local row = exportRow('A.CR3')
    row.skipped = true
    local result = simulate { exportRenditions = { row } }
    rejected(result, 'LR_EXPORT_NO_OUTPUT')
    assert(result.waited == 0 and result.listed == 0 and result.targetCalls == 0)
end)

test('anulowana lub urwana sesja nigdy nie zapisuje przypadkowej części zaznaczenia', function()
    local rows = { exportRow('A.CR3'), exportRow('B.CR3') }
    local canceled = simulate { exportRenditions = rows, cancelAt = 1 }
    assert(canceled.waited == 1 and #canceled.jobs == 0 and #canceled.dialogs == 0)
    assert(canceled.progress == 1 and canceled.progressDone == 1 and #canceled.portions == 0)
    assert(canceled.logs[#canceled.logs].code == 'LR_EXPORT_CANCELED')
    rejected(simulate { exportRenditions = rows, truncateAt = 1 }, 'LR_EXPORT_RENDER_INTERRUPTED')
end)

test('niezgodność folderu, duplikaty i próba zapisu do źródła blokują export przed renderowaniem', function()
    local secondFolder = exportRow('B.CR3')
    secondFolder.path = 'E:\\Inny folder\\B.CR3'
    local sourceOutput = exportRow('B.CR3')
    sourceOutput.path = sourceOutput.photo[1]
    for _, sample in ipairs {
        { { exportRow('A.CR3'), secondFolder }, 'LR_EXPORT_MULTIPLE_FOLDERS' },
        { { exportRow('A.CR3'), exportRow('a.cr3', 4, 'E:\\Drugi') }, 'LR_EXPORT_DUPLICATE_OUTPUT' },
        { { sourceOutput }, 'LR_EXPORT_SOURCE_DESTINATION' },
        { { exportRow('Film.MP4') }, 'LR_EXPORT_UNSUPPORTED_FILE' },
    } do
        local result = simulate { exportRenditions = sample[1] }
        rejected(result, sample[2])
        assert(result.waited == 0, 'Wadliwy eksport wystartował pomimo błędu ustawień')
    end
end)

test('kolizja, zmiana nazwy lub brak już wyrenderowanego pliku blokują podglądy', function()
    local renamed = exportRow('B.CR3')
    renamed.actualPath = destination .. '\\B-2.CR3'
    local moved = exportRow('B.CR3')
    moved.actualPath = 'E:\\Inny folder\\B.CR3'
    local missing = exportRow('B.CR3')
    missing.missing = true
    for _, sample in ipairs {
        { renamed, 'LR_EXPORT_OUTPUT_CHANGED' },
        { moved, 'LR_EXPORT_OUTPUT_CHANGED' },
        { missing, 'LR_EXPORT_OUTPUT_MISSING' },
    } do
        rejected(simulate { exportRenditions = { exportRow('A.CR3'), sample[1] } }, sample[2])
    end
end)

test('obecny plik lub jego XMP blokuje rozpoczęcie eksportu', function()
    for _, name in ipairs { 'A.CR3', 'A.xmp' } do
        local result = simulate { exportRenditions = { exportRow('A.CR3') }, existingOutputs = { destination .. '\\' .. name } }
        rejected(result, 'LR_EXPORT_OUTPUT_EXISTS')
        assert(result.waited == 0)
    end
end)

test('wyjątek SDK przed renderowaniem pokazuje błąd z identyfikatorem i zamyka postęp', function()
    local id = '01234567-abcd-4567-89ab-000000000707'
    local result = simulate { exportRenditions = { exportRow('A.CR3') }, batchError = true, id = id }
    rejected(result, 'LR_EXPORT_UNEXPECTED')
    local view = viewText(result.summary)
    contains(view, id)
    assert(not view:find('prywatny-katalog', 1, true))
    assert(not view:find('nowy', 1, true), 'Wskazówka po renderowaniu pojawiła się przed renderowaniem')
    assert(result.renderCalls == 0 and result.progressDone == 1)
end)

test('folder zarządzany lub jego podfolder blokuje eksport przed renderowaniem', function()
    for _, folder in ipairs {
        destination .. '\\.previews-local',
        destination .. '/.HAYFOTO-PREVIEWS-LOCAL/webp/do-zapisu',
        destination .. '\\.kadrproof-previews\\do-zapisu',
        destination .. '\\.hayfoto-previews',
    } do
        local row = exportRow('A.CR3')
        row.path = folder .. '\\A.CR3'
        local result = simulate { exportRenditions = { row } }
        assert(result.renderCalls == 0, 'Rozpoczęto eksport wewnątrz gotowego zestawu')
        rejected(result, 'LR_OUTPUT_OVERLAP')
    end
end)

test('istniejący .previews-local blokuje eksport oryginałów do tego samego katalogu', function()
    local result = simulate {
        exportRenditions = { exportRow('A.CR3') },
        existingOutputDirectories = { destination .. '\\.PREVIEWS-LOCAL' },
    }
    assert(result.renderCalls == 0, 'Rozpoczęto eksport do katalogu z istniejącym zestawem')
    rejected(result, 'LR_EXPORT_PREVIEWS_EXISTS')
end)

test('obecny ACR lub XMP o wspólnej nazwie blokuje RAW i JPEG przed renderowaniem', function()
    for _, extension in ipairs { 'CR3', 'JPG', 'JPEG' } do
        for _, name in ipairs { 'a.ACR', 'a.XMP' } do
            local result = simulate {
                exportRenditions = { exportRow('A.' .. extension) },
                existingOutputs = { destination .. '\\' .. name },
            }
            assert(result.renderCalls == 0, 'Rozpoczęto eksport pomimo istniejącego ' .. name)
            rejected(result, 'LR_EXPORT_OUTPUT_EXISTS')
        end
    end
end)

test('ten sam rdzeń nazwy w różnych formatach blokuje eksport przed renderowaniem', function()
    local result = simulate { exportRenditions = { exportRow('A.CR3'), exportRow('a.JPG') } }
    assert(result.renderCalls == 0, 'Rozpoczęto eksport mimo wspólnej nazwy plików towarzyszących')
    rejected(result, 'LR_EXPORT_DUPLICATE_OUTPUT')
end)

test('wyjątek SDK po zapisaniu oryginału wskazuje nowy katalog do ponowienia', function()
    local result = simulate {
        exportRenditions = { exportRow('A.CR3'), exportRow('B.CR3') },
        renderIteratorError = 2,
    }
    rejected(result, 'LR_EXPORT_UNEXPECTED')
    local view = viewText(result.summary)
    contains(view, 'nowy')
    assert(not view:find('prywatny-katalog', 1, true))
    assert(result.waited == 1 and result.progressDone == 1)
end)

test('drugi równoległy eksport do tego samego folderu kończy się czytelnym błędem', function()
    local result = simulate { exportRenditions = { exportRow('A.CR3') }, reenterExport = true }
    assert(result.waited == 1 and #result.jobs == 1)
    contains(viewText(result.dialogs[1]), 'LR_EXPORT_DESTINATION_BUSY')
    assert(#result.dialogs == 2)
end)

test('dwa pliki RAW o wspólnej nazwie XMP nie trafiają do jednego eksportu', function()
    local result = simulate { exportRenditions = { exportRow('A.CR3'), exportRow('A.NEF') } }
    rejected(result, 'LR_EXPORT_DUPLICATE_OUTPUT')
    assert(result.waited == 0)
end)

test('zdjęcie bez rendycji w sesji blokuje zapis niepełnego zestawu', function()
    local result = simulate { exportRenditions = { exportRow('A.CR3') }, unrepresentedPhoto = exportRow('B.CR3').photo }
    rejected(result, 'LR_EXPORT_RENDER_INTERRUPTED')
    assert(result.waited == 0)
end)

test('nieprawidłowa ocena oraz folder tymczasowy blokują tryb pełnego eksportu', function()
    rejected(simulate { exportRenditions = { exportRow('A.CR3', 6) } }, 'LR_EXPORT_METADATA_UNAVAILABLE')
    rejected(simulate { exportRenditions = { exportRow('A.CR3') }, destinationType = 'tempFolder' },
        'LR_EXPORT_INVALID_DESTINATION')
end)

test('tryby kopii blokują Temp jako cel ustawiony lub wybrany później przed renderowaniem', function()
    for _, scope in ipairs { 'selected', 'folder_copy' } do
        local row = exportRow('A.CR3')
        local configured = simulate { exportRenditions = { row }, scope = scope, liveDestinationPrefix = temp }
        rejected(configured, 'LR_EXPORT_INVALID_DESTINATION')
        assert(configured.settings.previewScope == scope and configured.settings.LR_cantExportBecause)
        assert(configured.renderCalls == 0 and configured.waited == 0)

        row.path = temp .. '\\Podfolder\\A.CR3'
        local chosen = simulate { exportRenditions = { row }, scope = scope, destinationType = 'chooseLater' }
        rejected(chosen, 'LR_EXPORT_INVALID_DESTINATION')
        assert(chosen.renderCalls == 0 and chosen.waited == 0)
    end
end)

test('po zapisaniu RAW ponowienie dotyczy tylko WebP, ma nowe ID i czytelny opis', function()
    local result = simulate {
        exportRenditions = { exportRow('IMG_0001(kopia).cr3', 4) },
        failFirstExport = true, retryPreviews = true,
    }
    assert(result.dialogs[1].otherVerb == 'Ponów tylko WebP')
    assert(find(result.dialogs[1].contents, function(view)
        return view.kind == 'static_text' and view.height_in_lines == -1 and view.title:find('Oryginały: 1 z 1', 1, true)
    end), 'Opis po błędzie nadal jest ucięty')
    assert(result.waited == 1 and result.renderCalls == 1 and #result.jobs == 2)
    assert(result.jobs[1].id ~= result.jobs[2].id and result.jobs[1].body == result.jobs[2].body)
    assert(#result.bezels == 0 and #result.dialogs == 2 and result.progressDone == 2)
end)

test('zamknięcie błędu nie powtarza operacji, niepełny eksport nie proponuje ponowienia', function()
    local fail = simulate { exportRenditions = { exportRow('A.CR3') }, failFirstExport = true }
    assert(#fail.jobs == 1 and #fail.bezels == 0 and fail.summary.otherVerb == 'Ponów tylko WebP')
    local skipped = exportRow('B.CR3')
    skipped.skipped = true
    local partial = simulate { exportRenditions = { exportRow('A.CR3'), skipped }, retryPreviews = true }
    assert(not partial.summary.otherVerb and #partial.jobs == 0)
end)

test('błąd workera zachowuje jego identyfikator, opis i ścieżkę raportu', function()
    local result = simulate {
        exportRenditions = { exportRow('A.CR3', 2) },
        responses = { export = 'ERROR\nLR_EXPORT_TEST\nSprawdź raport.\n\n' .. reportFile .. '\n' },
        exitCode = 4,
    }
    assert(#result.jobs == 1)
    local view = viewText(result.summary)
    contains(view, 'LR_EXPORT_TEST')
    contains(view, result.jobs[1].id)
    contains(view, reportFile)
end)

print(string.format('%d testów zaliczonych w %s', passed, _VERSION))

if runInstalledWorker then
    source = installedFolder
    local pick = { source .. '\\KADR2.CR3', 0 }
    local star = { source .. '\\Łąka.CR3', 5 }
    local sample = simulate {
        native = true, pluginPath = installedPlugin,
        photos = { pick }, catalogPhotos = { pick, star },
        files = { pick[1], star[1], source .. '\\KADR3.CR3' },
    }
    assert(#sample.jobs == 1, 'Nie uruchomiono silnika')
    contains(viewText(sample.summary), 'Podglądy: 3. Utworzono: 3.')
    print('PASS: installed Lua plug-in to native Rust worker and back')
    local sampleName = 'Łąka (kopia).cr3'
    local export = simulate {
        native = true, pluginPath = installedPlugin, quality = 73,
        exportRenditions = { { photo = { source .. '\\' .. sampleName, 4 },
            path = installedExportFolder .. '\\' .. sampleName } },
    }
    assert(export.renderCalls == 1 and export.waited == 1 and #export.jobs == 1)
    assert(#export.bezels == 0 and #export.dialogs == 1, export.summary and viewText(export.summary))
    contains(viewText(export.summary), 'Jakość: 73. Sprawdzono: 1.')
    print('PASS: installed Export provider to native Rust worker and back')
    if runInstalledCheck then
        for _, lang in ipairs { 'pl', 'en' } do
            local check = simulate { check = true, nativeCheck = true, lang = lang,
                pluginPath = installedPlugin, ioOpenError = true }
            assert(#check.jobs == 1 and not check.jobs[1].body)
            assert(check.prefs.lastCheckStatus == 'CURRENT' or check.prefs.lastCheckStatus == 'LOCAL_NEWER')
            contains(viewText(check.summary), version)
            contains(viewText(check.summary), 'GitHub')
            print('PASS: GitHub via Lua ' .. lang .. ' ' .. check.prefs.lastCheckStatus)
        end
    end
end
