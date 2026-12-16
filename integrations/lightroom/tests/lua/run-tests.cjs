const assert = require('node:assert/strict')
const { existsSync, mkdirSync, readFileSync, readdirSync, unlinkSync, writeFileSync } = require('node:fs')
const { join, basename, dirname } = require('node:path')
const { execFileSync } = require('node:child_process')
const { Lua } = require('wasmoon-lua5.1')

const root = join(__dirname, '..', '..', '..', '..')
const installed = process.argv[2] === '--installed'
const plugin = installed ? join(process.cwd(), 'Modules', 'PreviewGenerator.lrplugin') : join(root, 'integrations', 'lightroom', 'PreviewGenerator.lrplugin')

async function main() {
  const lua = await Lua.create()
  const fs = lua.luaApi.module.FS

  try {
    lua.global.set('decodeTestJob', body => {
      const job = JSON.parse(body)
      // JavaScript arrays reach Lua with zero-based indices.
      return job.photos ? { ...job, photos: [null, ...job.photos] } : job
    })
    if (installed) {
      const cwd = process.cwd()
      assert.equal(dirname(cwd), join(root, 'work'))
      assert.match(basename(cwd), /^lr-setup-[a-z0-9_]+$/)
      assert.equal(process.env.TEMP, join(cwd, 'temp Żółć'))
      const folder = join(cwd, 'Oryginały & sesja')
      const exportFolder = join(cwd, 'Skrót presetu RAW')
      const reviewFolder = join(cwd, 'Review')
      mkdirSync(reviewFolder)
      const sample = readFileSync(join(root, 'tests', 'fixtures', 'gradient-landscape.jpg'))
      writeFileSync(join(reviewFolder, 'A.jpg'), sample, { flag: 'wx' })
      lua.global.set('installedReviewFolder', reviewFolder)
      lua.global.set('addReviewPhoto', () => writeFileSync(join(reviewFolder, 'B.jpg'), sample, { flag: 'wx' }))
      lua.global.set('installedExportFolder', exportFolder)
      lua.global.set('installedFolder', folder)
      lua.global.set('installedPlugin', plugin)
      if (process.env.PREVIEW_TEST_LIVE === '1') {
        lua.global.set('runInstalledCheck', (id, lang, version) => {
          assert.match(id, /^[a-f0-9-]{36}$/)
          assert.match(lang, /^(pl|en)$/)
          assert.match(version, /^\d+\.\d+\.\d+$/)
          const base = join(process.env.TEMP, 'preview-' + id)
          assert(!existsSync(base + '.json'))
          execFileSync(join(plugin, 'bin', 'PreviewGeneratorWorker.exe'), ['--check', id, lang, version],
            { windowsHide: true, timeout: 90000 })
          assert(!existsSync(base + '.json'))
          return readFileSync(base + '.result', 'utf8')
        })
      }
      lua.global.set('runInstalledWorker', (id, body) => {
        assert.match(id, /^[a-f0-9-]{36}$/)
        const job = JSON.parse(body)
        assert.ok(job.mode === 'generate' || job.mode === 'source_folder')
        if (job.mode === 'source_folder') assert.ok([exportFolder, reviewFolder].includes(job.folder))
        else assert.equal(job.folder, folder)
        assert.equal(job.destination, undefined)
        if (job.mode === 'source_folder') assert.equal(job.full_snapshot, true)
        const base = join(process.env.TEMP, 'preview-' + id)
        writeFileSync(base + '.json', body, { flag: 'wx' })
        execFileSync(join(plugin, 'bin', 'PreviewGeneratorWorker.exe'), ['--job', id], { windowsHide: true, timeout: 90000 })
        assert(!existsSync(base + '.json'))
        const reply = readFileSync(base + '.result', 'utf8')
        // Lua consumes the mirrored response in its own virtual filesystem.
        unlinkSync(base + '.result')
        return reply
      })
    }
    fs.mkdir('/PreviewGenerator.lrplugin')
    fs.mkdir('/PreviewGenerator.lrplugin/ExportPresets')
    const preset = 'Oryginały RAW + WebP.lrtemplate'
    lua.mountFile('/PreviewGenerator.lrplugin/ExportPresets/' + preset, readFileSync(join(plugin, 'ExportPresets', preset)))
    fs.mkdir('/test-output')
    for (const file of readdirSync(plugin).filter(file => file.endsWith('.lua') || file.endsWith('.txt'))) {
      lua.mountFile(`/PreviewGenerator.lrplugin/${file}`, readFileSync(join(plugin, file)))
    }
    lua.mountFile('/test.lua', readFileSync(join(__dirname, 'test.lua')))
    lua.doFileSync('/test.lua')
    lua.mountFile('/export-stats.lua', readFileSync(join(__dirname, 'export-stats.lua')))
    lua.doFileSync('/export-stats.lua')
    lua.mountFile('/diagnostics.lua', readFileSync(join(__dirname, 'diagnostics.lua')))
    lua.doFileSync('/diagnostics.lua')

    const bytes = fs.readFile('/test-output/generate.json')
    assert.equal(bytes[0], '{'.charCodeAt(0), 'Zlecenie ma zaczynać się od JSON bez BOM')
    const json = new TextDecoder('utf-8', { fatal: true }).decode(bytes)
    assert.deepEqual(JSON.parse(json), {
      version: 1, lang: 'pl', mode: 'generate', folder: '\\\\NAS\\Sesja & Żuraw', quality: 80,
      source_guard: 'check',
      photos: [
        { name: 'żuraw.CR3', rating: 5, selected: true },
        { name: 'A.jpg', rating: 0, selected: true },
        { name: 'w-katalogu.ARW', rating: 3, selected: false },
      ],
    })

    const manifest = join(plugin, 'TranslatedStrings_pl.txt')
    assert.ok(existsSync(manifest), 'Brakuje tłumaczenia menu PL')
    const polish = readFileSync(manifest, 'utf8')
    assert.match(polish, /Generuj podglądy/)
    assert.match(polish, /Sprawdź aktualizacje/)
    console.log('OK: rzeczywisty UTF-8 bez BOM, kontrakt JSON i słownik menu PL')
  } finally {
    lua.global.close()
  }
}

main().catch(error => {
  console.error(error.message)
  process.exitCode = 1
})
