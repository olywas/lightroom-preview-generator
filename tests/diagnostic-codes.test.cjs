const assert = require('node:assert/strict')
const { spawnSync } = require('node:child_process')
const { mkdirSync, mkdtempSync, rmSync, writeFileSync } = require('node:fs')
const { tmpdir } = require('node:os')
const { dirname, join } = require('node:path')
const test = require('node:test')

const checker = join(__dirname, 'check-diagnostic-codes.cjs')

function fixture(t, rows, files) {
  const root = mkdtempSync(join(tmpdir(), 'preview-diagnostic-codes-'))
  t.after(() => rmSync(root, { force: true, recursive: true }))
  const document = ['| Kod | Znaczenie |', '| --- | --- |',
    ...rows.map(codes => '| ' + codes.map(code => '`' + code + '`').join(', ') + ' | Opis |'),
  ].join('\n')
  for (const [file, contents] of Object.entries({ 'docs/DIAGNOSTYKA.md': document, ...files })) {
    const path = join(root, file)
    mkdirSync(dirname(path), { recursive: true })
    writeFileSync(path, contents)
  }
  return spawnSync(process.execPath, [checker, root], { encoding: 'utf8' })
}

test('reports newly emitted, obsolete and duplicate codes', t => {
  const result = fixture(t, [['LR_JOB_DONE'], ['LR_JOB_DONE', 'LR_JOB_OBSOLETE']], {
    'integrations/lightroom/worker/src/lib.rs': 'const DONE: &str = "LR_JOB_DONE";\nconst NEW: &str = "LR_JOB_NEW";',
  })
  assert.equal(result.status, 1)
  assert.match(result.stderr, /Brak w wykazie: LR_JOB_NEW/)
  assert.match(result.stderr, /Brak w źródłach: LR_JOB_OBSOLETE/)
  assert.match(result.stderr, /Powtórzone w wykazie: LR_JOB_DONE/)
})

test('checks generated probe codes and ignores fixtures outside production', t => {
  const result = fixture(t, [['LR_JOB_DONE', 'LR_WORKER_PROBE_EXE_STARTED']], {
    'integrations/lightroom/worker/src/lib.rs': [
      'const DONE: &str = "LR_JOB_DONE";',
      '#[cfg(test)]',
      'mod tests {',
      '    const ONLY_IN_TEST: &str = "LR_JOB_TEST_ONLY";',
      '}',
      'const NEXT: &str = "LR_JOB_AFTER_TEST";',
    ].join('\n'),
    'integrations/lightroom/updates/Native/TestCli.cs': 'var code = "LR_UPDATE_TEST_ONLY";',
    'integrations/lightroom/tests/lua/test.lua': "return 'LR_WORKER_TEST_ONLY'",
    'integrations/lightroom/PreviewGenerator.lrplugin/PreviewGeneratorWorker.lua': [
      "report('LR_WORKER_PROBE_' .. name .. '_STARTED')",
      "report('LR_WORKER_PROBE_' .. name .. '_FAILED')",
      "probe(hooks, report, 'EXE', LrFileUtils.exists, exe)",
      "local suffixes = { 'json', 'result' }",
      'for index, suffix in ipairs(suffixes) do',
      "  probe(hooks, report, suffix:upper(), LrFileUtils.exists, base .. '.' .. suffix)",
      'end',
    ].join('\n'),
  })
  assert.equal(result.status, 1)
  assert.match(result.stderr, /LR_JOB_AFTER_TEST/)
  assert.match(result.stderr, /LR_WORKER_PROBE_EXE_FAILED/)
  assert.match(result.stderr, /LR_WORKER_PROBE_JSON_STARTED/)
  assert.match(result.stderr, /LR_WORKER_PROBE_RESULT_FAILED/)
  assert.doesNotMatch(result.stderr, /TEST_ONLY/)
})

test('accepts a complete grouped inventory', t => {
  const result = fixture(t, [['LR_EXPORT_STARTED', 'KADR_SOURCE_CHANGED'], ['CODEC_JPEG_INVALID']], {
    'integrations/lightroom/PreviewGenerator.lrplugin/PreviewGeneratorExport.lua': "report('LR_EXPORT_STARTED')",
    'integrations/kadrproof/src/engine.rs': 'format!("CODEC_JPEG_INVALID: bad input"); Err("KADR_SOURCE_CHANGED")',
  })
  assert.equal(result.status, 0, result.stderr)
  assert.match(result.stdout, /Liczba kodów i zdarzeń: 3\b/)
})
