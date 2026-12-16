use super::*;
use std::sync::{Condvar, Mutex, atomic::AtomicUsize};
use std::time::Duration;

#[test]
fn file_checks_run_in_parallel_up_to_the_requested_width() {
    let jobs = 12;
    let width = 2;
    let cancel = AtomicBool::new(false);
    let initial_checks = Mutex::new(0);
    let initial_checks_ready = Condvar::new();
    let active = AtomicUsize::new(0);
    let peak = AtomicUsize::new(0);
    let completed = AtomicUsize::new(0);

    let result = check_files(jobs, width, &cancel, |index| {
        let current = active.fetch_add(1, Ordering::SeqCst) + 1;
        peak.fetch_max(current, Ordering::SeqCst);
        let together = if index < width {
            let mut started = initial_checks.lock().unwrap();
            *started += 1;
            initial_checks_ready.notify_all();
            let (started, _) = initial_checks_ready
                .wait_timeout_while(started, Duration::from_secs(3), |count| *count < width)
                .unwrap();
            *started == width
        } else {
            true
        };
        active.fetch_sub(1, Ordering::SeqCst);
        if !together {
            return Err("The initial checks did not overlap".into());
        }
        completed.fetch_add(1, Ordering::SeqCst);
        Ok(())
    });

    assert_eq!(result, Ok(true));
    assert_eq!(completed.load(Ordering::SeqCst), jobs);
    assert_eq!(peak.load(Ordering::SeqCst), width);
    assert_eq!(active.load(Ordering::SeqCst), 0);
}

#[test]
fn bounded_checks_keep_first_failure_and_respect_cancellation() {
    let cancel = AtomicBool::new(false);
    let failure = check_files(16, 3, &cancel, |index| {
        if index == 0 {
            thread::sleep(std::time::Duration::from_millis(10));
        }
        Err(format!("failure {index}"))
    });
    assert_eq!(failure.unwrap_err(), "failure 0");
    let stopped = check_files(16, 3, &cancel, |_| {
        cancel.store(true, Ordering::Relaxed);
        Ok(())
    });
    assert_eq!(stopped, Ok(false));
    assert_eq!(
        check_files(2, 2, &cancel, |_| panic!("already cancelled")),
        Ok(false)
    );
}

struct Fixture(PathBuf);

impl Fixture {
    fn new() -> Self {
        let project = Path::new(env!("CARGO_MANIFEST_DIR"))
            .ancestors()
            .find(|path| path.join("tests/fixtures/gradient-landscape.jpg").is_file())
            .unwrap();
        let work = project.join("work");
        fs::create_dir_all(&work).unwrap();
        let fixture = work.join(format!("lightroom-engine-test-{}", incident_id()));
        fs::create_dir(&fixture).unwrap();
        Self(fixture)
    }

    fn folder(&self, name: &str) -> PathBuf {
        let path = self.0.join(name);
        fs::create_dir(&path).unwrap();
        path
    }
}

impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn jpeg(folder: &Path, name: &str, red: u8) -> PathBuf {
    let path = folder.join(name);
    let pixels = image::RgbImage::from_pixel(32, 24, image::Rgb([red, 120, 85]));
    image::codecs::jpeg::JpegEncoder::new(File::create(&path).unwrap())
        .encode(pixels.as_raw(), 32, 24, image::ExtendedColorType::Rgb8)
        .unwrap();
    path
}

fn apply(
    source: &Path,
    output: Option<&Path>,
    mode: &str,
    ratings: &[(&str, u8)],
) -> Result<Summary, String> {
    let ratings: Vec<_> = ratings
        .iter()
        .map(|&(name, rating)| (name, rating, true))
        .collect();
    apply_with_ratings(source, output, mode, &ratings)
}

fn apply_with_ratings(
    source: &Path,
    output: Option<&Path>,
    mode: &str,
    ratings: &[(&str, u8, bool)],
) -> Result<Summary, String> {
    let ratings = ratings
        .iter()
        .map(|&(name, rating, selected)| (name.into(), (rating, selected)))
        .collect();
    lightroom(
        source,
        output,
        80,
        &ratings,
        mode,
        &AtomicBool::new(false),
        |_| {},
    )
}

fn notes(output: &Path) -> PathBuf {
    let legacy = output.join("lightroom-selection.json");
    if legacy.exists() {
        legacy
    } else {
        output.join(manifest_name(1))
    }
}

fn contents(output: &Path) -> serde_json::Value {
    let data: serde_json::Value =
        serde_json::from_slice(&fs::read(notes(output)).unwrap()).unwrap();
    if data.get("lightroom").is_some() {
        serde_json::json!({"manifest": manifest_name(1), "files": data["lightroom"]["files"]})
    } else {
        data
    }
}

fn legacy_generate(source: &Path, ratings: &[(&str, u8)]) -> Summary {
    run(source, 80, &AtomicBool::new(false), |_| {}).unwrap();
    apply(source, None, "generate", ratings).unwrap()
}

#[test]
fn generates_external_webp_for_every_source_without_writing_to_source() {
    let fixture = Fixture::new();
    let source = fixture.folder("oryginały");
    let target = fixture.folder("wynik");
    let chosen = jpeg(&source, "Łąka.JPG", 251);
    jpeg(&source, "poza katalogiem.jpg", 125);
    fs::write(source.join("Łąka.xmp"), b"existing xmp").unwrap();
    let old_data = fs::read(&chosen).unwrap();

    let icacls = PathBuf::from(std::env::var_os("SystemRoot").unwrap()).join("System32/icacls.exe");
    let source_acl = |option, rule| {
        let result = std::process::Command::new(&icacls)
            .arg(&source)
            .args([option, rule])
            .output()
            .unwrap();
        assert!(result.status.success(), "{result:?}");
    };
    source_acl("/deny", "*S-1-1-0:(WD,AD,DC)");
    let denied_on_source = fs::create_dir(source.join("probe")).is_err();
    let summary = apply(&source, Some(&target), "generate", &[("Łąka.JPG", 0)]);
    source_acl("/remove:d", "*S-1-1-0");
    assert!(denied_on_source);
    let summary = summary.unwrap();
    assert_eq!(
        (summary.total, summary.generated, summary.failed),
        (2, 2, 0)
    );
    assert_eq!(
        summary.output_dir,
        storage::absolute(&target).unwrap().join(OUTPUT_DIRECTORY)
    );
    assert_eq!(fs::read(chosen).unwrap(), old_data);
    assert_eq!(fs::read(source.join("Łąka.xmp")).unwrap(), b"existing xmp");
    assert_eq!(fs::read_dir(source).unwrap().count(), 3);

    let selection = contents(&summary.output_dir);
    assert_eq!(
        selection["files"],
        serde_json::json!({
            "Łąka.JPG": {"selected": true, "rating": 0},
            "poza katalogiem.jpg": {"selected": false, "rating": null},
        })
    );
    let manifest = fs::read(
        summary
            .output_dir
            .join(selection["manifest"].as_str().unwrap()),
    )
    .unwrap();
    let manifest: serde_json::Value = serde_json::from_slice(&manifest).unwrap();
    assert_eq!(manifest["schema"], "kadrproof-manifest");
    assert_eq!(manifest["lightroom"]["version"], 1);
    assert_eq!(manifest["files"].as_object().unwrap().len(), 2);
    for file in manifest["files"].as_object().unwrap().values() {
        let webp = fs::read(summary.output_dir.join(file["preview"].as_str().unwrap())).unwrap();
        assert_eq!(file["sha256"], digest(&webp));
    }
}

#[test]
fn ratings_preserve_partial_data_even_when_original_data_cannot_be_opened() {
    use std::os::windows::fs::OpenOptionsExt;
    use windows_sys::Win32::Storage::FileSystem::FILE_READ_ATTRIBUTES;

    let fixture = Fixture::new();
    let source = fixture.folder("source");
    let photo = jpeg(&source, "old.jpg", 120);
    jpeg(&source, "recent.jpg", 50);
    jpeg(&source, "other.jpg", 135);
    let output = apply(
        &source,
        None,
        "generate",
        &[("old.jpg", 3), ("other.jpg", 1)],
    )
    .unwrap()
    .output_dir;
    let manifest_before: serde_json::Value =
        serde_json::from_slice(&fs::read(notes(&output)).unwrap()).unwrap();
    let mut before = BTreeMap::new();
    for entry in fs::read_dir(&output).unwrap().flatten() {
        let path = entry.path();
        if path.extension().is_some_and(|ext| ext == "webp") {
            let modified = fs::metadata(&path).unwrap().modified().unwrap();
            before.insert(path.clone(), (modified, fs::read(path).unwrap()));
        }
    }
    let _metadata_only = File::options()
        .access_mode(FILE_READ_ATTRIBUTES)
        .share_mode(0)
        .open(photo)
        .unwrap();

    let result = apply(
        &source,
        None,
        "ratings",
        &[("recent.jpg", 5), ("other.jpg", 0)],
    )
    .unwrap();
    assert_eq!((result.generated, result.skipped, result.failed), (0, 3, 0));
    assert_eq!(
        contents(&output)["files"],
        serde_json::json!({
            "old.jpg": {"selected": true, "rating": 3},
            "recent.jpg": {"selected": false, "rating": 5},
            "other.jpg": {"selected": true, "rating": 0},
        })
    );
    let manifest_after: serde_json::Value =
        serde_json::from_slice(&fs::read(notes(&output)).unwrap()).unwrap();
    assert_eq!(manifest_before["files"], manifest_after["files"]);
    for (path, (modified, bytes)) in before {
        assert_eq!(fs::metadata(&path).unwrap().modified().unwrap(), modified);
        assert_eq!(fs::read(path).unwrap(), bytes);
    }
}

#[test]
fn generating_preserves_selection_until_explicit_replacement() {
    let fixture = Fixture::new();
    let source = fixture.folder("source");
    jpeg(&source, "old.jpg", 120);
    let output = apply(&source, None, "generate", &[("old.jpg", 3)])
        .unwrap()
        .output_dir;
    jpeg(&source, "new.jpg", 135);

    let result = apply(&source, None, "generate", &[("new.jpg", 5)]).unwrap();
    assert_eq!((result.generated, result.skipped), (1, 1));
    assert_eq!(
        contents(&output)["files"],
        serde_json::json!({
            "old.jpg": {"selected": true, "rating": 3},
            "new.jpg": {"selected": false, "rating": 5},
        })
    );
    apply(&source, None, "replace", &[("new.jpg", 0)]).unwrap();
    assert_eq!(
        contents(&output)["files"],
        serde_json::json!({
            "old.jpg": {"selected": false, "rating": 3},
            "new.jpg": {"selected": true, "rating": 0},
        })
    );
}

#[test]
fn a_replacement_original_does_not_inherit_the_previous_photos_annotations() {
    let fixture = Fixture::new();
    let source = fixture.folder("source");
    let displaced = fixture.folder("displaced");
    let first = jpeg(&source, "a.jpg", 65);
    jpeg(&source, "b.jpg", 125);
    let output = apply(&source, None, "generate", &[("a.jpg", 5)])
        .unwrap()
        .output_dir;

    fs::rename(first, displaced.join("a.jpg")).unwrap();
    jpeg(&source, "a.jpg", 250);
    let result = apply(&source, None, "generate", &[("b.jpg", 3)]).unwrap();
    assert_eq!((result.generated, result.skipped), (1, 1));
    assert_eq!(
        contents(&output)["files"],
        serde_json::json!({
            "a.jpg": {"selected": false, "rating": null},
            "b.jpg": {"selected": false, "rating": 3},
        })
    );
}

#[test]
fn a_damaged_bound_manifest_requires_a_new_destination() {
    let fixture = Fixture::new();
    let source = fixture.folder("source");
    jpeg(&source, "photo.jpg", 100);
    let output = legacy_generate(&source, &[("photo.jpg", 4)]).output_dir;
    let manifest = output.join(contents(&output)["manifest"].as_str().unwrap());
    let previous = fs::read(notes(&output)).unwrap();

    fs::write(&manifest, b"{").unwrap();
    let error = apply(&source, None, "generate", &[("photo.jpg", 1)]).unwrap_err();
    assert!(error.contains("LR_SELECTION_DAMAGED"), "{error}");
    assert_eq!(fs::read(notes(&output)).unwrap(), previous);
    assert_eq!(fs::read(&manifest).unwrap(), b"{");
    assert!(!output.join(manifest_name(2)).exists());
}

#[test]
fn catalog_ratings_do_not_mark_photos_as_selected() {
    let fixture = Fixture::new();
    let source = fixture.folder("source");
    jpeg(&source, "selected.jpg", 190);
    jpeg(&source, "unselected.jpg", 78);
    let output = apply_with_ratings(
        &source,
        None,
        "generate",
        &[("selected.jpg", 0, true), ("unselected.jpg", 4, false)],
    )
    .unwrap()
    .output_dir;
    assert_eq!(
        contents(&output)["files"],
        serde_json::json!({
            "selected.jpg": {"selected": true, "rating": 0},
            "unselected.jpg": {"selected": false, "rating": 4},
        })
    );

    apply_with_ratings(
        &source,
        None,
        "replace",
        &[("selected.jpg", 3, false), ("unselected.jpg", 5, true)],
    )
    .unwrap();
    assert_eq!(
        contents(&output)["files"],
        serde_json::json!({
            "selected.jpg": {"selected": false, "rating": 3},
            "unselected.jpg": {"selected": true, "rating": 5},
        })
    );
}

#[test]
fn a_catalog_with_ratings_still_requires_an_explicit_selection() {
    let fixture = Fixture::new();
    let source = fixture.folder("source");
    jpeg(&source, "photo.jpg", 180);

    let error =
        apply_with_ratings(&source, None, "generate", &[("photo.jpg", 5, false)]).unwrap_err();
    assert!(error.contains("LR_SELECTION_EMPTY"), "{error}");
    assert!(!source.join(OUTPUT_DIRECTORY).exists());
}

#[test]
fn invalid_selection_cannot_create_output_or_erase_existing_notes() {
    let fixture = Fixture::new();
    let source = fixture.folder("source");
    jpeg(&source, "real.jpg", 210);
    let invalid: &[&[(&str, u8)]] = &[
        &[],
        &[("not-here.jpg", 3)],
        &[("real.jpg", 6)],
        &[("REAL.JPG", 1)],
        &[("../real.jpg", 1)],
    ];
    for ratings in invalid {
        assert!(apply(&source, None, "generate", ratings).is_err());
        assert!(!source.join(OUTPUT_DIRECTORY).exists());
    }
    let output = apply(&source, None, "generate", &[("real.jpg", 0)])
        .unwrap()
        .output_dir;
    let previous = fs::read(notes(&output)).unwrap();
    for ratings in invalid {
        assert!(apply(&source, None, "ratings", ratings).is_err());
        assert!(apply(&source, None, "replace", ratings).is_err());
        assert_eq!(fs::read(notes(&output)).unwrap(), previous);
    }
}

#[test]
fn rejects_stale_manifest_and_corrupt_webp_during_ratings_refresh() {
    let fixture = Fixture::new();
    let source = fixture.folder("source");
    jpeg(&source, "old.jpg", 120);
    let output = apply(&source, None, "generate", &[("old.jpg", 3)])
        .unwrap()
        .output_dir;
    let previous = fs::read(notes(&output)).unwrap();
    let new = jpeg(&source, "new.jpg", 90);
    assert!(apply(&source, None, "ratings", &[("old.jpg", 1)]).is_err());
    fs::remove_file(new).unwrap();
    let manifest_path = output.join(contents(&output)["manifest"].as_str().unwrap());
    let manifest: serde_json::Value =
        serde_json::from_slice(&fs::read(&manifest_path).unwrap()).unwrap();
    let webp = output.join(manifest["files"]["old.jpg"]["preview"].as_str().unwrap());
    fs::write(webp, b"corrupt").unwrap();
    assert!(apply(&source, None, "ratings", &[("old.jpg", 1)]).is_err());
    assert_eq!(fs::read(notes(&output)).unwrap(), previous);
}

#[test]
fn manifest_changed_during_ratings_refresh_keeps_the_old_notes() {
    let fixture = Fixture::new();
    let source = fixture.folder("source");
    jpeg(&source, "photo.jpg", 120);
    let output = legacy_generate(&source, &[("photo.jpg", 3)]).output_dir;
    let previous = fs::read(notes(&output)).unwrap();
    let path = output.join(manifest_name(1));
    let mut bytes = fs::read(&path).unwrap();
    bytes.push(b'\n');

    let result = lightroom(
        &source,
        None,
        80,
        &[("photo.jpg".into(), (5, true))].into(),
        "ratings",
        &AtomicBool::new(false),
        |_| fs::write(&path, &bytes).unwrap(),
    );
    assert!(result.unwrap_err().contains("LR_SELECTION_STALE"));
    assert_eq!(fs::read(notes(&output)).unwrap(), previous);
}

#[test]
fn failed_generation_does_not_replace_a_complete_set_or_change_selection() {
    let fixture = Fixture::new();
    let source = fixture.folder("source");
    jpeg(&source, "old.jpg", 120);
    let output = apply(&source, None, "generate", &[("old.jpg", 3)])
        .unwrap()
        .output_dir;
    let previous = fs::read(notes(&output)).unwrap();
    fs::write(source.join("broken.jpg"), b"corrupt").unwrap();
    let result = apply(&source, None, "replace", &[("broken.jpg", 5)]).unwrap();
    assert_eq!(result.failed_files, ["broken.jpg"]);
    assert!(result.report_path.unwrap().is_file());
    assert_eq!(fs::read(notes(&output)).unwrap(), previous);
    assert!(!output.join("manifest-00000000000000000002.json").exists());
}

#[test]
fn temporary_report_budget_keeps_new_failures_and_protects_foreign_files() {
    let fixture = Fixture::new();
    // Isolate TEMP for this case. Never fill or clean a real user's diagnostic folder.
    if std::env::var_os("PG_ISOLATED_REPORT_TEST").is_none() {
        let status = std::process::Command::new(std::env::current_exe().unwrap())
            .arg("temporary_report_budget_keeps_new_failures_and_protects_foreign_files")
            .env("PG_ISOLATED_REPORT_TEST", "1")
            .env("TMP", &fixture.0)
            .env("TEMP", &fixture.0)
            .status()
            .unwrap();
        assert!(status.success());
        return;
    }
    let source = fixture.folder("export");
    fs::write(source.join("broken.jpg"), b"broken").unwrap();
    let fail = || apply(&source, None, "export", &[("broken.jpg", 0)]).unwrap();
    let first = fail().report_path.unwrap();
    let dir = first.parent().unwrap();
    let foreign = dir.join("report-123456789abc-1-2.json");
    fs::write(&foreign, b"private").unwrap();
    for _ in 2..MAX_REPORTS {
        assert!(fail().report_path.unwrap().is_file());
    }
    let newest = fail().report_path.unwrap();
    assert!(newest.is_file());
    assert!(!first.exists());
    assert_eq!(fs::read(&foreign).unwrap(), b"private");
    assert_eq!(fs::read_dir(dir).unwrap().count(), MAX_REPORTS);
}

#[test]
fn failed_first_export_leaves_only_the_originals_and_reports_the_error() {
    let fixture = Fixture::new();
    let source = fixture.folder("export");
    let valid = jpeg(&source, "a.jpg", 120);
    let original = fs::read(&valid).unwrap();
    let broken = source.join("broken.jpg");
    fs::write(&broken, b"corrupt").unwrap();

    let failed = apply(&source, None, "export", &[("a.jpg", 3), ("broken.jpg", 0)]).unwrap();
    assert_eq!(failed.failed_files, ["broken.jpg"]);
    assert!(failed.report_path.unwrap().is_file());
    assert!(failed.available_output.is_none());
    assert!(!failed.output_dir.exists());
    assert_eq!(fs::read_dir(&source).unwrap().count(), 2);
    assert_eq!(fs::read(valid).unwrap(), original);
    assert_eq!(fs::read(broken).unwrap(), b"corrupt");
}

#[test]
fn blocked_compact_manifest_replacement_preserves_the_published_set() {
    let fixture = Fixture::new();
    let source = fixture.folder("source");
    jpeg(&source, "a.jpg", 120);
    let output = apply(&source, None, "generate", &[("a.jpg", 3)])
        .unwrap()
        .output_dir;
    let path = notes(&output);
    let initial = fs::read(&path).unwrap();
    let note_guard = storage::read_file(&path).unwrap();

    let failure = apply(&source, None, "ratings", &[("a.jpg", 5)]).unwrap_err();
    assert!(failure.contains("LR_SELECTION_WRITE"), "{failure}");
    assert_eq!(fs::read(&path).unwrap(), initial);
    assert_eq!(fs::read_dir(&output).unwrap().count(), 2);

    drop(note_guard);
    apply(&source, None, "ratings", &[("a.jpg", 5)]).unwrap();
    assert_eq!(contents(&output)["files"]["a.jpg"]["rating"], 5);
    assert_eq!(fs::read_dir(&output).unwrap().count(), 2);
}

#[test]
fn refuses_to_mix_different_sources_or_adopt_a_foreign_destination() {
    let fixture = Fixture::new();
    let first = fixture.folder("first");
    let second = fixture.folder("second");
    let target = fixture.folder("target");
    for source in [&first, &second] {
        jpeg(source, "photo.jpg", 120);
    }
    let output = target.join(OUTPUT_DIRECTORY);
    fs::create_dir(&output).unwrap();
    let foreign = output.join("existing.webp");
    fs::write(&foreign, b"foreign").unwrap();
    assert!(apply(&first, Some(&target), "generate", &[("photo.jpg", 0)]).is_err());
    assert_eq!(fs::read(&foreign).unwrap(), b"foreign");
    fs::remove_file(foreign).unwrap();

    apply(&first, Some(&target), "generate", &[("photo.jpg", 0)]).unwrap();
    let previous = fs::read(notes(&output)).unwrap();
    assert!(apply(&second, Some(&target), "replace", &[("photo.jpg", 1)]).is_err());
    assert_eq!(fs::read(notes(&output)).unwrap(), previous);
    jpeg(&target, "original.jpg", 90);
    assert!(run(&target, 80, &AtomicBool::new(false), |_| {}).is_err());
}

#[test]
fn refuses_to_write_to_a_nested_or_nonexistent_destination_parent() {
    let fixture = Fixture::new();
    let source = fixture.folder("source");
    jpeg(&source, "photo.jpg", 200);
    let target = source.join("nested");
    fs::create_dir(&target).unwrap();
    for path in [&target, &fixture.0.join("absent")] {
        assert!(apply(&source, Some(path), "generate", &[("photo.jpg", 0)]).is_err());
        assert!(!path.join(OUTPUT_DIRECTORY).exists());
    }
}

#[test]
fn refuses_junctions_in_external_path_and_keeps_target_untouched() {
    let fixture = Fixture::new();
    let source = fixture.folder("source");
    let target = fixture.folder("target");
    let redirect = fixture.0.join("junction");
    let link = std::process::Command::new("cmd.exe")
        .args(["/C", "mklink", "/J"])
        .arg(&redirect)
        .arg(&target)
        .output()
        .unwrap();
    assert!(link.status.success(), "{link:?}");
    jpeg(&source, "photo.jpg", 210);
    assert!(apply(&source, Some(&redirect), "generate", &[("photo.jpg", 3)]).is_err());
    assert_eq!(fs::read_dir(target).unwrap().count(), 0);
}

#[test]
fn failed_replacement_of_notes_rolls_back_the_new_manifest_and_can_resume() {
    let fixture = Fixture::new();
    let source = fixture.folder("source");
    jpeg(&source, "old.jpg", 120);
    let output = legacy_generate(&source, &[("old.jpg", 3)]).output_dir;
    let old_notes = fs::read(notes(&output)).unwrap();
    jpeg(&source, "new.jpg", 135);
    let mut read_handle = None;
    let result = lightroom(
        &source,
        None,
        80,
        &[("new.jpg".into(), (5, true))].into(),
        "replace",
        &AtomicBool::new(false),
        |progress| {
            if progress.processed == progress.total {
                read_handle = Some(storage::read_file(&notes(&output)).unwrap());
            }
        },
    );
    assert!(result.unwrap_err().contains("LR_SELECTION_WRITE"));
    assert!(!output.join(manifest_name(2)).exists());
    assert_eq!(fs::read(notes(&output)).unwrap(), old_notes);
    drop(read_handle);
    let resumed = apply(&source, None, "replace", &[("new.jpg", 5)]).unwrap();
    assert_eq!((resumed.generated, resumed.skipped), (0, 2));
    assert_eq!(contents(&output)["files"]["new.jpg"]["selected"], true);
}

#[test]
fn a_second_process_cannot_change_annotations_while_the_session_is_locked() {
    let fixture = Fixture::new();
    let source = fixture.folder("source");
    jpeg(&source, "photo.jpg", 120);
    let output = apply(&source, None, "generate", &[("photo.jpg", 3)])
        .unwrap()
        .output_dir;
    let previous = fs::read(notes(&output)).unwrap();
    let _lock = storage::transient_lock(&output.join(".lightroom-write.lock")).unwrap();
    let result = apply(&source, None, "ratings", &[("photo.jpg", 5)]);
    assert!(result.unwrap_err().contains("KADR_SESSION_BUSY"));
    assert_eq!(fs::read(notes(&output)).unwrap(), previous);
}

#[test]
fn adds_annotations_to_an_existing_legacy_session_beside_its_manifest() {
    let fixture = Fixture::new();
    let source = fixture.folder("source");
    jpeg(&source, "photo.jpg", 120);
    let old = Directory::make(&source.join(PREVIOUS_OUTPUT_DIRECTORY)).unwrap();
    {
        let _lock = session_lock(&old).unwrap();
        publish_json(
            &old,
            SESSION_FILENAME,
            &Session {
                schema: SESSION_SCHEMA.into(),
                version: SESSION_VERSION,
                initial_quality: 73,
            },
        )
        .unwrap();
    }
    let original = run(&source, 80, &AtomicBool::new(false), |_| {}).unwrap();
    let result = apply(&source, None, "generate", &[("photo.jpg", 3)]).unwrap();
    assert_eq!(
        (result.quality, result.generated, result.skipped),
        (73, 0, 1)
    );
    assert_eq!(result.output_dir, original.output_dir);
    assert_eq!(contents(&old.path)["files"]["photo.jpg"]["rating"], 3);
    assert!(!source.join(OUTPUT_DIRECTORY).exists());
}

#[test]
fn neutral_folder_for_fresh_sets_and_reuse_previous_sets() {
    let fixture = Fixture::new();
    let source = fixture.folder("originals");
    jpeg(&source, "a.jpg", 5);
    let initial = legacy_generate(&source, &[("a.jpg", 4)]);
    assert_eq!(initial.output_dir, source.join(".previews-local"));
    let old = source.join(".hayfoto-previews-local");
    fs::rename(&initial.output_dir, &old).unwrap();
    let repeated = apply(&source, None, "generate", &[("a.jpg", 5)]).unwrap();
    assert_eq!(repeated.output_dir, old);
    assert_eq!(repeated.generated, 0);
    assert!(!source.join(".previews-local").exists());
}

#[test]
fn export_refuses_partial_or_aliased_results_before_creating_an_output() {
    let fixture = Fixture::new();
    let source = fixture.folder("export");
    jpeg(&source, "a.jpg", 80);
    jpeg(&source, "valid.jpg", 90);
    fs::create_dir(source.join("folder.jpg")).unwrap();
    for invalid in ["missing.jpg", "A.JPG", "folder.jpg"] {
        let error = apply(&source, None, "export", &[("valid.jpg", 1), (invalid, 3)]).unwrap_err();
        assert!(error.contains("LR_EXPORT_FILE_UNAVAILABLE"), "{error}");
        assert!(!source.join(OUTPUT_DIRECTORY).exists());
    }
}

#[test]
fn repeat_export_refreshes_ratings_for_the_same_set() {
    let fixture = Fixture::new();
    let source = fixture.folder("export");
    jpeg(&source, "a.jpg", 80);
    let output = apply(&source, None, "export", &[("a.jpg", 2)])
        .unwrap()
        .output_dir;
    let selection = contents(&output);
    let manifest: serde_json::Value = serde_json::from_slice(
        &fs::read(output.join(selection["manifest"].as_str().unwrap())).unwrap(),
    )
    .unwrap();
    let preview = output.join(manifest["files"]["a.jpg"]["preview"].as_str().unwrap());
    let webp = fs::read(&preview).unwrap();
    fs::write(source.join("unrelated.jpg"), b"broken JPEG").unwrap();

    let summary = apply(&source, None, "export", &[("a.jpg", 5)]).unwrap();
    assert_eq!(
        (
            summary.total,
            summary.generated,
            summary.skipped,
            summary.failed
        ),
        (1, 0, 1, 0)
    );
    let updated = contents(&output);
    assert_eq!(updated["manifest"], selection["manifest"]);
    assert_eq!(
        updated["files"],
        serde_json::json!({"a.jpg": {"selected": true, "rating": 5}})
    );
    let current: serde_json::Value =
        serde_json::from_slice(&fs::read(notes(&output)).unwrap()).unwrap();
    assert_eq!(current["files"], manifest["files"]);
    assert_eq!(fs::read(preview).unwrap(), webp);
    assert_eq!(fs::read_dir(output).unwrap().count(), 2);
}

#[test]
fn repeat_export_repairs_missing_and_corrupt_previews_without_overwriting_files() {
    let fixture = Fixture::new();
    let source = fixture.folder("export");
    jpeg(&source, "a.jpg", 80);
    jpeg(&source, "b.jpg", 120);
    jpeg(&source, "c.jpg", 180);
    let ratings = [("a.jpg", 5), ("b.jpg", 0), ("c.jpg", 2)];
    let output = apply(&source, None, "export", &ratings).unwrap().output_dir;
    let manifest: serde_json::Value =
        serde_json::from_slice(&fs::read(notes(&output)).unwrap()).unwrap();
    let path = |name| output.join(manifest["files"][name]["preview"].as_str().unwrap());
    let missing = path("a.jpg");
    let corrupt = path("b.jpg");
    let healthy = path("c.jpg");
    let original_healthy = fs::read(&healthy).unwrap();
    let mut broken = fs::read(&corrupt).unwrap();
    let last = broken.len() - 1;
    broken[last] ^= 0x80;
    fs::remove_file(&missing).unwrap();
    fs::write(&corrupt, &broken).unwrap();
    fs::write(output.join("foreign.txt"), b"keep me").unwrap();

    let repaired = apply(&source, None, "export", &ratings).unwrap();
    assert_eq!(
        (
            repaired.total,
            repaired.generated,
            repaired.skipped,
            repaired.failed
        ),
        (3, 2, 1, 0)
    );
    assert_eq!(fs::read(&corrupt).unwrap(), broken);
    assert_eq!(fs::read(&healthy).unwrap(), original_healthy);
    assert_eq!(fs::read(output.join("foreign.txt")).unwrap(), b"keep me");
    let repaired_manifest: serde_json::Value =
        serde_json::from_slice(&fs::read(notes(&output)).unwrap()).unwrap();
    assert_eq!(repaired_manifest["files"].as_object().unwrap().len(), 3);
    assert_eq!(repaired_manifest["lightroom"], manifest["lightroom"]);
    for row in repaired_manifest["files"].as_object().unwrap().values() {
        let contents = fs::read(output.join(row["preview"].as_str().unwrap())).unwrap();
        assert_eq!(&contents[8..12], b"WEBP");
        assert_eq!(row["sha256"], digest(&contents));
    }
}

#[test]
fn export_cannot_replace_another_saved_set_or_selection() {
    let fixture = Fixture::new();
    let source = fixture.folder("export");
    jpeg(&source, "a.jpg", 80);
    jpeg(&source, "b.jpg", 90);
    let output = apply(&source, None, "generate", &[("a.jpg", 2)])
        .unwrap()
        .output_dir;
    let saved = fs::read(notes(&output)).unwrap();
    let files: BTreeMap<_, _> = fs::read_dir(&output)
        .unwrap()
        .flatten()
        .filter(|entry| entry.file_type().unwrap().is_file())
        .map(|entry| (entry.path(), fs::read(entry.path()).unwrap()))
        .collect();
    for attempted in [&[("b.jpg", 5)][..], &[("a.jpg", 1), ("b.jpg", 5)][..]] {
        let error = apply(&source, None, "export", attempted).unwrap_err();
        assert!(error.contains("LR_EXPORT_SET_CONFLICT"), "{error}");
        assert_eq!(fs::read(notes(&output)).unwrap(), saved);
        assert!(!output.join(manifest_name(2)).exists());
        for (path, previous) in &files {
            assert_eq!(fs::read(path).unwrap(), *previous, "{path:?}");
        }
    }
}

#[test]
fn export_reports_full_progress_only_after_the_set_is_published() {
    let fixture = Fixture::new();
    let source = fixture.folder("export");
    jpeg(&source, "a.jpg", 80);
    let output = source.join(OUTPUT_DIRECTORY);
    let mut completed = 0;
    let summary = lightroom(
        &source,
        None,
        80,
        &[("a.jpg".into(), (1, true))].into(),
        "export",
        &AtomicBool::new(false),
        |progress| {
            if progress.processed == progress.total {
                completed += 1;
                let selection = contents(&output);
                assert!(
                    output
                        .join(selection["manifest"].as_str().unwrap())
                        .is_file()
                );
            }
        },
    )
    .unwrap();
    assert_eq!(completed, 1);
    assert!(summary.available_output.is_some());
}

#[test]
fn cancel_after_export_publish_still_verifies_and_reports_the_committed_result() {
    for corrupt in [false, true] {
        let fixture = Fixture::new();
        let source = fixture.folder("export");
        jpeg(&source, "a.jpg", 80);
        let output = source.join(OUTPUT_DIRECTORY);
        let cancel = AtomicBool::new(false);
        let mut completed = false;
        let result = lightroom(
            &source,
            None,
            80,
            &[("a.jpg".into(), (1, true))].into(),
            "export",
            &cancel,
            |progress| {
                if progress.processed == progress.total {
                    completed = true;
                } else if output.is_dir() && !cancel.swap(true, Ordering::Relaxed) && corrupt {
                    let index: serde_json::Value =
                        serde_json::from_slice(&fs::read(notes(&output)).unwrap()).unwrap();
                    let path = index["files"]["a.jpg"]["preview"].as_str().unwrap();
                    fs::write(output.join(path), b"corrupt").unwrap();
                }
            },
        );
        assert!(cancel.load(Ordering::Relaxed));
        if corrupt {
            assert!(result.unwrap_err().contains("LR_OUTPUT_UNVERIFIED"));
            assert!(!completed);
        } else {
            let summary = result.unwrap();
            assert!(!summary.cancelled && completed && summary.available_output.is_some());
        }
    }
}

#[test]
fn export_detects_a_changed_webp_after_publishing_the_final_folder() {
    let fixture = Fixture::new();
    let source = fixture.folder("export");
    jpeg(&source, "a.jpg", 80);
    let output = source.join(OUTPUT_DIRECTORY);
    let mut changed = false;
    let mut completed = false;
    let result = lightroom(
        &source,
        None,
        80,
        &[("a.jpg".into(), (1, true))].into(),
        "export",
        &AtomicBool::new(false),
        |progress| {
            if progress.processed == progress.total {
                completed = true;
            } else if output.is_dir() && !changed {
                let manifest: serde_json::Value =
                    serde_json::from_slice(&fs::read(notes(&output)).unwrap()).unwrap();
                let preview = output.join(manifest["files"]["a.jpg"]["preview"].as_str().unwrap());
                fs::write(preview, b"corrupt").unwrap();
                changed = true;
            }
        },
    );
    assert!(
        changed,
        "the final folder was never available for verification before success"
    );
    assert!(!completed);
    assert!(result.unwrap_err().contains("LR_OUTPUT_UNVERIFIED"));
}

#[test]
fn export_cannot_replace_saved_set_when_a_same_named_original_changes() {
    let fixture = Fixture::new();
    let source = fixture.folder("export");
    jpeg(&source, "a.jpg", 80);
    let output = apply(&source, None, "export", &[("a.jpg", 2)])
        .unwrap()
        .output_dir;
    let old_selection = fs::read(notes(&output)).unwrap();
    let manifest_path = output.join(manifest_name(1));
    let old_manifest_bytes = fs::read(&manifest_path).unwrap();
    let old_manifest: serde_json::Value = serde_json::from_slice(&old_manifest_bytes).unwrap();
    let old_preview = output.join(old_manifest["files"]["a.jpg"]["preview"].as_str().unwrap());
    let old_webp = fs::read(&old_preview).unwrap();
    jpeg(&source, "a.jpg", 230);

    let error = apply(&source, None, "export", &[("a.jpg", 5)]).unwrap_err();
    assert!(error.contains("LR_EXPORT_SET_CONFLICT"), "{error}");
    assert_eq!(fs::read(notes(&output)).unwrap(), old_selection);
    assert_eq!(fs::read(&manifest_path).unwrap(), old_manifest_bytes);
    assert!(!output.join(manifest_name(2)).exists());
    assert_eq!(fs::read(old_preview).unwrap(), old_webp);
}

#[test]
fn export_cannot_inherit_the_quality_of_a_saved_set() {
    let fixture = Fixture::new();
    let source = fixture.folder("export");
    jpeg(&source, "a.jpg", 80);
    let old = lightroom(
        &source,
        None,
        73,
        &[("a.jpg".into(), (1, true))].into(),
        "generate",
        &AtomicBool::new(false),
        |_| {},
    )
    .unwrap();
    assert_eq!(old.quality, 73);
    let saved = fs::read(notes(&old.output_dir)).unwrap();

    let error = apply(&source, None, "export", &[("a.jpg", 5)]).unwrap_err();
    assert!(error.contains("LR_EXPORT_SET_CONFLICT"), "{error}");
    assert_eq!(fs::read(notes(&old.output_dir)).unwrap(), saved);
    assert!(!old.output_dir.join(manifest_name(2)).exists());
}

#[test]
fn cancelled_generation_does_not_publish_a_set_or_lock_its_quality() {
    let fixture = Fixture::new();
    let source = fixture.folder("export");
    jpeg(&source, "a.jpg", 80);
    let cancel = AtomicBool::new(false);
    let old = lightroom(
        &source,
        None,
        73,
        &[("a.jpg".into(), (1, true))].into(),
        "generate",
        &cancel,
        |_| cancel.store(true, Ordering::Relaxed),
    )
    .unwrap();
    assert!(old.cancelled);
    assert_eq!(old.quality, 73);

    assert!(!old.output_dir.exists());
    assert_eq!(fs::read_dir(&source).unwrap().count(), 1);
    let retry = apply(&source, None, "export", &[("a.jpg", 5)]).unwrap();
    assert_eq!(retry.quality, 80);
    assert!(notes(&retry.output_dir).is_file());
}

#[test]
fn guarded_source_cannot_publish_a_replacement_after_confirmation() {
    let fixture = Fixture::new();
    let source = fixture.folder("originals");
    let cancel = AtomicBool::new(false);
    let metrics = Metrics::default();
    let generate = |approval: &str, emit: &mut dyn FnMut(Progress)| {
        source_folder_export(
            SourceFolderRequest {
                source_guard: Some(approval),
                folder: &source,
                preview_directory: None,
                quality: 80,
                full_snapshot: false,
                photos: BTreeMap::new(),
                ai_source: None,
            },
            &cancel,
            &metrics,
            emit,
        )
    };
    jpeg(&source, "a.jpg", 80);
    let output = generate("check", &mut |_| {}).unwrap().output_dir;
    let original = fs::read(notes(&output)).unwrap();
    jpeg(&source, "b.jpg", 110);
    let review = generate("check", &mut |_| {}).unwrap().review.unwrap();
    let mut changed = false;
    let error = generate(&review.token, &mut |_| {
        if !changed {
            changed = true;
            jpeg(&source, "b.jpg", 245);
        }
    })
    .unwrap_err();
    assert!(
        changed && error.contains("LR_SOURCE_REVIEW_STALE"),
        "{error}"
    );
    assert_eq!(fs::read(notes(&output)).unwrap(), original);
    assert_eq!(fs::read_dir(&output).unwrap().count(), 2);
}

#[test]
fn cancelled_source_update_removes_only_new_previews_owned_by_the_job() {
    let fixture = Fixture::new();
    let source = fixture.folder("originals");
    let cancel = AtomicBool::new(false);
    let metrics = Metrics::default();
    let generate = |preview_directory, emit: &mut dyn FnMut(Progress)| {
        source_folder_export(
            SourceFolderRequest {
                source_guard: None,
                folder: &source,
                preview_directory,
                quality: 80,
                full_snapshot: false,
                photos: BTreeMap::new(),
                ai_source: None,
            },
            &cancel,
            &metrics,
            emit,
        )
        .unwrap()
    };

    jpeg(&source, "a-published.jpg", 80);
    let output = generate(None, &mut |_| {}).output_dir;
    for (name, red) in [
        ("b-existing.jpg", 85),
        ("c-replaced.jpg", 90),
        ("d-owned.jpg", 95),
        ("e-unprocessed.jpg", 100),
    ] {
        jpeg(&source, name, red);
    }

    let sample = generate(Some(".previews-local-sample"), &mut |_| {}).output_dir;
    let sample_index: serde_json::Value =
        serde_json::from_slice(&fs::read(notes(&sample)).unwrap()).unwrap();
    let preview = |name: &str| sample_index["files"][name]["preview"].as_str().unwrap();
    let existing = preview("b-existing.jpg");
    fs::copy(sample.join(existing), output.join(existing)).unwrap();
    fs::write(output.join("foreign.txt"), b"foreign").unwrap();
    let snapshot = || {
        fs::read_dir(&output)
            .unwrap()
            .map(|entry| {
                let path = entry.unwrap().path();
                (
                    path.file_name().unwrap().to_owned(),
                    fs::read(path).unwrap(),
                )
            })
            .collect::<BTreeMap<_, _>>()
    };
    let mut before = snapshot();

    let replaced = preview("c-replaced.jpg");
    let displaced = fixture.0.join("displaced.webp");
    let result = generate(None, &mut |progress| match progress.current.as_deref() {
        Some("c-replaced.jpg") => {
            fs::rename(output.join(replaced), &displaced).unwrap();
            fs::write(output.join(replaced), b"replacement").unwrap();
        }
        Some("d-owned.jpg") => cancel.store(true, Ordering::Relaxed),
        _ => {}
    });

    assert!(result.cancelled);
    assert!(displaced.is_file());
    before.insert(replaced.into(), b"replacement".to_vec());
    let after = snapshot();
    assert_eq!(
        after.keys().collect::<Vec<_>>(),
        before.keys().collect::<Vec<_>>()
    );
    assert_eq!(after, before);

    cancel.store(false, Ordering::Relaxed);
    let retry = generate(None, &mut |_| {});
    assert!(retry.available_output.is_some());
    let index: serde_json::Value =
        serde_json::from_slice(&fs::read(notes(&output)).unwrap()).unwrap();
    assert_eq!(index["files"].as_object().unwrap().len(), 5);
    for entry in index["files"].as_object().unwrap().values() {
        assert!(output.join(entry["preview"].as_str().unwrap()).is_file());
    }
    assert_eq!(fs::read(output.join(replaced)).unwrap(), b"replacement");
}
