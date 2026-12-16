"""Use a fresh scratch directory only. Never install to the real Adobe profile."""
from pathlib import Path
import tempfile
import json
import hashlib
import shutil
import sys
import os
import subprocess
import uuid

root = Path(__file__).resolve().parents[3]
package = Path(sys.argv[1]).resolve(strict=True)
assert package.is_file() and package.parent.is_relative_to(root)
fixture = Path(os.environ['PREVIEW_TEST_CR3']).resolve(strict=True)
assert fixture.suffix.lower() == '.cr3'
proofs = []


def checksum(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def run_setup(target, want_success=True, fresh=False):
    assert target.is_relative_to(test) and target.name == "PreviewGenerator.lrplugin"
    flag = " /FRESH" if fresh else ""
    cmd = f'"{package}" /S /ISOLATED{flag} /D={target}'
    result = subprocess.run(cmd, cwd=test, timeout=100, env=profile, creationflags=subprocess.CREATE_NO_WINDOW)
    assert (result.returncode == 0) == want_success, result.returncode


def job(**data):
    name = 'preview-' + str(uuid.uuid4())
    path = temp / (name + '.json')
    path.write_text(json.dumps({'version': 1, 'lang': 'pl', **data}, ensure_ascii=False), 'utf-8')
    result = subprocess.run([worker, '--job', name.removeprefix('preview-')], cwd=test, env=profile,
                            creationflags=subprocess.CREATE_NO_WINDOW, timeout=120)
    assert not path.exists()
    assert not path.with_suffix('.progress').exists()
    reply = path.with_suffix('.result').read_text('utf-8').split('\n')
    assert result.returncode == (1 if reply[0] == 'ERROR' else 0), reply
    completed = reply[:2] == ['OK', 'LR_JOB_DONE']
    assert len(reply) == (7 if completed or reply[0] in ('UPDATE', 'REVIEW') else 6) and reply[-1] == '', reply
    if completed:
        assert reply[5].startswith('COUNTS_V1 ') and len(reply[5].split()) == 11, reply
    print(data['mode'], *reply[:3])
    return reply, path


def selection_index(folder):
    indices = list(folder.glob('manifest-*.json'))
    assert len(indices) == 1 and {p for p in folder.iterdir()} == set(indices + list(folder.glob('*.webp')))
    index = json.loads(indices[0].read_bytes())
    assert index['lightroom']['version'] == 1
    assert index['lightroom']['files'].keys() == index['files'].keys()
    return index['lightroom']['files']


def record(name, score, chosen):
    return dict(name=name, rating=score, selected=chosen)


with tempfile.TemporaryDirectory(dir=root / 'work',prefix='lr-setup-') as scratch:
    test = Path(scratch)
    profile = dict(os.environ, TEMP=str(test), TMP=str(test), LOCALAPPDATA=str(test), APPDATA=str(test))
    assert not any('Adobe' in s for s in test.parts)
    target = test/'Modules'/'PreviewGenerator.lrplugin'
    occupied = test/'other'/'PreviewGenerator.lrplugin'
    occupied.mkdir(parents=True)
    (occupied/'keep.txt').write_text('KEEP')
    run_setup(occupied, False)
    assert (occupied/'keep.txt').read_text() == 'KEEP'
    # An old bundle can appear after the wizard inspected an empty destination.
    legacy = test/'arrived-late'/'HayFoto.lrplugin'
    legacy.mkdir(parents=True)
    (legacy/'keep.txt').write_text('KEEP')
    other = legacy.parent/'PreviewGenerator.lrplugin'
    run_setup(other, False, fresh=True)
    assert not other.exists() and (legacy/'keep.txt').read_text() == 'KEEP'
    run_setup(target, fresh=True)
    assert (target/'Info.lua').exists()
    assert (target/'ExportPresets'/'Oryginały RAW + WebP.lrtemplate').is_file()
    # Finalize the upgraded payload without running a second installation.
    upgraded = test/'from-legacy'/'PreviewGenerator.lrplugin'
    if os.getenv('PREVIEW_TEST_PAYLOAD'):
        shutil.copytree(os.environ['PREVIEW_TEST_PAYLOAD'], upgraded)
        preset = next((test/'Adobe'/'Lightroom'/'Export Presets').rglob('*.lrtemplate'))
        preset.unlink()
        def finish():
            cmd = f'"{package}" /S /ISOLATED /COMPLETE /D={upgraded}'
            return subprocess.run(cmd, cwd=test, timeout=100, env=profile, creationflags=subprocess.CREATE_NO_WINDOW).returncode
        before = {p:checksum(p) for p in upgraded.rglob('*') if p.is_file()}
        assert finish() == 0 and preset.is_file()
        assert {p:checksum(p) for p in upgraded.rglob('*') if p.is_file()} == before
        assert not list(upgraded.parent.glob('*.previous'))
        preset.write_bytes(b'custom preset')
        assert finish() == 15 and preset.read_bytes() == b'custom preset'
        preset.unlink()
        (upgraded/'Uninstall-PreviewGenerator.exe').write_bytes(b'foreign')
        assert finish() != 0 and not preset.exists()
        print('PASS: upgrade finalization, preset, conflict and foreign uninstaller')

    worker = target/'bin/PreviewGeneratorWorker.exe'
    assert worker.is_file()
    # Reinstall, preserving the previous bundle next to the active one.
    marker = target / 'keep_this.txt'
    marker.write_text('previous')
    run_setup(target)
    assert not marker.exists() and len(list(target.parent.glob('*.lrplugin'))) == 1
    assert any(p.read_text()=='previous' for p in target.parent.glob('*/keep_this.txt'))
    temp = test/'temp Żółć'
    temp.mkdir()
    profile.update(TEMP=str(temp), TMP=str(temp))
    config = target/'bin/updates/Release.json'
    bundled = config.read_bytes()
    # The public build must check and download even when scripts cannot run.
    profile['PSExecutionPolicyPreference'] = 'Restricted'
    if json.loads(bundled).get('deliveryMode') == 'download':
        assert (config.parent/'PreviewGeneratorUpdate.exe').is_file()
        assert not (config.parent/'Update.ps1').exists()
    if os.getenv('PREVIEW_TEST_LIVE') == '1':
        for lang in ('pl','en'):
            reply,_=job(mode='check', lang=lang)
            assert reply[0]=='CURRENT', reply
    if os.getenv('PREVIEW_TEST_DOWNLOAD') == '1':
        # Only simulate an old version in the isolated copy. The real updater
        # writes the verified EXE to its normal download directory on Windows.
        old = json.loads(bundled)
        assert old.get('deliveryMode') == 'download'
        old['installedVersion'] = '0.1.1'
        config.write_text(json.dumps(old), 'utf-8')
        mismatch,_ = job(mode='check')
        assert mismatch[:2] == ['ERROR','LR_UPDATE_VERSION_MISMATCH'], mismatch
        # The worker deliberately rejects a channel configured for a different version.
        # Test the older-client scenario at the native channel boundary instead.
        def native(*args):
            result = subprocess.run([config.parent/'PreviewGeneratorUpdate.exe', *args], cwd=test, env=profile,
                timeout=110, creationflags=subprocess.CREATE_NO_WINDOW, capture_output=True, check=True)
            return json.loads(result.stdout)
        update = native('-Mode', 'check', '-Lang', 'pl')
        assert update['status'] == 'UPDATE' and len(update['release']) == 64, update
        downloaded = native('-Mode', 'install', '-Lang', 'pl', '-Release', update['release'])
        assert downloaded['code'] == 'LR_UPDATE_DOWNLOADED' and downloaded['status'] == 'OK', downloaded
        path = Path(downloaded['output'])/package.name
        assert path.is_absolute() and checksum(path) == checksum(package)
        with open(str(path) + ':Zone.Identifier', encoding='ascii') as mark:
            assert 'ZoneId=3' in mark.read().splitlines()
        print('PASS: live signed update, matching EXE and Windows ZoneId=3')
    shutil.copyfile(root/'integrations/lightroom/updates/Client/Release.json',config)
    for lang in ('pl','en'):
        reply,_=job(mode='check', lang=lang)
        assert reply[0]=='UNCONFIGURED'
    config.write_bytes(bundled)
    sources=test/'Oryginały & sesja'
    sources.mkdir()
    names=['Łąka.CR3','KADR2.CR3','KADR3.CR3']
    for name in names:
        shutil.copyfile(fixture,sources/name)
    (sources/'Łąka.xmp').write_text('original')
    originals={p:checksum(p) for p in sources.iterdir()}
    batch=dict(folder=str(sources),quality=80,photos=[record(names[0],5,False),record(names[1],0,True)])
    single = test/'Skrót presetu RAW'
    single.mkdir()
    raw = single/'Łąka źródłowa.cr3'
    sidecar = raw.with_suffix('.xmp')
    shutil.copyfile(fixture, raw)
    sidecar.write_text('<xmp>preserve</xmp>', 'utf-8')
    untouched = {p: checksum(p) for p in (raw, sidecar)}
    test_script=root/'integrations/lightroom/tests/lua/run-tests.cjs'
    lua=subprocess.run(['node', test_script, '--installed'], cwd=test, env=profile,
                       capture_output=True, encoding='utf-8', creationflags=subprocess.CREATE_NO_WINDOW,
                       timeout=120)
    assert lua.returncode==0 and 'PASS: installed Lua' in lua.stdout, (lua.stdout[-500:],lua.stderr)
    print(lua.stdout.splitlines()[-5:])
    index = selection_index(single/'.previews-local')
    assert index == {raw.name: dict(rating=4, selected=True, flag=None, ai=None)}, index
    assert {p for p in single.iterdir() if p.is_file()} == set(untouched)
    assert all(checksum(p) == digest for p, digest in untouched.items())
    webp, = (single/'.previews-local').glob('*.webp')
    assert webp.read_bytes()[8:12] == b'WEBP'
    out=sources/'.previews-local'
    assert out.is_dir()
    def selection():
        return selection_index(out)
    files=selection()
    assert files[names[0]]==dict(selected=False,rating=5,flag=-1)
    assert files[names[1]]==dict(selected=True,rating=0,flag=1)
    assert files[names[2]]==dict(selected=False,rating=None)
    previews={p:(checksum(p),p.stat().st_mtime_ns) for p in out.glob('*.webp')}
    assert len(previews)==3
    batch.update(photos=[record(names[0],3,True)])
    assert job(mode='ratings',**batch)[0][0]=='OK'
    assert selection()[names[0]]==dict(selected=False,rating=3,flag=-1)
    assert selection()[names[1]]['selected']
    assert job(mode='replace',**batch)[0][0]=='OK'
    assert selection()[names[0]]['selected'] and not selection()[names[1]]['selected']
    reply,_=job(mode='generate',**batch)
    assert reply[0]=='OK' and Path(reply[3]).samefile(out)
    for p,stamp in previews.items():
        assert (checksum(p),p.stat().st_mtime_ns)==stamp
    bad=sources/'Błąd.CR3'
    bad.write_bytes(b'broken sample')
    reply,req=job(mode='generate',**batch)
    assert reply[1]=='LR_JOB_INCOMPLETE' and Path(reply[4]).is_file()
    assert req.with_suffix('.failed').read_text('utf-8').strip()==bad.name
    assert len(selection()) == 3
    shutil.copyfile(fixture,bad)
    assert job(mode='generate',**batch)[0][0]=='OK'
    assert len(selection())==4
    for p,stamp in previews.items():
        assert (checksum(p),p.stat().st_mtime_ns)==stamp
    assert all(checksum(p)==sha for p,sha in originals.items())
    print('PASS: setup, reinstall, unowned destination, updates PL+EN, UTF-8 CR3, XMP, selection, ratings, retry')
    # A selection of 707 photos still creates a full index and WebP for all 990 originals.
    full_folder = test/'707 zaznaczonych z 990 oryginałów'
    full_folder.mkdir()
    items = [record(f'image-{i:04}.jpg', i % 6 if i < 707 else None, i < 707) for i in range(990)]
    for i in range(990):
        shutil.copyfile(root/'tests/fixtures/gradient-landscape.jpg', full_folder/f'image-{i:04}.jpg')
    originals_before = {p.name: (checksum(p), p.stat().st_mtime_ns) for p in full_folder.iterdir()}
    result,_ = job(mode='source_folder', folder=str(full_folder), quality=80, photos=items,
                   full_snapshot=True, preview_directory='.previews-local')
    assert result[0] == 'OK'
    assert result[5] == 'COUNTS_V1 990 990 0 80 990 - 589 - - 401', result
    previews = full_folder/'.previews-local'
    assert Path(result[3]).samefile(previews)
    saved = selection_index(previews)
    assert len(list(previews.glob('*.webp'))) == 990
    assert saved == {item['name']:dict(rating=item['rating'], selected=item['selected'],
                                       flag=None, ai=None) for item in items}
    paths = json.loads(next(previews.glob('manifest-*.json')).read_bytes())['files']
    for name, row in paths.items():
        number = Path(name).stem.split('-')[-1]
        assert row['preview'].endswith(f'-1600-80-{number}.webp')
        assert (previews/row['preview']).is_file()
    assert {p.name: (checksum(p), p.stat().st_mtime_ns) for p in full_folder.iterdir() if p.is_file()} == originals_before
    print('PASS: all 990 originals have WebP, complete index, 707 selected, no copied originals')
    if len(sys.argv)>2:
        # Optional small synthetic source in a writable, isolated SMB fixture directory.
        network=Path(sys.argv[2])
        assert str(network).startswith('\\\\') and 'testerraw' in network.parts
        candidates=list(network.glob('*.CR3'))
        assert 1<=len(candidates)<=5
        with tempfile.TemporaryDirectory(dir=network, prefix='lr-test-') as scratch_network:
            smb_source = Path(scratch_network)
            for candidate in candidates:
                shutil.copyfile(candidate, smb_source/candidate.name)
            output = smb_source/'.previews-local'
            originals = {p.name: (p.stat().st_mtime_ns, checksum(p)) for p in smb_source.iterdir()}
            args = dict(lang='en', folder=str(smb_source), quality=80,
                        photos=[record(candidates[0].name, 5, True)])
            reply,_ = job(mode='generate', **args)
            assert reply[0] == 'OK' and Path(reply[3]).samefile(output)
            images = {p.name: (p.stat().st_mtime_ns, checksum(p)) for p in output.glob('*.webp')}
            args['photos'] = [record(candidates[0].name, 1, True)]
            assert job(mode='ratings', **args)[0][0] == 'OK'
            assert selection_index(output)[candidates[0].name]['rating'] == 1
            assert images == {p.name: (p.stat().st_mtime_ns, checksum(p)) for p in output.glob('*.webp')}
            assert originals == {p.name: (p.stat().st_mtime_ns, checksum(p))
                                 for p in smb_source.iterdir() if p.is_file()}
        print('PASS: WebP at SMB source and JSON-only rating refresh, originals unchanged')
