#[test]
fn frame_numbers_do_not_include_raw_extensions_or_folder_numbers() {
    assert_eq!(frame_number("IMG_0037.CR3"), Some("0037"));
    assert_eq!(frame_number("Łódź 2026/HAY_0152 (1).CR3"), Some("0152"));
    assert_eq!(frame_number("A-1.NEF"), Some("1"));
    assert_eq!(frame_number("2026/Portret.CR3"), None);
    assert_eq!(frame_number("IMG_123456789012345.jpg"), None);
}

use super::*;
use std::fs;
use std::sync::{Condvar, Mutex, atomic::AtomicUsize, mpsc};
use std::thread;
use std::time::Duration;

const JPEG: &[u8] = include_bytes!("../../../tests/fixtures/gradient-landscape.jpg");
const DIFFERENT_JPEG: &[u8] = include_bytes!("../../../tests/fixtures/gradient-portrait.jpg");

#[test]
fn gallery_verification_rejects_undecodable_webp_even_with_matching_hash() {
    let folder = TestFolder::new();
    let path = folder.0.join("preview.webp");
    let accepts = |bytes: &[u8]| {
        fs::write(&path, bytes).unwrap();
        let file = File::open(&path).unwrap();
        read_verified_file(&file, bytes.len() as u64, &digest(bytes))
            .unwrap()
            .is_some()
    };
    let pixels = vec![100; 1600 * 3];
    let valid = webp::Encoder::from_rgb(&pixels, 1600, 1).encode(80.0);
    assert!(accepts(&valid));
    assert!(!accepts(b"RIFF\x04\x00\x00\x00WEBP"));
    let damaged = &valid[..valid.len() / 2];
    assert!(!accepts(damaged));
    let too_wide = webp::Encoder::from_rgb(&[0; 1601 * 3], 1601, 1).encode(80.0);
    assert!(!accepts(&too_wide));
    let mut oversized = valid.to_vec();
    oversized.resize(6 * 1024 * 1024 + 1, 0);
    assert!(!accepts(&oversized));
}

struct TestFolder(PathBuf);

impl TestFolder {
    fn new() -> Self {
        let work = Path::new(env!("CARGO_MANIFEST_DIR"))
            .ancestors()
            .nth(2)
            .unwrap()
            .join("work");
        fs::create_dir_all(&work).unwrap();
        let folder = work.join(format!("kadrproof-engine-test-{}", incident_id()));
        fs::create_dir(&folder).unwrap();
        Self(folder)
    }

    fn jpeg(&self, name: &str) -> PathBuf {
        let path = self.0.join(name);
        fs::write(&path, JPEG).unwrap();
        path
    }

    fn run(&self, quality: u8) -> Summary {
        run(&self.0, quality, &AtomicBool::new(false), |_| {}).unwrap()
    }
}

impl Drop for TestFolder {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn webps(folder: &Path) -> Vec<PathBuf> {
    fs::read_dir(folder)
        .unwrap()
        .map(|entry| entry.unwrap().path())
        .filter(|path| path.extension().is_some_and(|ext| ext == "webp"))
        .collect()
}

fn synthetic_jpeg(rgb: [u8; 3]) -> Vec<u8> {
    let pixels = image::RgbImage::from_pixel(32, 24, image::Rgb(rgb));
    let mut bytes = Vec::new();
    image::codecs::jpeg::JpegEncoder::new_with_quality(&mut bytes, 90)
        .encode(pixels.as_raw(), 32, 24, image::ExtendedColorType::Rgb8)
        .unwrap();
    bytes
}

#[test]
fn local_layout_places_webp_alongside_manifest_and_leaves_other_folders_untouched() {
    let folder = TestFolder::new();
    let source = folder.0.join("01.jpg");
    let jpeg = synthetic_jpeg([122, 161, 130]);
    fs::write(&source, &jpeg).unwrap();
    for name in [".hayfoto-previews-wordpress", ".kadrproof-previews"] {
        let other = folder.0.join(name);
        fs::create_dir(&other).unwrap();
        fs::write(other.join("other.webp"), b"already there").unwrap();
    }

    let summary = folder.run(76);
    let output = storage::absolute(&folder.0)
        .unwrap()
        .join(".previews-local");
    assert_eq!(summary.output_dir, output);
    assert_eq!(summary.available_output, Some((76, output.clone())));
    assert!(!output.join("webp").exists());
    let manifest: serde_json::Value = serde_json::from_slice(
        &fs::read(output.join("manifest-00000000000000000001.json")).unwrap(),
    )
    .unwrap();
    assert_eq!(manifest["schema"], "kadrproof-manifest");
    assert_eq!(manifest["version"], 3);
    assert_eq!(manifest["quality"], 76);
    let file = manifest["files"]["01.jpg"]["preview"].as_str().unwrap();
    assert_eq!(webps(&output), [output.join(file)]);
    assert_eq!(folder.run(80).skipped, 1);
    assert_eq!(fs::read(source).unwrap(), jpeg);
    for name in [".hayfoto-previews-wordpress", ".kadrproof-previews"] {
        let other = folder.0.join(name);
        assert_eq!(
            fs::read(other.join("other.webp")).unwrap(),
            b"already there"
        );
        assert_eq!(fs::read_dir(other).unwrap().count(), 1);
    }
}

#[test]
fn local_layout_resumes_the_existing_kadrproof_checkpoint_in_place() {
    let folder = TestFolder::new();
    let first = folder.0.join("01.jpg");
    let second = folder.0.join("02.jpg");
    fs::write(&first, synthetic_jpeg([122, 161, 130])).unwrap();
    fs::write(&second, synthetic_jpeg([10, 114, 199])).unwrap();
    let root = Directory::make(&folder.0.join(".kadrproof-previews")).unwrap();
    let lock = session_lock(&root).unwrap();
    publish_json(
        &root,
        "session.json",
        &Session {
            schema: "kadrproof-session".into(),
            version: 1,
            initial_quality: 72,
        },
    )
    .unwrap();
    let output = Directory::make(&root.path.join("webp")).unwrap();
    let state_parent = Directory::make(&output.path.join(".state")).unwrap();
    let state = Directory::make(&state_parent.path.join("q072")).unwrap();
    let (preview, created) =
        prepare_preview(&first, 72, &output, Some(&BTreeMap::new()), None, None)
            .unwrap()
            .finish(&output, Some(&state), None, None)
            .unwrap();
    assert!(created);
    let first_webp = output.path.join(&preview.preview);
    let first_bytes = fs::read(&first_webp).unwrap();
    drop(lock);
    assert_eq!(
        session_output(&folder.0, 80).unwrap(),
        (72, Some(output.path.clone()))
    );

    let summary = folder.run(80);
    assert_eq!(
        (summary.quality, summary.generated, summary.skipped),
        (72, 1, 1)
    );
    assert_eq!(summary.output_dir, output.path);
    assert_eq!(summary.available_output, Some((72, output.path.clone())));
    assert_eq!(webps(&output.path).len(), 2);
    assert_eq!(fs::read(first_webp).unwrap(), first_bytes);
    assert!(
        root.path
            .join("manifest-00000000000000000001.json")
            .is_file()
    );
    assert_eq!(folder.run(84).skipped, 2);
    assert!(!folder.0.join(".previews-local").exists());
}

#[test]
fn checkpoints_survive_pause_and_resume_without_changing_originals() {
    let folder = TestFolder::new();
    let first = folder.jpeg("A żółć.JPEG");
    let second = folder.jpeg("B.jpg");
    let before = fs::metadata(&first).unwrap().modified().unwrap();
    let cancel = AtomicBool::new(false);
    let stopped = run(&folder.0, 80, &cancel, |progress| {
        if progress.generated == 1 {
            cancel.store(true, Ordering::Relaxed);
        }
    })
    .unwrap();
    assert_eq!(
        (stopped.generated, stopped.cancelled, stopped.quality),
        (1, true, 80)
    );
    assert_eq!(
        session_output(&folder.0, 72).unwrap(),
        (80, Some(stopped.output_dir.clone()))
    );
    assert_eq!(stopped.available_output, Some((80, stopped.output_dir)));
    let completed = folder.run(72);
    assert_eq!(
        (
            completed.total,
            completed.generated,
            completed.skipped,
            completed.failed
        ),
        (2, 1, 1, 0)
    );
    assert_eq!(completed.quality, 80);
    assert_eq!(webps(&completed.output_dir).len(), 2);
    assert_eq!(fs::read(&first).unwrap(), JPEG);
    assert_eq!(fs::read(&second).unwrap(), JPEG);
    assert_eq!(fs::metadata(&first).unwrap().modified().unwrap(), before);
}

#[test]
fn session_output_waits_for_a_published_preview() {
    let folder = TestFolder::new();
    let source = folder.0.join("01.jpg");
    fs::write(&source, synthetic_jpeg([122, 161, 130])).unwrap();
    let stop = AtomicBool::new(false);
    let interrupted = run(&folder.0, 86, &stop, |_| {
        stop.store(true, Ordering::Relaxed)
    })
    .unwrap();
    assert_eq!((interrupted.generated, interrupted.cancelled), (0, true));
    assert!(interrupted.output_dir.is_dir());
    assert_eq!(interrupted.available_output, None);
    assert_eq!(session_output(&folder.0, 72).unwrap(), (86, None));

    fs::write(&source, []).unwrap();
    let failed = folder.run(76);
    assert_eq!((failed.failed, failed.generated), (1, 0));
    assert_eq!(failed.available_output, None);
    assert_eq!(session_output(&folder.0, 72).unwrap(), (86, None));
}

#[test]
fn empty_scan_keeps_the_existing_quality_without_creating_output() {
    let folder = TestFolder::new();
    let empty = folder.run(72);
    assert_eq!((empty.total, empty.quality), (0, 72));
    assert_eq!(empty.available_output, None);
    assert!(!folder.0.join(OUTPUT_DIRECTORY).exists());
    let source = folder.0.join("01.jpg");
    fs::write(&source, synthetic_jpeg([122, 161, 130])).unwrap();
    let previous = folder.run(86);
    fs::remove_file(source).unwrap();
    fs::rename(
        previous.output_dir.join(".state"),
        folder.0.join("state-backup"),
    )
    .unwrap();
    let scanned = folder.run(72);
    assert_eq!((scanned.total, scanned.quality), (0, 86));
    assert_eq!(scanned.output_dir, previous.output_dir);
    assert_eq!(
        scanned.available_output,
        Some((86, previous.output_dir.clone()))
    );
    assert_eq!(webps(&scanned.output_dir).len(), 1);
}

#[test]
fn automatic_sample_skips_a_corrupt_first_photo() {
    let folder = TestFolder::new();
    let damaged = folder.0.join("01.jpg");
    fs::write(&damaged, b"not an image").unwrap();
    let expected = folder.0.join("02.jpg");
    fs::write(&expected, synthetic_jpeg([122, 161, 130])).unwrap();
    let stop = AtomicBool::new(false);
    let (selected, bytes) = sample_from_folder(&folder.0, 80, None, &stop).unwrap();
    assert_eq!(selected, expected);
    assert_eq!(bytes, sample_selected(&expected, 80).unwrap());
    assert!(
        sample_selected(&damaged, 80)
            .unwrap_err()
            .contains("CODEC_JPEG_INVALID")
    );
    let other = folder.0.join("00.jpg");
    fs::write(&other, synthetic_jpeg([61, 110, 233])).unwrap();
    let (selected, _) = sample_from_folder(&folder.0, 76, Some(&expected), &stop).unwrap();
    assert_eq!(selected, expected);
    fs::write(&expected, b"also invalid").unwrap();
    let (selected, _) = sample_from_folder(&folder.0, 76, Some(&expected), &stop).unwrap();
    assert_eq!(selected, other);

    stop.store(true, Ordering::Relaxed);
    assert!(
        sample_from_folder(&folder.0, 76, None, &stop)
            .unwrap_err()
            .contains("KADR_SAMPLE_CANCELLED")
    );
}

#[test]
fn corrupted_previews_and_changed_sources_get_new_files() {
    let folder = TestFolder::new();
    let source = folder.jpeg("fotografia.jpg");
    let result = folder.run(80);
    let original_preview = webps(&result.output_dir).pop().unwrap();
    let unrelated = result.output_dir.join("cudzy.webp");
    fs::write(&unrelated, b"obcy podglad").unwrap();
    fs::write(&original_preview, b"obcy plik pod stara nazwa").unwrap();
    let repaired = folder.run(80);
    assert_eq!((repaired.generated, repaired.failed), (1, 0));
    assert_eq!(folder.run(80).skipped, 1);
    assert_eq!(
        fs::read(&original_preview).unwrap(),
        b"obcy plik pod stara nazwa"
    );
    assert_eq!(fs::read(&unrelated).unwrap(), b"obcy podglad");
    fs::write(&source, DIFFERENT_JPEG).unwrap();
    assert_eq!(folder.run(80).generated, 1);
    assert_eq!(fs::read(&source).unwrap(), DIFFERENT_JPEG);
    assert_eq!(webps(&result.output_dir).len(), 4);
}

#[test]
fn restores_missing_previews_from_existing_checkpoints() {
    let folder = TestFolder::new();
    folder.jpeg("01.jpg");
    let summary = folder.run(80);
    let generated = webps(&summary.output_dir).pop().unwrap();
    fs::remove_file(&generated).unwrap();
    assert_eq!(session_output(&folder.0, 76).unwrap(), (80, None));
    assert_eq!(folder.run(80).generated, 1);
    assert_eq!(folder.run(80).skipped, 1);
    assert_eq!(webps(&summary.output_dir).len(), 1);
}

#[test]
fn unreadable_source_is_reported_and_can_be_retried() {
    let folder = TestFolder::new();
    folder.jpeg("poprawny.jpg");
    let broken = folder.0.join("zepsuty.jpg");
    fs::write(&broken, b"not a photo").unwrap();
    let result = folder.run(80);
    assert_eq!((result.generated, result.failed), (1, 1));
    assert!(result.errors[0].contains("KADR_SOURCE_DECODE"));
    assert!(result.errors[0].contains("CODEC_JPEG_INVALID"));
    assert!(result.errors[0].contains("zepsuty.jpg"));
    let report = result.report_path.unwrap();
    let report_body = fs::read_to_string(report).unwrap();
    let report: serde_json::Value = serde_json::from_str(&report_body).unwrap();
    let diagnostic = &report["errors"][0];
    assert_eq!(diagnostic["code"], "KADR_SOURCE_DECODE");
    assert_eq!(diagnostic["cause_code"], "CODEC_JPEG_INVALID");
    assert!(result.errors[0].contains(diagnostic["id"].as_str().unwrap()));
    assert!(!report_body.contains("zepsuty.jpg"));
    assert!(!report_body.contains(&folder.0.display().to_string()));
    assert_eq!(fs::read(&broken).unwrap(), b"not a photo");
    fs::write(&broken, JPEG).unwrap();
    let retried = folder.run(80);
    assert_eq!(
        (retried.generated, retried.skipped, retried.failed),
        (1, 1, 0)
    );
}

#[test]
fn empty_source_report_explains_how_to_recover() {
    let folder = TestFolder::new();
    let empty = folder.0.join("puste.jpg");
    File::create(&empty).unwrap();
    let result = folder.run(80);
    assert_eq!((result.generated, result.failed), (0, 1));
    assert!(result.errors[0].contains("CODEC_SOURCE_EMPTY"));
    assert!(result.errors[0].contains("jest pusty"));
    let report: serde_json::Value =
        serde_json::from_slice(&fs::read(result.report_path.unwrap()).unwrap()).unwrap();
    let diagnostic = &report["errors"][0];
    assert_eq!(diagnostic["cause_code"], "CODEC_SOURCE_EMPTY");
    assert!(result.errors[0].contains(diagnostic["id"].as_str().unwrap()));
    assert_eq!(fs::metadata(empty).unwrap().len(), 0);
    assert!(webps(&result.output_dir).is_empty());
}

#[test]
fn x3f_errors_identify_the_file_and_explain_how_to_recover() {
    let folder = TestFolder::new();
    fs::write(folder.0.join("uszkodzone.X3F"), b"not an X3F container").unwrap();
    let mut without_preview = vec![0; 40];
    without_preview[..4].copy_from_slice(b"FOVb");
    without_preview[4..8].copy_from_slice(&0x0002_0000u32.to_le_bytes());
    without_preview[28..32].copy_from_slice(&300u32.to_le_bytes());
    without_preview[32..36].copy_from_slice(&200u32.to_le_bytes());
    without_preview.extend_from_slice(b"SECd\0\0\x02\0\0\0\0\0");
    without_preview.extend_from_slice(&40u32.to_le_bytes());
    fs::write(folder.0.join("bez podglądu.X3F"), without_preview).unwrap();

    let result = folder.run(80);
    assert_eq!((result.generated, result.failed), (0, 2));
    for (name, code) in [
        ("uszkodzone.X3F", "CODEC_X3F_CONTAINER"),
        ("bez podglądu.X3F", "CODEC_X3F_PREVIEW"),
    ] {
        let error = result
            .errors
            .iter()
            .find(|error| error.contains(name))
            .unwrap();
        assert!(error.contains(code));
        assert!(error.contains("Sigma Photo Pro"));
        assert!(error.contains(" · ID "));
    }
}

#[test]
fn missing_published_output_is_reported_without_marking_a_source_failed() {
    let folder = TestFolder::new();
    folder.jpeg("obraz.jpg");
    let target = folder.0.join(".previews-local");
    let result = run(&folder.0, 80, &AtomicBool::new(false), |progress| {
        if progress.generated == 1 {
            let previews = webps(&target);
            assert_eq!(previews.len(), 1);
            fs::remove_file(&previews[0]).unwrap();
        }
    })
    .unwrap();
    assert_eq!((result.generated, result.failed), (1, 0));
    assert!(result.failed_files.is_empty());
    assert!(result.available_output.is_none());
    assert!(result.errors[0].contains("KADR_OUTPUT_VERIFY"));
    assert!(!target.join("manifest-00000000000000000001.json").exists());
    let report: serde_json::Value =
        serde_json::from_slice(&fs::read(result.report_path.unwrap()).unwrap()).unwrap();
    assert_eq!(report["errors"][0]["code"], "KADR_OUTPUT_VERIFY");
    assert!(
        !report["errors"][0]
            .as_object()
            .unwrap()
            .contains_key("source")
    );
}

#[test]
fn stops_adding_reports_when_the_count_limit_is_reached() {
    let folder = TestFolder::new();
    fs::write(folder.0.join("zepsuty.jpg"), b"not a photo").unwrap();
    let first = folder.run(80).report_path.unwrap();
    let first_body = fs::read(&first).unwrap();
    for pass in 1..32 {
        let result = if pass % 2 == 0 {
            folder.run(80)
        } else {
            regenerate(&folder.0, 72, &AtomicBool::new(false), |_| {}).unwrap()
        };
        assert!(result.report_path.is_some());
    }
    let result = folder.run(80);
    assert!(result.report_path.is_none());
    assert!(
        result
            .errors
            .iter()
            .any(|error| error.contains("KADR_REPORT_LIMIT"))
    );
    assert!(
        result
            .errors
            .iter()
            .any(|error| error.contains("zepsuty.jpg"))
    );
    assert_eq!(fs::read(&first).unwrap(), first_body);
    assert_eq!(fs::read_dir(first.parent().unwrap()).unwrap().count(), 32);
}

#[test]
fn existing_report_files_consume_budget_and_are_never_removed() {
    let folder = TestFolder::new();
    fs::write(folder.0.join("zepsuty.jpg"), b"not a photo").unwrap();
    let first = folder.run(80).report_path.unwrap();
    let foreign = first.parent().unwrap().join("report-prywatny.json");
    let body = vec![b'X'; 8 * 1024 * 1024];
    fs::write(&foreign, &body).unwrap();
    let result = folder.run(80);
    assert!(result.report_path.is_none());
    assert!(
        result
            .errors
            .iter()
            .any(|error| error.contains("KADR_REPORT_LIMIT"))
    );
    assert_eq!(fs::read(&foreign).unwrap(), body);
    assert!(first.is_file());
}

#[test]
fn rejects_second_writer_and_preserves_a_readonly_original() {
    let folder = TestFolder::new();
    let original = folder.jpeg("readonly.jpg");
    let writable = fs::metadata(&original).unwrap().permissions();
    let mut readonly = writable.clone();
    readonly.set_readonly(true);
    fs::set_permissions(&original, readonly).unwrap();
    let (started_tx, started_rx) = mpsc::channel();
    let (resume_tx, resume_rx) = mpsc::channel();
    let first_path = folder.0.clone();
    let first = thread::spawn(move || {
        run(&first_path, 80, &AtomicBool::new(false), |progress| {
            if progress.processed == 0 {
                started_tx.send(()).unwrap();
                resume_rx.recv_timeout(Duration::from_secs(8)).unwrap();
            }
        })
    });
    started_rx.recv_timeout(Duration::from_secs(8)).unwrap();
    let second = run(&folder.0, 86, &AtomicBool::new(false), |_| {});
    resume_tx.send(()).unwrap();
    let first = first.join().unwrap().unwrap();
    assert!(second.unwrap_err().contains("KADR_SESSION_BUSY"));
    assert_eq!(first.generated, 1);
    assert_eq!(fs::read(&original).unwrap(), JPEG);
    assert!(fs::metadata(&original).unwrap().permissions().readonly());
    // Test cleanup owns this test-only original.
    fs::set_permissions(&original, writable).unwrap();
}

#[test]
fn regeneration_only_activates_after_all_sources_succeed() {
    let folder = TestFolder::new();
    folder.jpeg("A.jpg");
    folder.jpeg("B.jpg");
    let active = folder.run(80);
    let old_paths = webps(&active.output_dir);
    let cancel = AtomicBool::new(false);
    let paused = regenerate(&folder.0, 76, &cancel, |progress| {
        if progress.generated == 1 {
            cancel.store(true, Ordering::Relaxed);
        }
    })
    .unwrap();
    assert_eq!((paused.cancelled, paused.generated), (true, 1));
    assert_eq!(session_quality(&folder.0, 86).unwrap(), 80);
    assert_eq!(
        paused.available_output,
        Some((80, active.output_dir.clone()))
    );
    let completed = regenerate(&folder.0, 76, &AtomicBool::new(false), |_| {}).unwrap();
    assert_eq!(
        (completed.generated, completed.skipped, completed.quality),
        (1, 1, 76)
    );
    assert_eq!(session_quality(&folder.0, 86).unwrap(), 76);
    assert!(old_paths.iter().all(|path| path.is_file()));
    assert_eq!(completed.output_dir, active.output_dir);
    assert_eq!(folder.run(80).skipped, 2);
}

#[test]
fn one_local_directory_holds_separate_qualities_and_the_latest_manifest_lists_current_sources() {
    let folder = TestFolder::new();
    let source = folder.0.join("Łódź 01.jpg");
    let removed = folder.0.join("02.jpg");
    fs::write(&source, synthetic_jpeg([122, 161, 130])).unwrap();
    fs::write(&removed, synthetic_jpeg([10, 114, 199])).unwrap();
    let output = folder.0.join(".previews-local");
    let first = folder.run(80);
    assert_eq!(first.output_dir, output);
    let first_path = output.join("manifest-00000000000000000001.json");
    let first_bytes = fs::read(&first_path).unwrap();
    let first_manifest: serde_json::Value = serde_json::from_slice(&first_bytes).unwrap();
    let first_name = first_manifest["files"]["Łódź 01.jpg"]["preview"]
        .as_str()
        .unwrap();
    let first_image = fs::read(output.join(first_name)).unwrap();

    fs::remove_file(removed).unwrap();
    let next = regenerate(&folder.0, 76, &AtomicBool::new(false), |_| {}).unwrap();
    assert_eq!(next.output_dir, output);
    assert_eq!((next.generated, next.skipped), (1, 0));
    let latest: serde_json::Value = serde_json::from_slice(
        &fs::read(output.join("manifest-00000000000000000002.json")).unwrap(),
    )
    .unwrap();
    assert_eq!(latest["version"], 3);
    assert_eq!(latest["max_edge"], 1600);
    assert_eq!(latest["quality"], 76);
    let files = latest["files"].as_object().unwrap();
    assert_eq!(files.keys().collect::<Vec<_>>(), ["Łódź 01.jpg"]);
    let next_name = files["Łódź 01.jpg"]["preview"].as_str().unwrap();
    assert_ne!(next_name.split('-').next(), first_name.split('-').next());
    assert_eq!(
        fs::read(output.join(next_name)).unwrap(),
        sample_selected(&source, 76).unwrap()
    );
    assert_eq!(fs::read(output.join(first_name)).unwrap(), first_image);
    assert_eq!(fs::read(first_path).unwrap(), first_bytes);
    assert_eq!(folder.run(80).skipped, 1);
    assert_eq!(
        regenerate(&folder.0, 80, &AtomicBool::new(false), |_| {})
            .unwrap()
            .skipped,
        1
    );
}

#[test]
fn v2_manifest_still_opens_its_folder_and_a_new_run_publishes_to_webp() {
    let folder = TestFolder::new();
    let source = folder.0.join("01.jpg");
    fs::write(&source, synthetic_jpeg([122, 161, 130])).unwrap();
    let root = Directory::make(&folder.0.join(PREVIOUS_OUTPUT_DIRECTORY)).unwrap();
    let lock = session_lock(&root).unwrap();
    let old_output = Directory::make(&root.path.join("q080-v2")).unwrap();
    let old_state = Directory::make(&old_output.path.join(".state")).unwrap();
    publish_json(
        &root,
        SESSION_FILENAME,
        &Session {
            schema: SESSION_SCHEMA.into(),
            version: 1,
            initial_quality: 72,
        },
    )
    .unwrap();
    let (_, stamp) = open_source(&source).unwrap();
    let bytes = sample_selected(&source, 80).unwrap();
    let key = digest(&serde_json::to_vec(&("01.jpg", &stamp)).unwrap());
    let old = store_preview(
        &old_output,
        Some(&old_state),
        &EncodedWebp::new(&key, bytes.clone()),
        stamp,
        None,
        None,
    )
    .unwrap();
    let old_webp = old_output.path.join(&old.preview);
    let first = "manifest-00000000000000000001.json";
    publish_json(
        &root,
        first,
        &Manifest {
            schema: MANIFEST_SCHEMA.into(),
            version: 2,
            source_format_version: 0,
            max_edge: 1600,
            quality: 80,
            files: BTreeMap::from([("01.jpg".into(), old)]),
        },
    )
    .unwrap();
    let original_manifest = fs::read(root.path.join(first)).unwrap();
    assert_eq!(
        session_output(&folder.0, 76).unwrap(),
        (80, Some(old_output.path.clone()))
    );
    drop(lock);

    let migrated = folder.run(76);
    let output = root.path.join("webp");
    assert_eq!(
        (migrated.quality, migrated.failed, migrated.output_dir),
        (80, 0, output.clone())
    );
    assert_eq!(session_output(&folder.0, 76).unwrap(), (80, Some(output)));
    assert_eq!(fs::read(old_webp).unwrap(), bytes);
    assert_eq!(fs::read(root.path.join(first)).unwrap(), original_manifest);
}

#[test]
fn damaged_latest_manifest_can_be_recovered_without_overwriting_files() {
    let folder = TestFolder::new();
    let original = folder.0.join("01.jpg");
    let jpeg = synthetic_jpeg([122, 161, 130]);
    fs::write(&original, &jpeg).unwrap();
    let first = folder.run(80);
    let cancel = AtomicBool::new(false);
    let updated = regenerate(&folder.0, 76, &cancel, |_| {}).unwrap();
    let session = &updated.output_dir;
    let previous_manifest = session.join("manifest-00000000000000000001.json");
    let latest_manifest = session.join("manifest-00000000000000000002.json");
    let restored_manifest = session.join("manifest-00000000000000000003.json");
    let previous_bytes = fs::read(&previous_manifest).unwrap();
    let damaged_bytes = b"{";
    fs::write(&latest_manifest, damaged_bytes).unwrap();

    assert_eq!(
        session_output(&folder.0, 90).unwrap(),
        (80, Some(first.output_dir.clone()))
    );
    let resumed = folder.run(90);
    assert_eq!(
        (resumed.quality, resumed.generated, resumed.skipped),
        (80, 0, 1)
    );
    assert_eq!(resumed.output_dir, first.output_dir);
    assert_eq!(fs::read(&restored_manifest).unwrap(), previous_bytes);
    assert_eq!(fs::read(&latest_manifest).unwrap(), damaged_bytes);
    assert_eq!(folder.run(90).skipped, 1);
    assert!(!session.join("manifest-00000000000000000004.json").exists());

    let recovered = regenerate(&folder.0, 76, &cancel, |_| {}).unwrap();
    assert_eq!((recovered.quality, recovered.skipped), (76, 1));
    assert_eq!(session_quality(&folder.0, 90).unwrap(), 76);
    assert!(session.join("manifest-00000000000000000004.json").is_file());
    assert_eq!(fs::read(restored_manifest).unwrap(), previous_bytes);
    assert_eq!(fs::read(previous_manifest).unwrap(), previous_bytes);
    assert_eq!(fs::read(latest_manifest).unwrap(), damaged_bytes);
    assert_eq!(fs::read(original).unwrap(), jpeg);
}

#[test]
fn output_directory_collision_keeps_foreign_file() {
    let folder = TestFolder::new();
    let original = folder.jpeg("01.jpg");
    let collision = folder.0.join(OUTPUT_DIRECTORY);
    fs::write(&collision, b"cudzy plik").unwrap();
    let result = run(&folder.0, 80, &AtomicBool::new(false), |_| {});
    assert!(result.unwrap_err().contains("KADR_OUTPUT_UNSAFE"));
    assert_eq!(fs::read(&original).unwrap(), JPEG);
    assert_eq!(fs::read(&collision).unwrap(), b"cudzy plik");
}

#[test]
fn redirected_output_writes_nothing_to_junction_target() {
    let folder = TestFolder::new();
    let original = folder.jpeg("01.jpg");
    let target = folder.0.join("odrebny-katalog");
    fs::create_dir(&target).unwrap();
    let sentinel = target.join("cudzy.txt");
    fs::write(&sentinel, b"cudzy plik").unwrap();
    let junction = folder.0.join(OUTPUT_DIRECTORY);
    let link_result = std::process::Command::new("cmd.exe")
        .args(["/C", "mklink", "/J"])
        .arg(&junction)
        .arg(&target)
        .output()
        .unwrap();
    assert!(link_result.status.success(), "{:?}", link_result);
    let result = run(&folder.0, 80, &AtomicBool::new(false), |_| {});
    assert!(result.unwrap_err().contains("KADR_OUTPUT_UNSAFE"));
    assert_eq!(fs::read_dir(&target).unwrap().count(), 1);
    assert_eq!(fs::read(&sentinel).unwrap(), b"cudzy plik");
    assert_eq!(fs::read(&original).unwrap(), JPEG);
}

#[test]
fn sessions_with_identically_named_sources_publish_only_beside_each_source() {
    let first = TestFolder::new();
    let second = TestFolder::new();
    first.jpeg("01.jpg");
    fs::write(second.0.join("01.jpg"), DIFFERENT_JPEG).unwrap();
    let a = first.run(80);
    let b = second.run(86);
    assert_eq!(
        a.output_dir,
        storage::absolute(&first.0).unwrap().join(OUTPUT_DIRECTORY)
    );
    assert_eq!(
        b.output_dir,
        storage::absolute(&second.0).unwrap().join(OUTPUT_DIRECTORY)
    );
    assert_eq!((a.generated, b.generated, first.run(86).skipped), (1, 1, 1));
    assert_eq!(session_quality(&second.0, 72).unwrap(), 86);
    assert_eq!(fs::read(first.0.join("01.jpg")).unwrap(), JPEG);
    assert_eq!(fs::read(second.0.join("01.jpg")).unwrap(), DIFFERENT_JPEG);
}

#[test]
fn existing_generator_folder_is_hidden_after_resume() {
    use std::os::windows::fs::MetadataExt;
    use windows_sys::Win32::Storage::FileSystem::FILE_ATTRIBUTE_HIDDEN;
    let folder = TestFolder::new();
    folder.jpeg("01.jpg");
    let root = folder.run(80).output_dir;
    let attrib = PathBuf::from(std::env::var_os("SystemRoot").unwrap()).join("System32/attrib.exe");
    assert!(
        std::process::Command::new(attrib)
            .arg("-h")
            .arg(&root)
            .status()
            .unwrap()
            .success()
    );
    assert_eq!(
        fs::metadata(&root).unwrap().file_attributes() & FILE_ATTRIBUTE_HIDDEN,
        0
    );
    assert_eq!(folder.run(80).skipped, 1);
    assert_ne!(
        fs::metadata(&root).unwrap().file_attributes() & FILE_ATTRIBUTE_HIDDEN,
        0
    );
}

#[test]
fn read_only_source_directory_fails_without_touching_originals() {
    let source = TestFolder::new();
    let original = source.jpeg("oryginal.jpg");
    let windows = PathBuf::from(std::env::var_os("SystemRoot").unwrap());
    let icacls = windows.join("System32/icacls.exe");
    let deny = std::process::Command::new(&icacls)
        .arg(&source.0)
        .args(["/deny", "*S-1-1-0:(WD,AD,DC)"])
        .output()
        .unwrap();
    assert!(deny.status.success(), "{deny:?}");
    let denied_on_source = fs::create_dir(source.0.join("probe")).is_err();
    let cancelled = AtomicBool::new(false);
    let inplace = run(&source.0, 80, &cancelled, |_| {});
    let remove_deny = std::process::Command::new(&icacls)
        .arg(&source.0)
        .args(["/remove:d", "*S-1-1-0"])
        .output()
        .unwrap();
    assert!(remove_deny.status.success(), "{remove_deny:?}");
    assert!(denied_on_source);
    assert!(inplace.unwrap_err().contains("KADR_OUTPUT_WRITE"));
    assert_eq!(fs::read(&original).unwrap(), JPEG);
    assert_eq!(fs::read_dir(&source.0).unwrap().count(), 1);
}

#[test]
fn ancestors_need_traverse_and_attributes_but_not_directory_listing() {
    let parent = TestFolder::new();
    let source = parent.0.join("sesja");
    fs::create_dir(&source).unwrap();
    let original = source.join("oryginal.jpg");
    fs::write(&original, JPEG).unwrap();
    let icacls = PathBuf::from(std::env::var_os("SystemRoot").unwrap()).join("System32/icacls.exe");
    let change_acl = |option, rule| {
        let output = std::process::Command::new(&icacls)
            .arg(&parent.0)
            .args([option, rule])
            .output()
            .unwrap();
        assert!(output.status.success(), "{output:?}");
    };
    change_acl("/deny", "*S-1-1-0:(RD)");
    let ancestor_listing_denied = fs::read_dir(&parent.0).is_err();
    let result = run(&source, 80, &AtomicBool::new(false), |_| {});
    change_acl("/remove:d", "*S-1-1-0");

    assert!(ancestor_listing_denied);
    let result = result.unwrap();
    assert_eq!((result.generated, result.failed), (1, 0));
    assert_eq!(fs::read(&original).unwrap(), JPEG);
    assert_eq!(fs::read_dir(&source).unwrap().count(), 2);
}

#[test]
fn legacy_previews_are_rebuilt_from_current_sources_at_saved_quality() {
    let folder = TestFolder::new();
    let original = folder.0.join("01.jpg");
    let mut previous = synthetic_jpeg([190, 30, 60]);
    let mut current = synthetic_jpeg([25, 45, 205]);
    let shared_size = previous.len().max(current.len());
    previous.resize(shared_size, 0);
    current.resize(shared_size, 0);
    fs::write(&original, &previous).unwrap();
    let previous_modified = fs::metadata(&original).unwrap().modified().unwrap();
    let original_handle = storage::read_file(&original).unwrap();
    let stamp = SourceStamp::read(&original_handle).unwrap();
    drop(original_handle);
    let legacy = folder.0.join(".hayfoto-previews");
    fs::create_dir(&legacy).unwrap();
    let old_name = "00000000000000000000000000000000.webp";
    let old_preview = legacy.join(old_name);
    let webp = sample_selected(&original, 86).unwrap();
    fs::write(&old_preview, &webp).unwrap();
    let old_manifest = legacy.join("manifest.json");
    let unix_ns = (i128::from(stamp.write_time) - 116_444_736_000_000_000) * 100;
    let bytes = serde_json::to_vec(&serde_json::json!({
        "schema": "hayfoto-preview-manifest",
        "version": 1,
        "recipe": { "max_edge": 1600, "quality": 86, "method": 5, "revision": 1 },
        "files": {
            "01.jpg": {
                "source_size": shared_size,
                "source_mtime_ns": i64::try_from(unix_ns).unwrap(),
                "preview": old_name,
                "preview_size": webp.len(),
                "preview_sha256": format!("{:x}", Sha256::digest(&webp)),
            },
        }
    }))
    .unwrap();
    fs::write(&old_manifest, &bytes).unwrap();
    fs::write(&original, &current).unwrap();
    File::options()
        .write(true)
        .open(&original)
        .unwrap()
        .set_modified(previous_modified)
        .unwrap();
    assert_eq!(
        fs::metadata(&original).unwrap().modified().unwrap(),
        previous_modified
    );
    let expected = sample_selected(&original, 86).unwrap();
    assert_ne!(expected, webp);
    assert_eq!(session_quality(&folder.0, 80).unwrap(), 86);
    let resumed = folder.run(80);
    assert_eq!(
        (resumed.quality, resumed.generated, resumed.skipped),
        (86, 1, 0)
    );
    let rebuilt = webps(&resumed.output_dir).pop().unwrap();
    assert_eq!(fs::read(rebuilt).unwrap(), expected);
    assert_eq!(fs::read(&original).unwrap(), current);
    assert_eq!(fs::read(&old_manifest).unwrap(), bytes);
    assert_eq!(fs::read(&old_preview).unwrap(), webp);
    assert_eq!(fs::read_dir(&legacy).unwrap().count(), 2);
    let repeated = folder.run(80);
    assert_eq!(
        (repeated.quality, repeated.generated, repeated.skipped),
        (86, 0, 1)
    );
}

#[test]
fn previously_migrated_profile_is_rebuilt_and_can_resume_after_update() {
    let folder = TestFolder::new();
    let original = folder.0.join("01.jpg");
    fs::write(&original, synthetic_jpeg([190, 30, 60])).unwrap();
    let stale = sample_selected(&original, 86).unwrap();
    let current = synthetic_jpeg([25, 45, 205]);
    fs::write(&original, &current).unwrap();
    let expected = sample_selected(&original, 86).unwrap();
    let second = folder.0.join("02.jpg");
    fs::write(&second, synthetic_jpeg([68, 210, 63])).unwrap();
    assert_ne!(expected, stale);

    // This is the v1 state produced by earlier releases when a legacy WebP was imported.
    // Its source stamp describes the current original even though the WebP depicts another.
    let root = Directory::make(&folder.0.join(PREVIOUS_OUTPUT_DIRECTORY)).unwrap();
    {
        let _lock = session_lock(&root).unwrap();
        let session = Session {
            schema: SESSION_SCHEMA.into(),
            version: 1,
            initial_quality: 80,
        };
        publish_json(&root, SESSION_FILENAME, &session).unwrap();
    }
    let old_output = Directory::make(&root.path.join("q086")).unwrap();
    let old_state = Directory::make(&old_output.path.join(".state")).unwrap();
    let (_, stamp) = open_source(&original).unwrap();
    let key = digest(&serde_json::to_vec(&("01.jpg", &stamp)).unwrap());
    let old = store_preview(
        &old_output,
        Some(&old_state),
        &EncodedWebp::new(&key, stale.clone()),
        stamp,
        None,
        None,
    )
    .unwrap();
    let old_webp = old_output.path.join(&old.preview);
    let foreign = old_output.path.join("dodatkowy.webp");
    fs::write(&foreign, b"obcy plik").unwrap();
    let old_manifest = "manifest-00000000000000000001.json";
    publish_json(
        &root,
        old_manifest,
        &Manifest {
            schema: MANIFEST_SCHEMA.into(),
            version: 1,
            source_format_version: 0,
            max_edge: MAX_EDGE,
            quality: 86,
            files: BTreeMap::from([("01.jpg".into(), old)]),
        },
    )
    .unwrap();
    let old_manifest = root.path.join(old_manifest);
    let old_manifest_bytes = fs::read(&old_manifest).unwrap();
    assert_eq!(session_output(&folder.0, 76).unwrap(), (86, None));

    let cancel = AtomicBool::new(false);
    let interrupted = run(&folder.0, 76, &cancel, |progress| {
        if progress.generated == 1 {
            cancel.store(true, Ordering::Relaxed);
        }
    })
    .unwrap();
    assert_eq!(
        (
            interrupted.quality,
            interrupted.generated,
            interrupted.cancelled
        ),
        (86, 1, true)
    );
    assert_ne!(interrupted.output_dir, old_output.path);
    let new_webp = webps(&interrupted.output_dir).pop().unwrap();
    assert_eq!(fs::read(new_webp).unwrap(), expected);

    let resumed = folder.run(76);
    assert_eq!(
        (resumed.quality, resumed.generated, resumed.skipped),
        (86, 1, 1)
    );
    assert_eq!(webps(&resumed.output_dir).len(), 2);
    assert_eq!(folder.run(76).skipped, 2);
    assert_eq!(
        session_output(&folder.0, 76).unwrap(),
        (86, Some(resumed.output_dir))
    );
    assert_eq!(fs::read(original).unwrap(), current);
    assert_eq!(fs::read(old_webp).unwrap(), stale);
    assert_eq!(fs::read(foreign).unwrap(), b"obcy plik");
    assert_eq!(fs::read(old_manifest).unwrap(), old_manifest_bytes);
}

#[test]
fn stops_a_persistent_output_failure_without_marking_user_cancellation() {
    let cancel = AtomicBool::new(false);
    let mut processed = 0;
    let mut streak = WriteStreak::default();
    ordered_workers(
        486,
        3,
        &cancel,
        |_| (),
        |_, _| {
            processed += 1;
            streak.stop(Some(&output_problem(&io::Error::from_raw_os_error(32))))
        },
    )
    .unwrap();
    assert_eq!(processed, 3);
    assert!(!cancel.load(Ordering::Relaxed));
    let mut sporadic = WriteStreak::default();
    for _ in 0..5 {
        assert!(!sporadic.stop(Some(&output_problem(&io::Error::from_raw_os_error(32)))));
        assert!(!sporadic.stop(None));
        assert!(!sporadic.stop(Some(&source_unavailable(&io::Error::from_raw_os_error(32)))));
    }
}

#[test]
fn lightroom_parallelism_respects_cpu_memory_and_io_limits() {
    let gib = 1024 * 1024 * 1024;
    assert_eq!(decode_limit(24, 32 * gib), 6);
    assert_eq!(decode_limit(8, 32 * gib), 4);
    assert_eq!(decode_limit(24, 8 * gib), 4);
    assert_eq!(decode_limit(24, 5 * gib), 2);
    assert_eq!(decode_limit(0, 0), 1);
    assert_eq!(verify_limit(24, 8 * gib), 4);
    assert_eq!(verify_limit(24, gib), 1);
    assert_eq!(verify_limit(1, 32 * gib), 1);
}

#[test]
fn worker_pool_bounds_parallelism_and_publishes_in_order_until_cancelled() {
    let active = AtomicUsize::new(0);
    let maximum = AtomicUsize::new(0);
    let started = Mutex::new(0);
    let first_two_ready = Condvar::new();
    let stop = AtomicBool::new(false);
    let mut published = Vec::new();
    ordered_workers(
        12,
        3,
        &stop,
        |index| {
            let count = active.fetch_add(1, Ordering::SeqCst) + 1;
            maximum.fetch_max(count, Ordering::SeqCst);
            if index < 2 {
                let mut started = started.lock().unwrap();
                *started += 1;
                first_two_ready.notify_all();
                let (started, _) = first_two_ready
                    .wait_timeout_while(started, Duration::from_secs(5), |count| *count < 2)
                    .unwrap();
                assert_eq!(*started, 2, "pierwsze dwa zadania wystartowały równolegle");
            }
            if index == 0 {
                thread::sleep(Duration::from_millis(15));
            }
            active.fetch_sub(1, Ordering::SeqCst);
            index
        },
        |index, item| {
            assert_eq!(item, index);
            published.push(item);
            if index == 1 {
                stop.store(true, Ordering::Relaxed);
            }
            false
        },
    )
    .expect("wątki kończą pracę po anulowaniu");
    assert_eq!(published, [0, 1]);
    assert!((2..=3).contains(&maximum.load(Ordering::SeqCst)));
    assert_eq!(active.load(Ordering::SeqCst), 0);
}

#[test]
#[ignore = "requires an accessible UNC directory with existing CR3 fixtures and the staged LibRaw DLL"]
fn unc_sources_generate_previews_beside_the_originals() {
    let source = PathBuf::from(std::env::var_os("KADRPROOF_ENGINE_UNC_FIXTURES").unwrap());
    let copy_of_sources = || {
        fs::read_dir(&source)
            .unwrap()
            .map(|entry| entry.unwrap().path())
            .filter(|path| supported_source(path))
            .map(|path| {
                let bytes = fs::read(&path).unwrap();
                (path, format!("{:x}", Sha256::digest(bytes)))
            })
            .collect::<BTreeMap<_, _>>()
    };
    let originals = copy_of_sources();
    assert_eq!(originals.len(), 2);
    let cancel = AtomicBool::new(false);
    let result = regenerate(&source, 72, &cancel, |_| {}).unwrap();
    assert_eq!(
        (result.generated, result.failed, result.quality),
        (2, 0, 72)
    );
    assert_eq!(webps(&result.output_dir).len(), 2);
    let resumed = run(&source, 80, &cancel, |_| {}).unwrap();
    assert_eq!(
        (resumed.skipped, resumed.failed, resumed.quality),
        (2, 0, 72)
    );
    assert_eq!(copy_of_sources(), originals);
}
