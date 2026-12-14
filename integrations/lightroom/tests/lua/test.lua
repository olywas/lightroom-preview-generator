assert(_VERSION == 'Lua 5.1', 'Test wymaga Lua 5.1')

local plugin = '/PreviewGenerator.lrplugin/'
local manifestChunk = loadfile(plugin .. 'Info.lua')
assert(manifestChunk, 'Brakuje manifestu Preview Generator, więc nie da się uruchomić poleceń w Bibliotece')
function LOC(string) return string:match('=(.*)$') end
local manifest = manifestChunk()
assert(manifest.LrPluginName == 'Preview Generator', 'Unexpected plug-in name')
for _, command in ipairs(manifest.LrLibraryMenuItems) do
    assert(command.title:match('^Preview Generator '), command.title)
end
assert(manifest.LrSdkVersion >= 15 and manifest.LrSdkMinimumVersion <= 15)
assert(#manifest.LrLibraryMenuItems == 2, 'Biblioteka ma zawierać generowanie i sprawdzanie aktualizacji')

local source = '\\\\NAS\\Sesja & Żuraw'
local temp = 'C:\\Users\\Żółć\\Temp'
local defaultPluginPath = 'C:\\Program Files\\PreviewGenerator\\PreviewGenerator.lrplugin'
local destination = 'E:\\Katalog podglądów & !100%'
local output = source .. '\\.previews-local'
local selectionFile = output .. '\\lightroom-selection.json'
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

local function sandbox(path)
    assert(path:sub(1, #temp + 1) == temp .. '\\', 'Nieoczekiwany dostęp do pliku ' .. path)
    return '/test-output/' .. path:sub(#temp + 2)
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
    local selected = options.photos or photos
    local folderFiles = options.files or inFolder
    local prefs = options.prefs or {}
    local result = { jobs = {}, dialogs = {}, confirms = {}, opened = {}, prefs = prefs, batchCalls = 0,
        targetCalls = 0, listed = 0, progress = 0, progressDone = 0, portions = {}, captions = {}, tasks = {}, bezels = {} }
    local progressTask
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
        if options.batchError or (options.folderBatchError and selection ~= selected) then
            error('syntetyczny błąd SDK; D:\\prywatny-katalog')
        end
        local batch = {}
        for _, photo in ipairs(selection) do
            local raw = { path = photo[1], rating = photo[2], isVirtualCopy = photo[3] == true }
            batch[photo] = {}
            for _, key in ipairs(keys) do batch[photo][key] = raw[key] end
        end
        return batch
    end

    if not options.noFolderApi then
        function catalog:getFolderByPath(path)
            assert(path == source or path == temp, 'SDK powinno pobierać wyłącznie folder oryginałów')
            return { getPhotos = function(_, includeChildren)
                assert(includeChildren == false, 'Pobieranie zdjęć ma pominąć podfoldery')
                return options.catalogPhotos or catalogPhotos
            end }
        end
    end

    local function fileType(path)
        if path == exe then return not options.missingExe and 'file' end
        if path == output then return not options.legacy and 'directory' end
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
        for _, target in ipairs(options.open or {}) do
            local button = find(args.contents, function(view) return view.kind == 'push_button' and view.title == target end)
            assert(button, 'Brakuje przycisku ' .. target)
            button.action()
        end
        return 'ok'
    end

    local function runWorker(cmd)
        local id = cmd:match('^""[^"\n]+" %-%-job ([a-fA-F0-9%-]+)"$')
        assert(id and #id == 36, 'Polecenie Windows ma przekazywać wyłącznie UUID')
        assert(cmd == '""' .. exe .. '" --job ' .. id .. '"', 'Polecenie ma wskazywać worker z bieżącej wtyczki')
        local base = '/test-output/preview-' .. id
        local bytes = assert(read(base .. '.json'), 'Worker nie otrzymał zlecenia')
        local mode = bytes:match('"mode":"([^"]+)"')
        result.jobs[#result.jobs + 1] = { cmd = cmd, mode = mode, body = bytes, id = id, base = base }
        if options.launchFailure then
            if options.launchFailure == 'changed' then put(base .. '.json', 'cudza zawartość') end
            return 9009
        end
        assert(os.remove(base .. '.json'), 'To worker usuwa otrzymane zlecenie')
        if options.native then
            put(base .. '.result', runInstalledWorker(id, bytes))
            return 0
        end
        if options.executeError then return 13 end
        if options.progress then
            for _, value in ipairs(options.progress) do
                put(base .. '.progress', value)
                if progressTask then assert(coroutine.resume(progressTask)) end
            end
            assert(os.remove(base .. '.progress'), 'To worker usuwa plik postępu')
        end
        local response = options.responses and options.responses[mode]
        if response == nil then
            if mode == 'check' then
                response = 'UNCONFIGURED\nUPDATES_CHANNEL_UNCONFIGURED\nBrak kanału.\n\n\n'
            else
                response = 'OK\nLR_WORKER_OK\nNowe 4 · istniejące 0 · błędy 0\n' .. (options.legacy and legacy or output) .. '\n\n'
            end
        end
        if response then put(base .. '.result', response) end
        if options.failed then put(base .. '.failed', options.failed) end
        return options.exitCode or 0
    end

    local sdk = {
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
        LrTasks = {
            startAsyncTask = function(action, name)
                if name == 'Preview Generator progress' then progressTask = coroutine.create(action)
                else result.tasks[#result.tasks + 1] = action end
            end,
            sleep = function() coroutine.yield() end,
            pcall = pcall,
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
                assert(args.cannotCancel and args.functionContext, 'Przycisk nie może sugerować przerwania workera')
                result.progress = result.progress + 1
                return {
                    setIndeterminate = function() end,
                    setPortionComplete = function(_, done, total)
                        assert(result.progressDone == 0, 'Odczyt postępu nie działa po ukończeniu')
                        result.portions[#result.portions + 1] = { done, total }
                    end,
                    setCaption = function(_, value) result.captions[#result.captions + 1] = value end,
                    done = function() result.progressDone = result.progressDone + 1 end,
                }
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
            getStandardFilePath = function(which)
                assert(which == 'temp')
                return options.temp or temp
            end,
            child = function(base, child) return base .. '\\' .. child end,
            leafName = function(name) return name:match('([^/\\]+)$') end,
            parent = function(name) return name:match('^(.*)[/\\][^/\\]+$') end,
            extension = function(name) return name:match('%.([^/\\.]+)$') or '' end,
            isAbsolute = function(name) return name:match('^\\\\') or name:match('^%a:[/\\]') end,
        },
        LrStringUtils = { lower = function(value) return value:gsub('Ż', 'ż'):lower() end },
        LrFileUtils = {
            exists = fileType,
            readFile = function(path) return read(sandbox(path)) end,
            files = function(folder)
                result.listed = result.listed + 1
                assert(folder == source or folder == temp)
                local i = 0
                return function() i = i + 1; return folderFiles[i] end
            end,
            delete = function(path) return os.remove(sandbox(path)) end,
            move = function(from, to)
                if options.collision or options.writeError then
                    if options.collision then put(sandbox(to), 'cudza zawartość') end
                    return false
                end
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
        return nativeOpen(sandbox(path), mode)
    end
    local oldRequire = require
    local modules = {}
    function require(name)
        modules[name] = modules[name] or dofile(plugin .. name:gsub('%.lua$', '') .. '.lua')
        return modules[name]
    end
    dofile(plugin .. manifest.LrLibraryMenuItems[options.check and 2 or 1].file)
    if progressTask then
        assert(coroutine.resume(progressTask))
        assert(coroutine.status(progressTask) == 'dead', 'Po zakończeniu nie zostaje pętla odpytywania')
    end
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

test('prowadzi od zaznaczenia do folderu wyniku, zliczając również zdjęcia spoza katalogu', function()
    local result = simulate { open = { 'Otwórz folder' } }
    assert(result.batchCalls == 2 and result.listed == 1, 'Odczyt folderu i zaznaczenia ma być zbiorczy')
    contains(viewText(result.config), '4 oryginały')
    contains(viewText(result.config), '2 zaznaczone')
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
    contains(viewText(result.config), '4 oryginały · 2 zaznaczone · 1 z gwiazdkami')
end)

test('przy niedostępnym API folderu zachowuje tylko metadane jawnego zaznaczenia', function()
    for _, options in ipairs({ { noFolderApi = true }, { folderBatchError = true } }) do
        local result = simulate(options)
        contains(viewText(result.config), '4 oryginały · 2 zaznaczone · 1 z gwiazdkami')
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

test('brak pliku wykonywalnego i błąd zapisu są rozróżniane', function()
    rejected(simulate { missingExe = true }, 'LR_WORKER_MISSING')
    rejected(simulate { writeError = true }, 'LR_WORKER_WRITE_FAILED')
end)

test('błąd otwarcia pliku w katalogu TEMP z Unicode daje bezpieczną wskazówkę', function()
    local result = simulate { ioOpenError = true }
    rejected(result, 'LR_WORKER_TEMP_PATH_WRITE_FAILED')
    contains(viewText(result.summary), 'TEMP i TMP')
end)

test('konflikt publikacji nie nadpisuje ani nie usuwa cudzego pliku', function()
    local result = simulate { collision = true }
    rejected(result, 'LR_WORKER_TEMP_COLLISION')
    local base = string.format('/test-output/preview-01234567-abcd-4567-89ab-%012x', serial)
    assert(read(base .. '.json') == 'cudza zawartość' and not read(base .. '.tmp'))
end)

test('nieuruchomiony worker oddaje własne zlecenie do posprzątania, zachowuje cudze dane', function()
    local result = simulate { launchFailure = 'unchanged' }
    contains(viewText(result.summary), 'LR_WORKER_PROCESS_FAILED')
    assert(not read(result.jobs[1].base .. '.json'), 'Pozostało nieodebrane własne zlecenie')
    local collision = simulate { launchFailure = 'changed' }
    contains(viewText(collision.summary), 'LR_WORKER_PROCESS_FAILED')
    assert(read(collision.jobs[1].base .. '.json') == 'cudza zawartość')
end)

test('pokazuje liczbowy postęp i pomija błędne lub cofnięte wartości', function()
    local result = simulate { progress = { '0/3', '4/3', '1/3\n', '1/3', '0/3', 'oops', '3/3' } }
    assert(#result.portions == 3, 'Poprawne próbki postępu nie dotarły do SDK')
    assert(result.portions[1][1] == 0 and result.portions[1][2] == 3)
    assert(result.portions[2][1] == 1 and result.portions[2][2] == 3)
    assert(result.portions[3][1] == 3 and result.portions[3][2] == 3)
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

test('ręczne sprawdzenie działa bez katalogu i wysyła tylko metadane aktualizacji w EN', function()
    local result = simulate { check = true, lang = 'en-US', responses = { check = 'CURRENT\nUPDATES_CURRENT\nUp to date.\n\n\n' } }
    assert(result.jobs[1].body == '{"version":1,"lang":"en","mode":"check"}\n')
    contains(viewText(result.summary), 'Up to date.')
    assert(result.batchCalls == 0 and result.listed == 0)
end)

test('potwierdzenie aktualizacji przekazuje wyłącznie zidentyfikowane wydanie', function()
    local response = 'UPDATE\nUPDATES_AVAILABLE\nDostępna wersja 0.2.0. Usprawniono odczyt ocen.\n\n\n' .. hash .. '\n'
    local canceled = simulate { check = true, responses = { check = response } }
    assert(#canceled.jobs == 1 and #canceled.confirms == 1)
    contains(canceled.confirms[1].info, 'Usprawniono odczyt ocen.')
    local accepted = simulate { check = true, confirm = true, responses = { check = response } }
    assert(#accepted.jobs == 2 and accepted.jobs[2].mode == 'install')
    contains(accepted.jobs[2].body, '"release":"' .. hash .. '"')
    assert(not accepted.jobs[2].body:find('photos', 1, true))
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
end
