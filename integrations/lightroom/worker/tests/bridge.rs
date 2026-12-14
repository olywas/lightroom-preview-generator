use serde_json::{Value, json};
use std::fs;
use std::process::Command;

const ID: &str = "92ad0bb9-1428-468a-8be3-8321879ad9c9";
fn call(job: Value) -> Vec<String> {
    let dir = tempfile::tempdir().unwrap();
    let prefix = format!("preview-{ID}");
    let input = dir.path().join(format!("{prefix}.json"));
    fs::write(&input, job.to_string()).unwrap();
    let _ = Command::new(env!("CARGO_BIN_EXE_PreviewGeneratorWorker"))
        .env("TEMP", dir.path())
        .env("TMP", dir.path())
        .env("LOCALAPPDATA", dir.path())
        .args(["--job", ID])
        .status()
        .unwrap();
    let path = dir.path().join(format!("{prefix}.result"));
    assert!(path.exists(), "missing result");
    assert!(!input.exists(), "private job not consumed");
    fs::read_to_string(path)
        .unwrap()
        .split('\n')
        .take(6)
        .map(str::to_string)
        .collect()
}
#[test]
fn rejects_duplicate_and_invalid_input() {
    for photos in [
        json!([{"name":"a.cr3","selected":true,"rating":1},{"name":"A.cr3","selected":true,"rating":0}]),
        json!([{"name":"../foo.cr3","selected":true,"rating":1}]),
        json!([{"name":"a.cr3","selected":true,"rating":6}]),
        json!([]),
    ] {
        let reply = call(
            json!({"version":1,"lang":"en","mode":"generate","folder":"C:\\input","photos":photos}),
        );
        assert_eq!(reply[0], "ERROR");
        assert_eq!(reply[1], "LR_JOB_SELECTION");
        assert!(reply[2].contains(ID));
    }
}
#[test]
fn rejects_unknown_job_version() {
    let r = call(json!({"version":7,"lang":"pl","mode":"generate"}));
    assert_eq!(r[1], "LR_JOB_FORMAT");
}
#[test]
fn verification_requires_matching_release() {
    let r = call(json!({"version":1,"lang":"en","mode":"install","release":"bad"}));
    assert_eq!(r[1], "LR_UPDATE_RELEASE");
}
#[test]
fn round_trip_including_separate_destination() {
    let root = tempfile::tempdir().unwrap();
    let source = root.path().join("sesja żółta");
    let dest = root.path().join("output");
    for d in [&source, &dest] {
        fs::create_dir(d).unwrap();
    }
    for name in ["Łąka.jpg", "kadr2.jpg", "kadr3.jpg"] {
        fs::write(
            source.join(name),
            include_bytes!("../../../../tests/fixtures/gradient-landscape.jpg"),
        )
        .unwrap();
    }
    let job = json!({"version":1,"mode":"generate","quality":80,"lang":"pl","folder":source,
            "destination":dest,"photos":[{"name":"Łąka.jpg","selected":true,"rating":4},{"name":"kadr3.jpg","rating":5,"selected":false}]});
    let result = call(job.clone());
    assert_eq!(result[0], "OK", "{result:?}");
    assert!(!source.join(".previews-local").exists());
    let json = fs::read(dest.join(".previews-local/lightroom-selection.json")).unwrap();
    let val: Value = serde_json::from_slice(&json).unwrap();
    assert_eq!(val["files"]["Łąka.jpg"]["rating"], 4);
    assert_eq!(val["files"]["kadr3.jpg"]["rating"], 5);
    assert_eq!(val["files"]["kadr3.jpg"]["selected"], false);
    assert_eq!(val["files"]["kadr2.jpg"]["selected"], false);
    assert!(val["files"]["kadr2.jpg"]["rating"].is_null());
    let mut refresh = job;
    refresh["mode"] = json!("ratings");
    let result = call(refresh.clone());
    assert_eq!(result[0], "OK", "{result:?}");
    assert!(result[2].contains("Liczba odświeżonych ocen: 2"));
    fs::copy(source.join("Łąka.jpg"), source.join("nowy.jpg")).unwrap();
    refresh["mode"] = json!("replace");
    let result = call(refresh);
    assert_eq!(result[0], "OK", "{result:?}");
    assert!(result[2].contains("Zastąpiono selekcję"));
    assert!(result[2].contains("Utworzono: 1"));
}

#[test]
fn missing_update_program_reports_component_without_exposing_paths() {
    let dir = tempfile::tempdir().unwrap();
    let exe = dir.path().join("PreviewGeneratorWorker.exe");
    fs::copy(env!("CARGO_BIN_EXE_PreviewGeneratorWorker"), &exe).unwrap();
    let updates = dir.path().join("updates");
    fs::create_dir(&updates).unwrap();
    fs::write(
        updates.join("Release.json"),
        json!({
            "installedVersion": "0.1.2",
            "feedUrl": "https://example.invalid/latest.p7m",
            "deliveryMode": "download",
            "manifestSignerSha256": ["b".repeat(64)],
            "installerSignerSha256": []
        })
        .to_string(),
    )
    .unwrap();
    let prefix = dir.path().join(format!("preview-{ID}"));
    fs::write(
        prefix.with_extension("json"),
        r#"{"mode":"check","version":1,"lang":"en"}"#,
    )
    .unwrap();
    let status = Command::new(exe)
        .env("TEMP", dir.path())
        .env("TMP", dir.path())
        .env("LOCALAPPDATA", dir.path())
        .env("PSExecutionPolicyPreference", "Restricted")
        .args(["--job", ID])
        .status()
        .unwrap();
    assert_eq!(status.code(), Some(1));
    let reply = fs::read_to_string(prefix.with_extension("result")).unwrap();
    let lines: Vec<_> = reply.lines().collect();
    assert_eq!(lines[1], "LR_UPDATE_COMPONENT_MISSING");
    assert!(lines[2].contains(ID));
    let report = fs::read_to_string(lines[4]).unwrap();
    let details: Value = serde_json::from_str(&report).unwrap();
    assert_eq!(details["event_id"], ID);
    assert_eq!(details["code"], lines[1]);
    assert!(!report.contains("example.invalid"));
    assert!(!report.contains("Users"));
}
