const { existsSync, readdirSync, readFileSync } = require('node:fs')
const { extname, join, relative, resolve } = require('node:path')

const root = resolve(process.argv[2] || join(__dirname, '..'))
const sourceDirectories = [
  'integrations/kadrproof/src',
  'integrations/lightroom/PreviewGenerator.lrplugin',
  'integrations/lightroom/installer',
  'integrations/lightroom/worker/src',
  'integrations/lightroom/updates/Client',
  'integrations/lightroom/updates/Native',
  'integrations/lightroom/updates/Publisher',
]
const sourceExtensions = new Set(['.cs', '.lua', '.nsi', '.nsh', '.ps1', '.psm1', '.rs'])
const codePattern = /(?<![A-Z_0-9])(?:LR|KADR|CODEC)_[A-Z][A-Z_0-9]*\b/g

function* sourceFiles(directory) {
  for (const entry of readdirSync(directory, { withFileTypes: true })) {
    const path = join(directory, entry.name)
    if (entry.isDirectory() && entry.name !== 'tests') yield* sourceFiles(path)
    if (entry.isFile() && sourceExtensions.has(extname(entry.name)) &&
        !/^(?:test[_.-]|Test[A-Z])|(?:^|_)tests\.rs$/i.test(entry.name)) {
      yield path
    }
  }
}

function probeCodes(source) {
  // The Lua worker constructs this family from the names passed to probe().
  const stages = [...source.matchAll(/['"]LR_WORKER_PROBE_['"]\s*\.\.\s*name\s*\.\.\s*['"]_([A-Z_]+)['"]/g)]
    .map(match => match[1])
  const operations = [...source.matchAll(/\bprobe\(hooks,\s*report,\s*['"]([A-Z_]+)['"]/g)]
    .map(match => match[1])
  if (/\bprobe\(hooks,\s*report,\s*suffix:upper\(\)/.test(source)) {
    const table = source.match(/\bfor\s+\w+,\s*suffix\s+in\s+ipairs\(\s*(\w+)\s*\)/)?.[1]
    const suffixes = table && source.match(new RegExp(`\\blocal\\s+${table}\\s*=\\s*\\{([^}]+)\\}`))
    if (!suffixes) throw new Error('Zaktualizuj odczyt nazw dynamicznych kontroli workera.')
    operations.push(...[...suffixes[1].matchAll(/['"]([a-z]+)['"]/g)].map(match => match[1].toUpperCase()))
  }
  if (!stages.length || !operations.length) throw new Error('Zaktualizuj odczyt dynamicznych kodów LR_WORKER_PROBE.')
  return operations.flatMap(operation => stages.map(stage => `LR_WORKER_PROBE_${operation}_${stage}`))
}

function inventory() {
  const codes = new Map()
  for (const dir of sourceDirectories) {
    const directory = join(root, dir)
    if (!existsSync(directory)) continue
    for (const file of sourceFiles(directory)) {
      let source = readFileSync(file, 'utf8')
      if (extname(file) === '.rs') {
        // Inline Rust test modules open and close on a top-level line.
        source = source.replace(/^#\[cfg\(test\)\]\r?\nmod \w+ \{[\s\S]*?^\}/gm, '')
      }
      const observed = (source.match(codePattern) || []).filter(code => !code.endsWith('_'))
      if (file.endsWith('PreviewGeneratorWorker.lua') && source.includes('LR_WORKER_PROBE_')) {
        observed.push(...probeCodes(source))
      }
      for (const code of observed) {
        if (!codes.has(code)) codes.set(code, relative(root, file).replaceAll('\\', '/'))
      }
    }
  }
  return codes
}

const sourceCodes = inventory()
const documented = new Set()
const duplicates = new Set()
const document = readFileSync(join(root, 'docs/DIAGNOSTYKA.md'), 'utf8')
for (const row of document.matchAll(/^\|([^|]+)\|/gm)) {
  for (const code of row[1].match(codePattern) || []) {
    if (documented.has(code)) duplicates.add(code)
    documented.add(code)
  }
}

const missing = [...sourceCodes.keys()].filter(code => !documented.has(code)).sort()
const obsolete = [...documented].filter(code => !sourceCodes.has(code)).sort()
if (missing.length || obsolete.length || duplicates.size || !sourceCodes.size) {
  for (const code of missing) console.error(`Brak w wykazie: ${code} (${sourceCodes.get(code)})`)
  for (const code of obsolete) console.error(`Brak w źródłach: ${code}`)
  for (const code of [...duplicates].sort()) console.error(`Powtórzone w wykazie: ${code}`)
  if (!sourceCodes.size) console.error('Nie znaleziono kodów w źródłach.')
  process.exitCode = 1
} else {
  console.log(`Wykaz jest zgodny ze źródłami. Liczba kodów i zdarzeń: ${sourceCodes.size}.`)
}
