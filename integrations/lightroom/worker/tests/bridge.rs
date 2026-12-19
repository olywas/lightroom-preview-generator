use serde_json::{Value, json};
use std::io::Read;
use std::os::windows::fs::OpenOptionsExt;
use std::process::Command;
use std::time::{Duration, Instant};
use std::{
    env, fs,
    path::{Path, PathBuf},
};
use windows_sys::Win32::Storage::FileSystem::FILE_SHARE_READ;

const ID: &str = "92ad0bb9-1428-468a-8be3-8321879ad9c9";
fn call(job: Value) -> Vec<String> {
    let dir = tempfile::tempdir().unwrap();
    call_in(dir.path(), ID, job)
}

fn call_in(profile: &Path, id: &str, job: Value) -> Vec<String> {
    let prefix = format!("preview-{id}");
    let input = profile.join(format!("{prefix}.json"));
    fs::write(&input, job.to_string()).unwrap();
    let _ = worker_command(profile, id).status().unwrap();
    let path = profile.join(format!("{prefix}.result"));
    assert!(path.exists(), "missing result");
    assert!(!input.exists(), "private job not consumed");
    fs::read_to_string(path)
        .unwrap()
        .split('\n')
        .take(6)
        .map(str::to_string)
        .collect()
}

fn worker_command(profile: &Path, id: &str) -> Command {
    let mut command = Command::new(env!("CARGO_BIN_EXE_PreviewGeneratorWorker"));
    command
        .env("TEMP", profile)
        .env("TMP", profile)
        .env("LOCALAPPDATA", profile)
        .args(["--job", id]);
    command
}

#[test]
fn diagnostics_exports_only_technical_fields_and_keeps_a_bounded_history() {
    let profile = tempfile::tempdir().unwrap();
    let logs = profile.path().join("PreviewGenerator/Logs");
    fs::create_dir_all(&logs).unwrap();
    let report = |key: &str| {
        let process = Command::new(env!("CARGO_BIN_EXE_PreviewGeneratorWorker"))
            .env("TEMP", profile.path())
            .env("TMP", profile.path())
            .env("LOCALAPPDATA", profile.path())
            .args(["--diagnostics", key])
            .status()
            .unwrap();
        assert!(process.success(), "diagnostics exit {:?}", process.code());
        let reply =
            fs::read_to_string(profile.path().join(format!("preview-{key}.result"))).unwrap();
        let lines: Vec<_> = reply.lines().collect();
        assert_eq!(lines.len(), 5);
        assert_eq!(lines[1], "LR_DIAGNOSTICS_REPORT_READY");
        let path = profile
            .path()
            .join(format!("PreviewGenerator/Reports/diagnostics-{key}.json"));
        assert_eq!(Path::new(lines[4]), path);
        let text = fs::read_to_string(path).unwrap();
        assert!(!text.contains("private-client"));
        serde_json::from_str::<Value>(&text).unwrap()
    };
    assert_eq!(report(ID)["events"], json!([]));
    let original = json!({"component":"PreviewGeneratorWorker","job_id":ID,"event_id":ID,
        "version":"1.8.15","stage":"source_folder","status":"ERROR","unix_time":1789000001,
        "code":"LR_JOB_INCOMPLETE","input":"private-client.jpg",
        "counts":{"failed":486,"decode_workers":6,"verify_workers":4,"private-client":44},
        "errors":[{"operation":"rename_output","code":"KADR_OUTPUT_WRITE","os_code":32,"count":486,"message":"private-client"}],
        "phases":{"write_webp":{"failures":486,"path":"private-client"}}});
    fs::write(logs.join(format!("job-{ID}.json")), original.to_string()).unwrap();
    let live = json!({"component":"PreviewGeneratorWorker","status":"RUNNING","job_id":ID,"event_id":ID,
        "stage":"source_folder","unix_time":1789000002,"active_ms":{"rename_output":2000,"private-client":1},
        "counts":{"decode_workers":"private-client.jpg","verify_workers":[4]}});
    fs::write(logs.join(format!("running-{ID}.json")), live.to_string()).unwrap();
    let lua = json!({"component":"PreviewGeneratorLightroom","code":"LR_WORKER_STARTED","stage":"worker",
        "version":"1.8.7","event_id":ID,"unix_time":1789000000,"file":"private-client"});
    fs::write(
        logs.join("lightroom-1789000000.jsonl"),
        format!("{lua}\npartial"),
    )
    .unwrap();
    fs::write(logs.join("unrelated.json"), "private-client").unwrap();
    let legacy_id = "0bdb6878-6ab7-4838-9716-2a7f0250a23f";
    let legacy = json!({"component":"PreviewGeneratorWorker","job_id":legacy_id,"event_id":null,
        "version":"0.1.1","stage":"check","code":"LR_UPDATE_CLIENT","unix_time":1789000003,
        "detail":"private-client"});
    fs::write(
        logs.join(format!("job-{legacy_id}.json")),
        legacy.to_string(),
    )
    .unwrap();
    fs::write(
        logs.join("job-00000000-0000-0000-0000-000000000000.json"),
        legacy.to_string(),
    )
    .unwrap();
    let reports = profile.path().join("PreviewGenerator/Reports");
    let foreign = reports.join("diagnostics-00000000-0000-0000-0000-000000000000.json");
    fs::write(&foreign, "private-client").unwrap();
    for i in 1..=7 {
        let data = report(&format!("0637fb3b-8dee-45e8-b2e1-{i:012}"));
        assert_eq!(data["events"].as_array().unwrap().len(), 4);
        assert_eq!(data["events"][3]["code"], "LR_UPDATE_CLIENT");
        assert_eq!(data["events"][3]["job_id"], legacy_id);
        assert_eq!(data["events"][3]["status"], "ERROR");
        assert_eq!(data["events"][0]["code"], "LR_WORKER_STARTED");
        assert_eq!(data["events"][1]["errors"][0]["os_code"], 32);
        assert_eq!(data["last_worker_error"]["code"], "LR_UPDATE_CLIENT");
        assert_eq!(data["events"][2]["active_ms"]["rename_output"], 2000);
        assert_eq!(
            data["events"][1]["counts"],
            json!({"failed":486,"decode_workers":6,"verify_workers":4})
        );
        assert_eq!(data["events"][2]["counts"], json!({}));
        assert_eq!(data["events"][1]["phases"]["write_webp"]["failures"], 486);
    }
    assert!(foreign.exists());
    assert_eq!(fs::read_dir(reports).unwrap().count(), 7);
}

fn lightroom_diagnostics(log_rows: &[Value]) -> Value {
    diagnostics_with_worker(
        log_rows,
        &[(
            "job",
            json!({
                "component":"PreviewGeneratorWorker", "job_id":ID, "event_id":ID,
                "stage":"source_folder", "code":"LR_JOB_INCOMPLETE", "status":"ERROR", "unix_time":1
            }),
        )],
    )
}

fn diagnostics_with_worker(log_rows: &[Value], workers: &[(&str, Value)]) -> Value {
    let profile = tempfile::tempdir().unwrap();
    let logs = profile.path().join("PreviewGenerator/Logs");
    fs::create_dir_all(&logs).unwrap();
    for (prefix, row) in workers {
        let id = row["job_id"].as_str().unwrap();
        fs::write(logs.join(format!("{prefix}-{id}.json")), row.to_string()).unwrap();
    }
    let lua_log: String = log_rows.iter().map(|row| format!("{row}\n")).collect();
    fs::write(logs.join("lightroom-1789000000.jsonl"), lua_log).unwrap();
    let process = Command::new(env!("CARGO_BIN_EXE_PreviewGeneratorWorker"))
        .env("TEMP", profile.path())
        .env("TMP", profile.path())
        .env("LOCALAPPDATA", profile.path())
        .args(["--diagnostics", ID])
        .status()
        .unwrap();
    assert!(process.success(), "diagnostics exit {:?}", process.code());
    let report = profile
        .path()
        .join(format!("PreviewGenerator/Reports/diagnostics-{ID}.json"));
    serde_json::from_slice(&fs::read(report).unwrap()).unwrap()
}

#[test]
fn diagnostics_distinguishes_report_directory_lock_and_existing_report() {
    for (name, expected) in [
        ("Logs", "LR_DIAGNOSTICS_LOG_DIRECTORY_FAILED"),
        ("Reports", "LR_DIAGNOSTICS_REPORT_DIRECTORY_FAILED"),
        ("Reports/.report.lock", "LR_DIAGNOSTICS_REPORT_LOCK_FAILED"),
        (
            "Reports/diagnostics-92ad0bb9-1428-468a-8be3-8321879ad9c9.json",
            "LR_DIAGNOSTICS_REPORT_CREATE_FAILED",
        ),
    ] {
        let profile = tempfile::tempdir().unwrap();
        let dir = profile.path();
        let foreign = dir.join("PreviewGenerator").join(name);
        fs::create_dir_all(foreign.parent().unwrap()).unwrap();
        fs::write(&foreign, b"foreign").unwrap();
        let status = Command::new(env!("CARGO_BIN_EXE_PreviewGeneratorWorker"))
            .env("TEMP", dir)
            .env("TMP", dir)
            .env("LOCALAPPDATA", dir)
            .args(["--diagnostics", ID])
            .status()
            .unwrap();
        assert_eq!(status.code(), Some(1));
        let result = fs::read_to_string(dir.join(format!("preview-{ID}.result"))).unwrap();
        assert_eq!(result.lines().nth(1), Some(expected));
        assert!(result.contains(ID));
        assert_eq!(fs::read(foreign).unwrap(), b"foreign");
        if name != "Logs" {
            let log: Value = serde_json::from_slice(
                &fs::read(dir.join(format!("PreviewGenerator/Logs/job-{ID}.json"))).unwrap(),
            )
            .unwrap();
            assert_eq!(log["communication_details"][0]["role"], "report");
            assert_eq!(log["communication_details"][0]["code"], expected);
        }
    }
}

#[test]
fn diagnostics_log_failure_does_not_replace_the_original_failure() {
    let profile = tempfile::tempdir().unwrap();
    let file = profile
        .path()
        .join(format!("PreviewGenerator/Logs/job-{ID}.json"));
    fs::create_dir_all(file.parent().unwrap()).unwrap();
    fs::write(&file, b"foreign").unwrap();
    let reply = call_in(
        profile.path(),
        ID,
        json!({"version":0,"lang":"en","mode":"export"}),
    );
    assert_eq!(reply[1], "LR_JOB_FORMAT");
    assert!(reply[2].contains("LR_LOG_JOB_CREATE_FAILED"));
    assert!(reply[2].contains("Win32"));
    assert!(reply[2].contains(ID));
    assert_eq!(fs::read(file).unwrap(), b"foreign");
}

#[test]
fn diagnostics_same_second_preserves_the_latest_lua_failure_and_probe_cause() {
    let first = "12ad0bb9-1428-468a-8be3-8321879ad9c9";
    let e = |id, stage, code, counts| {
        json!({"event_id":id,"unix_time":100,
        "component":"PreviewGeneratorLightroom","code":code,"stage":stage,"counts":counts})
    };
    let report = diagnostics_with_worker(
        &[
            e(
                first,
                "export",
                "LR_SELECTION_EMPTY",
                json!({"exportFailed":1}),
            ),
            e(
                ID,
                "worker",
                "LR_WORKER_PROBE_JSON_FAILED",
                json!({"sdkReason":2,"idleMs":2345}),
            ),
            e(
                ID,
                "export",
                "LR_WORKER_UNEXPECTED",
                json!({"exportFailed":1}),
            ),
        ],
        &[],
    );
    let latest = &report["last_export"];
    assert_eq!(latest["event_id"], ID);
    assert_eq!(latest["cause_code"], "LR_WORKER_PROBE_JSON_FAILED");
    assert_eq!(latest["sdk_reason"], "Odmowa dostępu.");
    assert_eq!(latest["slowest_check"]["duration_ms"], 2345);
    assert_eq!(report["last_incident"], *latest);
}

#[test]
fn diagnostics_bounded_report_starts_with_headlines_and_excludes_expired_failures() {
    let profile = tempfile::tempdir().unwrap();
    let logs = profile.path().join("PreviewGenerator/Logs");
    fs::create_dir_all(&logs).unwrap();
    let mut row = json!({"component":"PreviewGeneratorLightroom","stage":"export","code":"LR_JOB_DONE",
        "event_id":ID,"version":env!("CARGO_PKG_VERSION"),"unix_time":2,"lightroom_version":"16.0.1",
        "counts":{"sourceUnc":1,"targetUnc":1,"sourceDepth":5,"targetDepth":6,
        "sessionPhotoCount":400,"catalogCount":401,"selectedCount":300}});
    for i in 1..=64 {
        row["unix_time"] = i.into();
        let body = format!("{row}\n").repeat(150);
        assert!(body.len() < 65536);
        fs::write(logs.join(format!("lightroom-{i}.jsonl")), body).unwrap();
    }
    row["unix_time"] = 0.into();
    row["code"] = "LR_SELECTION_EMPTY".into();
    fs::write(logs.join("lightroom-0.jsonl"), format!("{row}\n")).unwrap();
    let ok = Command::new(env!("CARGO_BIN_EXE_PreviewGeneratorWorker"))
        .env("TEMP", profile.path())
        .env("TMP", profile.path())
        .env("LOCALAPPDATA", profile.path())
        .args(["--diagnostics", ID])
        .status()
        .unwrap();
    assert!(ok.success());
    let text = fs::read_to_string(
        profile
            .path()
            .join(format!("PreviewGenerator/Reports/diagnostics-{ID}.json")),
    )
    .unwrap();
    let report: Value = serde_json::from_str(&text).unwrap();
    assert!(text.len() <= 4 * 1024 * 1024);
    assert!(report["skipped"].as_u64().unwrap() > 0);
    assert!(report["last_incident"].is_null());
    assert_eq!(report["statistics"]["exports"]["completed"], 1);
    assert!(text.find("\"last_export\"").unwrap() < text.find("\"events\"").unwrap());
}

#[test]
fn diagnostics_real_job_read_failure_is_distinct_from_invalid_json_and_result_collision() {
    let profile = tempfile::tempdir().unwrap();
    let logs = profile.path().join("PreviewGenerator/Logs");
    let other = "82ad0bb9-1428-468a-8be3-8321879ad9c9";
    let bad = "72ad0bb9-1428-468a-8be3-8321879ad9c9";
    let path = |id, ext| profile.path().join(format!("preview-{id}.{ext}"));
    fs::write(path(other, "result"), b"foreign").unwrap();
    fs::write(path(bad, "json"), b"not-json").unwrap();
    for id in [ID, other, bad] {
        assert!(
            !worker_command(profile.path(), id)
                .status()
                .unwrap()
                .success()
        );
    }
    assert_eq!(fs::read(path(other, "result")).unwrap(), b"foreign");
    let raw = |prefix, id| -> Value {
        serde_json::from_slice(&fs::read(logs.join(format!("{prefix}-{id}.json"))).unwrap())
            .unwrap()
    };
    let reserve = raw("transport", other);
    assert_eq!(reserve["code"], "LR_RESULT_RESERVE_FAILED");
    assert_eq!(
        reserve["communication_details"][0]["reason"],
        "already_exists"
    );
    let read = raw("job", ID);
    assert_eq!(read["communication_details"][0]["operation"], "open");
    assert_eq!(read["code"], "LR_JOB_READ_FAILED");
    assert_eq!(raw("job", bad)["code"], "LR_JOB_FORMAT");
    let marker = json!({"unix_time":1,"component":"PreviewGeneratorLightroom",
        "event_id":other,"stage":"export","code":"LR_EXPORT_STARTED"});
    let report = diagnostics_with_worker(&[marker], &[("transport", reserve)]);
    let error = &report["last_incident"];
    assert_eq!(error["role"], "result");
    assert_eq!(error["operation"], "create");
    assert_eq!(error["reason"], "already_exists");
    assert!(error["next_step"].as_str().unwrap().contains("TEMP"));
}

#[test]
fn diagnostics_does_not_confuse_stale_ticket_failure_recovery_and_slow_cancellation() {
    let second = "82ad0bb9-1428-468a-8be3-8321879ad9c9";
    let event = |id, time, stage, code, counts| {
        json!({"component":"PreviewGeneratorLightroom",
        "event_id":id,"unix_time":time,"stage":stage,"code":code,"counts":counts})
    };
    let report = diagnostics_with_worker(
        &[
            event(
                ID,
                1,
                "export",
                "LR_EXPORT_SOURCE_TICKET_PENDING",
                json!({}),
            ),
            event(ID, 2, "export", "LR_EXPORT_SOURCE_REVERIFIED", json!({})),
            event(
                ID,
                3,
                "export",
                "LR_EXPORT_SOURCE_DISK_MEMBERS_CHANGED",
                json!({"exportFailed":1}),
            ),
            event(
                ID,
                3,
                "export",
                "LR_EXPORT_SOURCE_CHANGED",
                json!({"exportFailed":1}),
            ),
            event(second, 4, "export", "LR_EXPORT_STARTED", json!({})),
            event(
                second,
                5,
                "worker",
                "LR_WORKER_TEMP_PATH_KEY_STARTED",
                json!({}),
            ),
            event(
                second,
                124,
                "worker",
                "LR_WORKER_TEMP_PATH_KEY_DONE",
                json!({"idleMs":119123}),
            ),
            event(
                second,
                124,
                "worker",
                "LR_WORKER_PREFLIGHT_CANCELLED",
                json!({}),
            ),
            event(second, 124, "export", "LR_EXPORT_CANCELED", json!({})),
        ],
        &[],
    );
    let error = &report["last_incident"];
    assert_eq!(error["code"], "LR_EXPORT_SOURCE_CHANGED");
    assert_eq!(error["cause_code"], "LR_EXPORT_SOURCE_DISK_MEMBERS_CHANGED");
    assert!(
        error["explanation"]
            .as_str()
            .unwrap()
            .contains("oryginałów")
    );
    let latest = &report["last_export"];
    assert_eq!(latest["status"], "cancelled");
    assert_eq!(latest["cancel_stage"], "preflight");
    assert_eq!(latest["max_gap_seconds"], 119);
    assert_eq!(latest["slowest_check"]["duration_ms"], 119123);
    assert_eq!(report["statistics"]["exports"]["failed"], 1);
}

#[test]
fn diagnostics_correlates_interleaved_exports_without_inventing_a_windows_error() {
    let b = "82ad0bb9-1428-468a-8be3-8321879ad9c9";
    let c = "72ad0bb9-1428-468a-8be3-8321879ad9c9";
    let d = "62ad0bb9-1428-468a-8be3-8321879ad9c9";
    let row = |id, time: u64, stage, code, counts| {
        json!({
            "component":"PreviewGeneratorLightroom","event_id":id,"unix_time":time/1000,
            "unix_ms":time,"stage":stage,"code":code,"version":env!("CARGO_PKG_VERSION"),"lightroom_version":"15.1","counts":counts
        })
    };
    let report = diagnostics_with_worker(
        &[
            row(b, 1000, "export", "LR_EXPORT_STARTED", json!({})),
            row(
                b,
                1001,
                "export",
                "LR_EXPORT_SOURCE_TICKET_PENDING",
                json!({}),
            ),
            row(b, 1002, "export", "LR_EXPORT_SOURCE_REVERIFIED", json!({})),
            row(ID, 1100, "export", "LR_EXPORT_STARTED", json!({})),
            row(
                ID,
                120100,
                "worker",
                "LR_WORKER_TEMP_FILE_FLUSH_FAILED",
                json!({
                    "ioRole":1,"ioOperation":3,"ioFailureKind":1,"ioOperationMs":52,"luaErrno":32,
                    "previousWorkerLogMs":301,"private":"C:/private-source"
                }),
            ),
            row(
                c,
                120105,
                "worker",
                "LR_WORKER_TEMP_FILE_CLOSE_FAILED",
                json!({"ioRole":2,"luaErrno":5}),
            ),
            row(
                ID,
                120110,
                "export",
                "LR_WORKER_JOB_WRITE_FAILED",
                json!({"exportFailed":1}),
            ),
            row(b, 120109, "export", "LR_JOB_DONE", json!({})),
            row(
                c,
                120200,
                "export",
                "LR_JOB_CANCELLED",
                json!({"exportFailed":1}),
            ),
            row(d, 120205, "export", "LR_EXPORT_STARTED", json!({})),
            row(
                d,
                120300,
                "worker",
                "LR_WORKER_TEMP_PATH_KEY_STARTED",
                json!({
                    "ioRole":9,"ioOperation":0,"ioFailureKind":5,"ioOperationMs":-2,"luaErrno":"private-source"
                }),
            ),
            row(
                ID,
                120400,
                "diagnostics",
                "LR_DIAGNOSTICS_WRITE_FAILED",
                json!({"ioRole":3,"diagnosticLogFailures":2}),
            ),
        ],
        &[],
    );
    let stats = &report["statistics"];
    assert_eq!(
        stats["exports"],
        json!({"total":4,"failed":1,"completed":1,"cancelled":1,"without_result":1})
    );
    assert_eq!(stats["source_recoveries"], 1);
    assert_eq!(stats["diagnostic_log_failures"], 2);
    assert_eq!(stats["max_previous_worker_log_ms"], 301);
    assert_eq!(
        report["last_export"]["last_marker"],
        "LR_WORKER_TEMP_PATH_KEY_STARTED"
    );
    let failure = &report["last_incident"];
    assert_eq!(failure["event_id"], ID);
    assert_eq!(failure["max_gap_ms"], 119000);
    assert_eq!(failure["code"], "LR_WORKER_JOB_WRITE_FAILED");
    assert_eq!(failure["cause_code"], "LR_WORKER_TEMP_FILE_FLUSH_FAILED");
    assert_eq!(failure["operation"], "flush");
    assert_eq!(failure["role"], "job");
    assert_eq!(failure["lua_errno"], 32);
    assert!(failure["os_code"].is_null());
    assert_eq!(report["last_lightroom_error"]["code"], failure["code"]);
    assert_eq!(report["events"][10]["counts"], json!({}));
    assert!(!report.to_string().contains("private-source"));
}

#[test]
fn diagnostics_prioritizes_terminal_write_over_nonfatal_and_secondary_errors() {
    let worker = json!({
        "component":"PreviewGeneratorWorker", "job_id":ID,"event_id":ID,
        "stage":"source_folder","code":"LR_INDEX_RENAME_LOCKED","status":"ERROR",
        "unix_time":10,"unix_ms":10123,"counts":{"cancelled":true},"additional_communication_errors":4,
        "errors":[
            {"code":"KADR_OUTPUT_WRITE","operation":"write_staged","os_code":5,"role":"webp"},
            {"terminal":true,"code":"KADR_OUTPUT_WRITE","worker_code":"LR_INDEX_RENAME_LOCKED",
             "stage":"write_manifest","operation":"replace_index","os_code":32,
             "reason":"sharing_violation","role":"index","count":1,"attempts":4,"wait_ms":810},
            {"code":"KADR_OUTPUT_WRITE","operation":"secret","reason":"secret","role":"secret","attempts":-1}
        ]
    });
    let result = json!({
        "component":"PreviewGeneratorWorker","job_id":ID,"event_id":ID,
        "stage":"communication","code":"LR_RESULT_WRITE_FAILED","status":"ERROR",
        "unix_time":11,"unix_ms":11123,"truncated":true,
        "communication_details":[{"stage":"communication","code":"LR_RESULT_WRITE_FAILED","role":"result",
            "reason":"disk_full","os_code":112,"operation":"write","count":1}]
    });
    let report = diagnostics_with_worker(&[], &[("job", worker), ("transport", result)]);
    let incident = &report["last_incident"];
    assert_eq!(incident["code"], "LR_INDEX_RENAME_LOCKED");
    assert_eq!(incident["os_code"], 32);
    assert_eq!(incident["role"], "index");
    assert_eq!(incident["reason"], "sharing_violation");
    assert_eq!(incident["operation"], "replace_index");
    assert_eq!(incident["attempts"], 4);
    assert_eq!(incident["wait_ms"], 810);
    assert_eq!(incident["transport_code"], "LR_RESULT_WRITE_FAILED");
    assert_eq!(report["events"][0]["additional_communication_errors"], 4);
    // Two output failures plus the separate failure returning the result.
    assert_eq!(report["statistics"]["native_io"]["failed_operations"], 3);
    assert_eq!(report["statistics"]["native_io"]["additional_errors"], 4);
    assert_eq!(report["statistics"]["native_io"]["retry_wait_ms"], 810);
    assert_eq!(
        report["events"][1]["communication_details"][0]["role"],
        "result"
    );
    assert_eq!(report["statistics"]["exports"]["failed"], 1);
    assert_eq!(report["statistics"]["truncated_records"], 1);
    assert_eq!(report["statistics"]["failure_groups"][0]["exports"], 1);
    assert_eq!(report["statistics"]["failure_groups"][0]["os_code"], 32);
    assert!(!report.to_string().contains("secret"));
}

#[test]
fn diagnostics_keeps_only_safe_lightroom_export_counts() {
    let counts = json!({
        "renditionCount":8, "renditionRows":8, "sessionPhotoCount":0, "skipRenderCount":8,
        "dialogSelectedCount":8, "activeSelectedCount":8, "sourceMode":1, "sourceDestination":0,
        "collisionRename":1, "useSubfolder":1, "originalFormat":1, "filterPresent":0,
        "snapshotMatched":1, "selectionRecovered":0, "exportFailed":1,
        "sourcePathLength":42, "targetPathLength":57, "sourceDepth":3, "targetDepth":5,
        "sourceUnc":0, "targetUnc":1, "sourceNonAscii":1, "targetNonAscii":0,
        "sourceDrive":1, "targetDrive":0, "defaultPreviewFolder":1,
        "sdkException":1, "sdkReason":2, "sdkLine":713
    });
    let mut event = json!({
        "component":"PreviewGeneratorLightroom", "event_id":ID, "version":"1.8.7",
        "stage":"export", "code":"LR_EXPORT_SOURCE_SELECTION_INCOMPLETE", "unix_time":2,
        "counts":counts, "path":"C:/private-source/photo.CR3", "renditionCount":42,
        "lightroom_version":"15.1.2.3", "sdk_message":"private-source"
    });
    event["counts"]["sourceFolder"] = json!("C:/private-source");
    event["counts"]["unknownCounter"] = json!(42);
    let mut invalid_event = event.clone();
    invalid_event["unix_time"] = json!(3);
    invalid_event["lightroom_version"] = json!("15.1 C:/private-source");
    invalid_event["counts"] = json!({
        "renditionCount":2147483648u64, "renditionRows":-1, "skipRenderCount":1.5,
        "sourceDestination":"C:/private-source", "dialogSelectedCount":"8", "exportFailed":true,
        "sourcePathLength":"C:/private-source", "targetPathLength":2147483648u64,
        "targetDepth":-1, "sourceDrive":67, "sourceUnc":2, "sdkException":true,
        "sdkReason":8, "sdkLine":"private-source"
    });
    let mut unknown_version = event.clone();
    unknown_version["unix_time"] = json!(4);
    unknown_version["lightroom_version"] = json!("unknown");
    let report = lightroom_diagnostics(&[event, invalid_event, unknown_version]);
    assert_eq!(report["events"][1]["counts"], counts);
    assert_eq!(report["events"][1]["lightroom_version"], "15.1.2.3");
    assert_eq!(report["events"][2]["counts"], json!({}));
    assert!(report["events"][2].get("lightroom_version").is_none());
    assert_eq!(report["events"][3]["lightroom_version"], "unknown");
    assert!(report["events"][1].get("renditionCount").is_none());
    assert!(!report.to_string().contains("private-source"));
}

#[test]
fn diagnostics_preserves_only_bounded_worker_log_durations() {
    let event = |time, stage, duration| {
        json!({
            "component":"PreviewGeneratorLightroom", "event_id":ID, "unix_time":time,
            "stage":stage, "code":"LR_WORKER_PROBE_JSON_STARTED",
            "counts":{"previousWorkerLogMs":duration,"total":842}
        })
    };
    let report = lightroom_diagnostics(&[
        event(2, "worker", json!(119000)),
        event(3, "progress", json!(25000)),
        event(4, "worker", json!(2147483648u64)),
        event(5, "worker", json!(-1)),
        event(6, "worker", json!("C:/private-log")),
    ]);
    assert_eq!(
        report["events"][1]["counts"],
        json!({"previousWorkerLogMs":119000,"total":842})
    );
    for row in &report["events"].as_array().unwrap()[2..] {
        assert_eq!(row["counts"], json!({"total":842}));
    }
}

#[test]
fn diagnostics_retains_the_latest_lightroom_export_failure_alongside_worker_errors() {
    let export = |time, code| {
        json!({"component":"PreviewGeneratorLightroom", "stage":"export", "code":code,
            "event_id":ID, "unix_time":time})
    };
    let legacy = export(2, "LR_SELECTION_EMPTY");
    let mut other_stage = export(4, "LR_SELECTION_EMPTY");
    other_stage["stage"] = json!("catalog");
    other_stage["status"] = json!("ERROR");
    let progress = export(5, "LR_EXPORT_SOURCE_SELECTION_RECOVERED");
    let success = export(6, "OK");
    let report = lightroom_diagnostics(&[
        legacy.clone(),
        other_stage.clone(),
        progress.clone(),
        success.clone(),
    ]);
    assert_eq!(report["last_lightroom_error"]["code"], "LR_SELECTION_EMPTY");
    assert_eq!(report["last_worker_error"]["code"], "LR_JOB_INCOMPLETE");

    let mut failure = export(3, "LR_EXPORT_SOURCE_UNVERIFIED");
    failure["counts"] = json!({
        "exportFailed":1, "sessionPhotoCount":819, "renditionCount":819,
        "renditionRows":819, "skipRenderCount":819
    });
    let report = lightroom_diagnostics(&[failure.clone(), legacy, other_stage, progress, success]);
    assert_eq!(report["last_lightroom_error"]["code"], failure["code"]);
    assert_eq!(report["last_lightroom_error"]["counts"], failure["counts"]);
    let explanation = report["last_lightroom_error"]["explanation"]
        .as_str()
        .unwrap();
    assert!(explanation.contains("potwierdzić folderu"));
    assert!(!explanation.contains("pust"), "{explanation}");
    assert!(
        report["last_lightroom_error"]["next_step"]
            .as_str()
            .unwrap()
            .contains("Odśwież")
    );
    assert_eq!(report["last_worker_error"]["code"], "LR_JOB_INCOMPLETE");
}

#[test]
fn diagnostics_explains_progress_failure_using_only_the_classified_sdk_reason() {
    let failure = json!({
        "component":"PreviewGeneratorLightroom", "stage":"progress",
        "code":"LR_EXPORT_PROGRESS_UNAVAILABLE", "event_id":ID, "unix_time":3,
        "lightroom_version":"15.1", "counts":{"exportFailed":1,"sdkException":1,"sdkReason":3},
        "explanation":"private-raw-exception", "next_step":"private-raw-exception"
    });
    let progress = json!({
        "component":"PreviewGeneratorLightroom", "stage":"progress",
        "code":"LR_EXPORT_PROGRESS_UNAVAILABLE", "event_id":ID, "unix_time":4
    });
    let report = lightroom_diagnostics(&[failure, progress]);
    let error = &report["last_lightroom_error"];
    assert_eq!(error["code"], "LR_EXPORT_PROGRESS_UNAVAILABLE");
    assert_eq!(error["stage"], "progress");
    assert_eq!(error["lightroom_version"], "15.1");
    assert!(
        error["explanation"]
            .as_str()
            .unwrap()
            .contains("paska postępu")
    );
    assert!(error["sdk_reason"].as_str().unwrap().contains("blokad"));
    assert!(error["next_step"].as_str().unwrap().contains("Zamknij"));
    assert!(!report.to_string().contains("private-raw-exception"));
}

#[test]
fn diagnostics_explains_win32_rename_errors_in_the_worker_summary() {
    let profile = tempfile::tempdir().unwrap();
    let logs = profile.path().join("PreviewGenerator/Logs");
    fs::create_dir_all(&logs).unwrap();
    for (number, operation, os_code, explanation, next_step) in [
        ("1", "rename_output", 32, "blokad", "Zamknij"),
        ("2", "rename_output", 5, "odmówił dostępu", "uprawnienia"),
        ("3", "rename_output", 32, "folderze roboczym", "Zaktualizuj"),
        (
            "4",
            "rename_output_directory",
            32,
            "całego folderu",
            "Nie usuwaj",
        ),
        ("5", "create_staged", 32, "nowego pliku", "Nie usuwaj"),
        ("6", "rename_output", 123, "nazwę", "ścieżką"),
        ("7", "index_in_use", 5, "otwarty indeks", "zakończeniu"),
        ("8", "index_in_use", 32, "otwarty indeks", "zakończeniu"),
        ("9", "replace_index", 32, "podmianę JSON", "raport"),
    ] {
        let mut worker_error = json!({
            "component":"PreviewGeneratorWorker", "job_id":ID, "event_id":ID,
            "stage":"source_folder", "code":"LR_JOB_INCOMPLETE", "status":"ERROR", "unix_time":1,
            "errors":[{"operation":operation,"code":"KADR_OUTPUT_WRITE","os_code":os_code}]
        });
        if number == "3" {
            worker_error["phases"] = json!({"create_staging":{"operations":1}});
        }
        worker_error["publication"] = json!({
            "target":"index", "outcome":"in_use", "protocol":131072,
            "attempts":8, "wait_ms":4110, "native_code":5, "exclusive_probe":32,
            "private_path":"hidden-personal-data", "last_code":"hidden-personal-data"
        });
        fs::write(
            logs.join(format!("job-{ID}.json")),
            worker_error.to_string(),
        )
        .unwrap();
        let report_id = format!("0637fb3b-8dee-45e8-b2e1-00000000000{number}");
        let process = Command::new(env!("CARGO_BIN_EXE_PreviewGeneratorWorker"))
            .env("TEMP", profile.path())
            .env("TMP", profile.path())
            .env("LOCALAPPDATA", profile.path())
            .args(["--diagnostics", &report_id])
            .status()
            .unwrap();
        assert!(process.success(), "diagnostics exit {:?}", process.code());
        let path = profile.path().join(format!(
            "PreviewGenerator/Reports/diagnostics-{report_id}.json"
        ));
        let report: Value = serde_json::from_slice(&fs::read(path).unwrap()).unwrap();
        let error = &report["last_worker_error"];
        assert_eq!(error["code"], "LR_JOB_INCOMPLETE");
        assert_eq!(error["publication"]["native_code"], 5);
        assert_eq!(error["publication"]["exclusive_probe"], 32);
        assert_eq!(error["publication"]["target"], "index");
        assert!(!report.to_string().contains("hidden-personal-data"));
        assert_eq!(error["errors"][0]["os_code"], os_code);
        assert!(error["explanation"].as_str().unwrap().contains(explanation));
        assert!(error["next_step"].as_str().unwrap().contains(next_step));
    }
}

#[test]
fn a_cancel_marker_stops_the_job_before_any_new_output() {
    let profile = tempfile::tempdir().unwrap();
    let source = profile.path().join("source");
    fs::create_dir(&source).unwrap();
    fs::write(
        source.join("photo.jpg"),
        include_bytes!("../../../../tests/fixtures/gradient-landscape.jpg"),
    )
    .unwrap();
    let base = profile.path().join(format!("preview-{ID}"));
    let cancel = base.with_extension("cancel");
    fs::write(&cancel, b"").unwrap();

    let reply = call_in(
        profile.path(),
        ID,
        json!({"version":1,"lang":"pl","mode":"source_folder","folder":source}),
    );
    assert_eq!(
        (&reply[0][..], &reply[1][..]),
        ("ERROR", "LR_JOB_CANCELLED")
    );
    assert!(reply[2].starts_with("Anulowano"));
    assert!(reply[3].is_empty());
    assert!(!source.join(".previews-local").exists());
    assert!(cancel.is_file(), "Lightroom owns the cancellation marker");
    let log: Value = serde_json::from_slice(&fs::read(&reply[4]).unwrap()).unwrap();
    assert_eq!(log["code"], "LR_JOB_CANCELLED");
    assert_eq!(log["status"], "CANCELLED");
    assert_eq!(log["counts"]["cancelled"], true);
}

#[test]
fn a_foreign_progress_file_is_preserved_and_the_collision_is_logged() {
    let profile = tempfile::tempdir().unwrap();
    let source = profile.path().join("source");
    fs::create_dir(&source).unwrap();
    fs::write(
        source.join("photo.jpg"),
        include_bytes!("../../../../tests/fixtures/gradient-landscape.jpg"),
    )
    .unwrap();
    let progress = profile.path().join(format!("preview-{ID}.progress"));
    fs::write(&progress, b"foreign").unwrap();

    let reply = call_in(
        profile.path(),
        ID,
        json!({"version":1,"lang":"en","mode":"source_folder","folder":source}),
    );
    assert_eq!(reply[0], "OK", "{reply:?}");
    assert_eq!(fs::read(progress).unwrap(), b"foreign");
    let log = profile
        .path()
        .join(format!("PreviewGenerator/Logs/job-{ID}.json"));
    let record: Value = serde_json::from_slice(&fs::read(log).unwrap()).unwrap();
    assert!(record["communication_errors"]["LR_PROGRESS_WRITE_FAILED"].is_i64());
}

#[test]
fn live_progress_is_readable_without_write_sharing_and_the_job_can_stop() {
    let profile = tempfile::tempdir().unwrap();
    let source = profile.path().join("source");
    fs::create_dir(&source).unwrap();
    let fixture = include_bytes!("../../../../tests/fixtures/gradient-landscape.jpg");
    let mut photos = Vec::new();
    for index in 0..800 {
        let name = format!("photo-{index}.jpg");
        fs::write(source.join(&name), fixture).unwrap();
        photos.push(json!({"name":name,"rating":0,"selected":true}));
    }
    let base = profile.path().join(format!("preview-{ID}"));
    let progress = base.with_extension("progress");
    let cancel = base.with_extension("cancel");
    let job = json!({"version":1,"lang":"en","mode":"export","folder":source,"photos":photos});
    fs::write(base.with_extension("json"), job.to_string()).unwrap();
    let mut child = worker_command(profile.path(), ID).spawn().unwrap();
    let deadline = Instant::now() + Duration::from_secs(20);
    let mut sample = None;
    let status = loop {
        if sample.is_none()
            && let Ok(mut file) = fs::File::options()
                .read(true)
                .share_mode(FILE_SHARE_READ)
                .open(&progress)
        {
            let mut value = String::new();
            file.read_to_string(&mut value).unwrap();
            sample = Some(value);
            let live_path = profile
                .path()
                .join(format!("PreviewGenerator/Logs/running-{ID}.json"));
            let mut live = String::new();
            fs::File::options()
                .read(true)
                .share_mode(FILE_SHARE_READ)
                .open(&live_path)
                .expect("diagnostics must be readable by a backup tool during a job")
                .read_to_string(&mut live)
                .unwrap();
            let record: Value = serde_json::from_str(&live).unwrap();
            assert_eq!(record["job_id"], ID);
            assert_eq!(record["status"], "RUNNING");
            assert!(!live.contains("photo-"));
            fs::write(&cancel, b"cancel").unwrap();
        }
        if let Some(status) = child.try_wait().unwrap() {
            break status;
        }
        if Instant::now() >= deadline {
            child.kill().unwrap();
            child.wait().unwrap();
            panic!("worker timed out with progress {sample:?}");
        }
        std::thread::sleep(Duration::from_millis(10));
    };

    let sample = sample.expect("no live progress could be read by a read-only Windows handle");
    let (done, total) = sample.trim_end_matches('\n').split_once('/').unwrap();
    assert_eq!(total, "800");
    assert!(done.parse::<usize>().unwrap() < 800);
    assert_eq!(status.code(), Some(1));
    let reply = fs::read_to_string(base.with_extension("result")).unwrap();
    assert!(
        reply.starts_with("ERROR\nLR_JOB_CANCELLED\nCancelled."),
        "{reply}"
    );
    assert!(!source.join(".previews-local").exists());
    assert!(!progress.exists());
    assert!(
        !profile
            .path()
            .join(format!("PreviewGenerator/Logs/running-{ID}.json"))
            .exists()
    );
    assert_eq!(fs::read(&cancel).unwrap(), b"cancel");
}

#[test]
fn job_logs_measure_success_and_decode_errors_without_saving_private_details() {
    const FAILED: &str = "39268601-ff1a-4984-adb2-543b967df841";
    let profile = tempfile::tempdir().unwrap();
    let logs = profile.path().join("PreviewGenerator/Logs");
    let original = "Dane-prywatne.jpg";
    for (id, name, bytes, status) in [
        (
            ID,
            "sekretny-katalog-udany",
            &include_bytes!("../../../../tests/fixtures/gradient-landscape.jpg")[..],
            "OK",
        ),
        (
            FAILED,
            "sekretny-katalog-bledny",
            &b"private-corrupt-data"[..],
            "ERROR",
        ),
    ] {
        let source = profile.path().join(name);
        fs::create_dir(&source).unwrap();
        fs::write(source.join(original), bytes).unwrap();
        let result = call_in(
            profile.path(),
            id,
            json!({
                "version":1,"lang":"en","mode":"export","folder":source,
                "photos":[{"name":original,"selected":true,"rating":4}]
            }),
        );
        assert_eq!(result[0], status);
        let raw = fs::read_to_string(logs.join(format!("job-{id}.json"))).unwrap();
        for secret in [name, original, "private-corrupt-data"] {
            assert!(!raw.contains(secret), "leaked {secret}");
        }
        let log: Value = serde_json::from_str(&raw).unwrap();
        assert_eq!(log["version"], env!("CARGO_PKG_VERSION"));
        assert_eq!(log["job_id"], id);
        assert_eq!(log["code"], result[1]);
        assert_eq!(log["status"], status);
        assert!(log["elapsed_ms"].is_u64());
        assert_eq!(log["counts"]["total"], 1);
        assert_eq!(log["phases"]["read_source"]["operations"], 1);
        assert_eq!(log["phases"]["generate_webp"]["operations"], 1);
        if status == "OK" {
            assert_eq!(log["counts"]["generated"], 1);
            assert_eq!(log["phases"]["verify_webp"]["operations"], 1);
            assert!(result[4].is_empty());
        } else {
            assert_eq!(log["counts"]["failed"], 1);
            assert_eq!(log["phases"]["generate_webp"]["failures"], 1);
            assert_eq!(log["errors"][0]["code"], "KADR_SOURCE_DECODE");
            assert!(
                log["errors"][0]["cause_code"]
                    .as_str()
                    .unwrap()
                    .starts_with("CODEC_")
            );
            assert!(Path::new(&result[4]).is_file());
        }
    }
    assert_eq!(fs::read_dir(logs).unwrap().count(), 2);
}

#[test]
fn rotation_keeps_the_latest_job_within_limits_and_ignores_foreign_files() {
    let profile = tempfile::tempdir().unwrap();
    let logs = profile.path().join("PreviewGenerator/Logs");
    fs::create_dir_all(&logs).unwrap();
    for number in 0..256 {
        let id = format!("cdfeb56a-0933-4063-b94a-{number:012x}");
        fs::write(
            logs.join(format!("job-{id}.json")),
            json!({
                "component": "PreviewGeneratorWorker", "job_id":id,"event_id":id,
                "unix_time":number,"stage":"export","code":"LR_JOB_DONE"
            })
            .to_string(),
        )
        .unwrap();
    }
    let foreign = logs.join("job-00000000-0000-0000-0000-000000000000.json");
    let other = logs.join("lightroom-1000.jsonl");
    fs::write(&foreign, "foreign content").unwrap();
    fs::write(&other, "belongs to Lightroom").unwrap();
    let reply = call_in(
        profile.path(),
        ID,
        json!({"version":0,"lang":"en","mode":"export"}),
    );
    assert_eq!(reply[1], "LR_JOB_FORMAT");
    assert_eq!(fs::read_to_string(foreign).unwrap(), "foreign content");
    assert_eq!(fs::read_to_string(other).unwrap(), "belongs to Lightroom");
    assert!(logs.join(format!("job-{ID}.json")).is_file());
    assert!(
        !logs
            .join("job-cdfeb56a-0933-4063-b94a-000000000000.json")
            .exists()
    );
    assert_eq!(fs::read_dir(logs).unwrap().count(), 258);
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

fn direct_update_fixture() -> (tempfile::TempDir, Command) {
    let dir = tempfile::Builder::new()
        .prefix("aktualizacja Żółć ")
        .tempdir()
        .unwrap();
    let exe = dir.path().join("PreviewGeneratorWorker.exe");
    fs::copy(env!("CARGO_BIN_EXE_PreviewGeneratorWorker"), &exe).unwrap();
    let updates = dir.path().join("updates");
    fs::create_dir(&updates).unwrap();
    fs::write(
        updates.join("Release.json"),
        json!({
            "installedVersion": env!("CARGO_PKG_VERSION"),
            "feedUrl": null,
            "manifestSignerSha256": [],
            "installerSignerSha256": []
        })
        .to_string(),
    )
    .unwrap();
    let mut command = Command::new(exe);
    command
        .env("TEMP", dir.path())
        .env("TMP", dir.path())
        .env("LOCALAPPDATA", dir.path());
    (dir, command)
}

#[test]
fn direct_check_and_install_do_not_use_a_json_job() {
    let version = env!("CARGO_PKG_VERSION");
    let hash = "a".repeat(64);
    for args in [
        ["--check", ID, "en", version].as_slice(),
        &["--install", ID, "pl", version, &hash],
    ] {
        let (dir, mut command) = direct_update_fixture();
        let base = dir.path().join(format!("preview-{ID}"));
        fs::write(base.with_extension("json"), b"unrelated data").unwrap();
        let status = command.args(args).status().unwrap();
        assert_eq!(status.code(), Some(0));
        let reply = fs::read_to_string(base.with_extension("result")).unwrap();
        assert!(reply.starts_with("UNCONFIGURED\nLR_UPDATE_UNCONFIGURED\n"));
        assert_eq!(
            fs::read(base.with_extension("json")).unwrap(),
            b"unrelated data"
        );
    }
}

#[test]
fn direct_update_checks_the_loaded_plugin_version_before_opening_update_config() {
    let hash = "a".repeat(64);
    let old = "0.0.0";
    for (args, expected) in [
        (["--check", ID, "pl", old].as_slice(), "Przeładuj wtyczkę"),
        (&["--install", ID, "en", old, &hash], "Reload the plug-in"),
    ] {
        let (dir, mut command) = direct_update_fixture();
        fs::remove_file(dir.path().join("updates/Release.json")).unwrap();
        let status = command.args(args).status().unwrap();
        assert_eq!(status.code(), Some(1));
        let path = dir.path().join(format!("preview-{ID}.result"));
        let reply = fs::read_to_string(path).unwrap();
        assert!(reply.starts_with("ERROR\nLR_UPDATE_VERSION_MISMATCH\n"));
        assert!(reply.contains(expected));
        assert!(!reply.lines().nth(2).unwrap().contains(ID));
        let log: Value = serde_json::from_slice(
            &fs::read(
                dir.path()
                    .join(format!("PreviewGenerator/Logs/job-{ID}.json")),
            )
            .unwrap(),
        )
        .unwrap();
        assert_eq!(log["stage"], args[0].trim_start_matches("--"));
        assert_eq!(log["code"], "LR_UPDATE_VERSION_MISMATCH");
        assert_eq!(log["job_id"], ID);
        assert_eq!(log["event_id"], ID);
    }
}

#[test]
fn native_update_error_uses_the_lightroom_job_id_in_the_report() {
    let (dir, mut command) = direct_update_fixture();
    let updates = dir.path().join("updates");
    let client = updates.join("PreviewGeneratorUpdate.exe");
    let compiler = PathBuf::from(env::var_os("SystemRoot").unwrap())
        .join("Microsoft.NET/Framework64/v4.0.30319/csc.exe");
    let source = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .parent()
        .unwrap()
        .join("updates")
        .join("Native")
        .join("PreviewGeneratorUpdate.cs");
    let compiled = Command::new(compiler)
        .args([
            "/nologo",
            "/target:winexe",
            "/platform:x64",
            "/codepage:65001",
            "/reference:System.Security.dll",
            "/reference:System.Web.Extensions.dll",
            "/reference:System.IO.Compression.dll",
            "/reference:System.Windows.Forms.dll",
            "/reference:System.Drawing.dll",
        ])
        .arg(format!("/out:{}", client.display()))
        .arg(source.with_file_name("PortableApply.cs"))
        .arg(source.with_file_name("PortableBundle.cs"))
        .arg(source.with_file_name("WindowHost.cs"))
        .arg(source.with_file_name("UpdateWindow.cs"))
        .arg(source.with_file_name("WindowChrome.cs"))
        .arg(source.with_file_name("WindowsFolderPicker.cs"))
        .arg(source.with_file_name("FluentControls.cs"))
        .arg(source)
        .output()
        .unwrap();
    assert!(
        compiled.status.success(),
        "{}",
        String::from_utf8_lossy(&compiled.stdout)
    );
    fs::write(
        updates.join("Release.json"),
        json!({
            "installedVersion": env!("CARGO_PKG_VERSION"),
            "deliveryMode": "download",
            "feedUrl": "http://example.test/latest.p7m",
            "manifestSignerSha256": ["a".repeat(64)],
            "installerSignerSha256": []
        })
        .to_string(),
    )
    .unwrap();

    let status = command
        .args(["--check", ID, "en", env!("CARGO_PKG_VERSION")])
        .status()
        .unwrap();
    assert_eq!(status.code(), Some(1));
    let reply = fs::read_to_string(dir.path().join(format!("preview-{ID}.result"))).unwrap();
    let lines: Vec<_> = reply.lines().collect();
    assert_eq!(&lines[..2], &["ERROR", "LR_UPDATE_CONFIG"]);
    let log: Value = serde_json::from_slice(&fs::read(lines[4]).unwrap()).unwrap();
    assert_eq!(log["job_id"], ID);
    assert_eq!(log["event_id"], ID);
    let client_id = log["client_event_id"].as_str().unwrap();
    assert_eq!(client_id.len(), 32);
    assert_ne!(client_id, ID);
    assert!(!lines[2].is_empty());
    assert!(!lines[2].contains(ID));
    assert!(!lines[2].contains(client_id));
}

#[test]
fn direct_update_rejects_malformed_arguments_and_leaves_existing_results_intact() {
    let version = env!("CARGO_PKG_VERSION");
    for args in [
        ["--check", "../../result", "en", version].as_slice(),
        &["--check", ID, "en-US", version],
        &["--check", ID, "en", "01.0.0"],
        &["--check", ID, "en", "0.0.0&x"],
        &["--check", ID, "en", "2147483648.0.0"],
        &["--check", ID, "en", version, "extra"],
        &["--install", ID, "en", version, "invalid"],
    ] {
        let (dir, mut command) = direct_update_fixture();
        let status = command.args(args).status().unwrap();
        assert_eq!(status.code(), Some(2), "{args:?}");
        assert!(!dir.path().join(format!("preview-{ID}.result")).exists());
    }

    let (dir, mut command) = direct_update_fixture();
    let result = dir.path().join(format!("preview-{ID}.result"));
    fs::write(&result, b"unrelated data").unwrap();
    let status = command
        .args(["--check", ID, "en", version])
        .status()
        .unwrap();
    assert_eq!(status.code(), Some(2));
    assert_eq!(fs::read(&result).unwrap(), b"unrelated data");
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
    let output = dest.join(".previews-local");
    let manifest = || -> Value {
        serde_json::from_slice(
            &fs::read(output.join("manifest-00000000000000000001.json")).unwrap(),
        )
        .unwrap()
    };
    assert_eq!(fs::read_dir(&output).unwrap().count(), 4);
    let val = &manifest()["lightroom"];
    assert_eq!(val["files"]["Łąka.jpg"]["rating"], 4);
    assert_eq!(val["files"]["kadr3.jpg"]["rating"], 5);
    assert_eq!(val["files"]["kadr3.jpg"]["selected"], false);
    assert_eq!(val["files"]["kadr2.jpg"]["selected"], false);
    assert!(val["files"]["kadr2.jpg"]["rating"].is_null());
    let mut refresh = job;
    refresh["mode"] = json!("ratings");
    refresh["photos"][0]["rating"] = json!(2);
    let result = call(refresh.clone());
    assert_eq!(result[0], "OK", "{result:?}");
    assert!(result[2].contains("Liczba odświeżonych ocen: 2"));
    assert_eq!(manifest()["lightroom"]["files"]["Łąka.jpg"]["rating"], 2);
    fs::copy(source.join("Łąka.jpg"), source.join("nowy.jpg")).unwrap();
    refresh["mode"] = json!("replace");
    let result = call(refresh);
    assert_eq!(result[0], "OK", "{result:?}");
    assert!(result[2].contains("Zastąpiono selekcję"));
    assert!(result[2].contains("Utworzono: 1"));
    assert_eq!(
        manifest()["lightroom"]["files"]["nowy.jpg"]["selected"],
        false
    );
    assert_eq!(fs::read_dir(&output).unwrap().count(), 5);
}

#[test]
fn export_counts_only_rendered_files_in_the_export_folder() {
    let dest = tempfile::tempdir().unwrap();
    fs::write(
        dest.path().join("Łąka-wynik.jpg"),
        include_bytes!("../../../../tests/fixtures/gradient-landscape.jpg"),
    )
    .unwrap();
    fs::write(dest.path().join("spoza-eksportu.jpg"), b"broken JPEG").unwrap();
    let reply = call(json!({
        "version":1,"lang":"pl","mode":"export","folder":dest.path(),"destination":null,
        "quality":80,"photos":[{"name":"Łąka-wynik.jpg","selected":true,"rating":4}]
    }));
    assert_eq!(
        (&reply[0][..], &reply[1][..]),
        ("OK", "LR_JOB_DONE"),
        "{reply:?}"
    );
    assert!(reply[2].contains("Podglądy: 1. Utworzono: 1. Aktualne: 0."));
    assert!(reply[2].contains("Sprawdzono: 1."));
    let output = dest.path().join(".previews-local");
    let manifest_name = "manifest-00000000000000000001.json";
    let manifest: Value =
        serde_json::from_slice(&fs::read(output.join(manifest_name)).unwrap()).unwrap();
    assert_eq!(manifest["schema"], "kadrproof-manifest");
    assert_eq!(manifest["version"], 3);
    assert_eq!(manifest["source_format_version"], 1);
    assert_eq!(manifest["max_edge"], 1600);
    assert_eq!(manifest["quality"], 80);
    assert_eq!(manifest["lightroom"]["version"], 1);
    assert_eq!(
        manifest["lightroom"]["source_sha256"]
            .as_str()
            .unwrap()
            .len(),
        64
    );
    assert_eq!(
        manifest["lightroom"]["files"],
        json!({"Łąka-wynik.jpg":{"rating":4,"selected":true}})
    );
    assert_eq!(manifest["files"].as_object().unwrap().len(), 1);
    let preview = &manifest["files"]["Łąka-wynik.jpg"];
    let preview_name = preview["preview"].as_str().unwrap();
    let webp = fs::read(output.join(preview_name)).unwrap();
    assert_eq!(&webp[8..12], b"WEBP");
    assert_eq!(preview["size"].as_u64().unwrap(), webp.len() as u64);
    let entries: std::collections::BTreeSet<_> = fs::read_dir(output)
        .unwrap()
        .map(|entry| entry.unwrap().file_name().into_string().unwrap())
        .collect();
    assert_eq!(
        entries,
        [manifest_name.to_owned(), preview_name.to_owned()].into()
    );
}

#[test]
fn folder_export_includes_unselected_and_uncatalogued_photos_and_tracks_the_renamed_copy() {
    let profile = tempfile::tempdir().unwrap();
    let source = profile.path().join("source");
    fs::create_dir(&source).unwrap();
    let dest = source.join("dest");
    fs::create_dir(&dest).unwrap();
    let fixture = include_bytes!("../../../../tests/fixtures/gradient-landscape.jpg");
    for name in ["chosen.jpg", "rejected.jpg", "uncatalogued.jpg"] {
        fs::write(source.join(name), fixture).unwrap();
    }
    fs::write(source.join("sidecar.xmp"), b"not a photo").unwrap();
    fs::write(dest.join("chosen (kopia).jpg"), fixture).unwrap();
    let job = json!({
        "version":1,"lang":"pl","mode":"folder_export","folder":source,"destination":dest,"ai_source":"flags",
        "quality":73,"photos":[
            {"name":"chosen.jpg","rating":3,"selected":true,"flag":1,"ai":true,"rendered_name":"chosen (kopia).jpg"},
            {"name":"rejected.jpg","rating":0,"selected":false,"flag":-1,"ai":null},
            {"name":"uncatalogued.jpg","rating":null,"selected":false,"flag":null,"ai":null}
        ]
    });
    let result = call_in(profile.path(), ID, job.clone());
    assert_eq!(
        (&result[0][..], &result[1][..]),
        ("OK", "LR_JOB_DONE"),
        "{result:?}"
    );
    assert!(result[2].contains("Sprawdzono: 3."));
    let output = dest.join(".previews-local");
    let manifest = || -> Value {
        serde_json::from_slice(
            &fs::read(output.join("manifest-00000000000000000001.json")).unwrap(),
        )
        .unwrap()
    };
    let saved = manifest();
    assert_eq!(saved["quality"], 73);
    assert_eq!(saved["ai_source"], "flags");
    assert_eq!(
        saved["summary"],
        json!({"all":3,"ai":1,"combined":1,"stars":1,"ai_unknown":2,"ratings_unknown":1})
    );
    let files = saved["files"].as_object().unwrap();
    assert_eq!(files.len(), 3);
    for record in files.values() {
        let body = fs::read(output.join(record["preview"].as_str().unwrap())).unwrap();
        assert_eq!(&body[8..12], b"WEBP");
    }
    assert_eq!(
        saved["lightroom"]["files"]["chosen.jpg"],
        json!({
            "rating":3,"selected":true,"flag":1,"ai":true,"rendered_name":"chosen (kopia).jpg"
        })
    );
    let photos = &saved["lightroom"]["files"];
    assert_eq!(photos["rejected.jpg"]["flag"], -1);
    assert_eq!(photos["rejected.jpg"]["selected"], false);
    assert_eq!(
        photos["uncatalogued.jpg"],
        json!({"rating":null,"selected":false,"flag":null,"ai":null})
    );
    assert!(!dest.join("rejected.jpg").exists());
    assert_eq!(fs::read_dir(&output).unwrap().count(), 4);
    let missing = output.join(files["rejected.jpg"]["preview"].as_str().unwrap());
    fs::remove_file(&missing).unwrap();
    let mut refresh = job;
    refresh["ai_source"] = json!("preserved");
    refresh["photos"][0]["ai"] = Value::Null;
    refresh["photos"][0]["rating"] = json!(0);
    let reply = call_in(
        profile.path(),
        "39268601-ff1a-4984-adb2-543b967df841",
        refresh,
    );
    assert_eq!(reply[0], "OK", "{reply:?}");
    assert!(reply[2].contains("Utworzono: 1. Aktualne: 2."));
    let refreshed = manifest();
    assert_eq!(refreshed["ai_source"], "flags");
    assert_eq!(refreshed["lightroom"]["files"]["chosen.jpg"]["ai"], true);
    assert_eq!(refreshed["lightroom"]["files"]["chosen.jpg"]["rating"], 0);
    assert_eq!(
        refreshed["files"]["chosen.jpg"]["preview"],
        saved["files"]["chosen.jpg"]["preview"]
    );
    assert!(missing.is_file());
}

#[test]
fn frame_number_keeps_leading_zeroes_and_legacy_links_survive_rating_changes() {
    let profile = tempfile::tempdir().unwrap();
    let source = profile.path().join("source");
    fs::create_dir(&source).unwrap();
    let photo = "Łąka_0027 (kopia).jpg";
    let alternate = "Łąka_0027.jpeg";
    let fixture = include_bytes!("../../../../tests/fixtures/gradient-landscape.jpg");
    for name in [photo, alternate] {
        fs::write(source.join(name), fixture).unwrap();
    }
    let job = |rating| {
        json!({"version":1,"lang":"pl","mode":"source_folder","folder":source,
        "quality":80,"photos":[{"name":photo,"rating":rating,"selected":true,"ai":true}]})
    };
    let reply = call_in(profile.path(), ID, job(1));
    assert_eq!(reply[0], "OK", "{reply:?}");
    let output = source.join(".previews-local");
    let path = output.join("manifest-00000000000000000001.json");
    let text = fs::read_to_string(&path).unwrap();
    let mut index: Value = serde_json::from_str(&text).unwrap();
    let new_name = index["files"][photo]["preview"]
        .as_str()
        .unwrap()
        .to_owned();
    let other = index["files"][alternate]["preview"]
        .as_str()
        .unwrap()
        .to_owned();
    let suffix = "-1600-80-0027.webp";
    assert_ne!(new_name, other);
    for name in [&new_name, &other] {
        assert!(name.ends_with(suffix), "{name}");
        assert!(output.join(name).is_file());
    }
    assert!(text.contains("\"file_id\": [") && !text.contains("\"file_id\": [\n"));
    assert!(text.contains(&format!(
        "\"{photo}\": {{\n      \"preview\": \"{new_name}\""
    )));
    assert!(text.find("\"lightroom\":").unwrap() < text.find("\"file_id\":").unwrap());

    // Simulate a published pre-upgrade gallery, including a one-line index.
    let old_name = format!("{}.webp", new_name.strip_suffix(suffix).unwrap());
    fs::rename(output.join(&new_name), output.join(&old_name)).unwrap();
    index["files"][photo]["preview"] = json!(old_name);
    fs::write(&path, serde_json::to_vec(&index).unwrap()).unwrap();
    let state = || {
        [&old_name, &other].map(|name| {
            let file = output.join(name);
            (
                fs::read(&file).unwrap(),
                fs::metadata(file).unwrap().modified().unwrap(),
            )
        })
    };
    let before = state();
    let reply = call_in(
        profile.path(),
        "39268601-ff1a-4984-adb2-543b967df841",
        job(3),
    );
    assert_eq!(reply[0], "OK", "{reply:?}");
    let current = fs::read_to_string(&path).unwrap();
    assert!(current.lines().count() > 10);
    let updated: Value = serde_json::from_str(&current).unwrap();
    assert_eq!(updated["files"], index["files"]);
    assert_eq!(updated["lightroom"]["files"][photo]["rating"], 3);
    assert_eq!(state(), before);
    // Repair a missing photo under its old link, not under a numbered replacement.
    fs::remove_file(output.join(&old_name)).unwrap();
    let repaired = call_in(
        profile.path(),
        "dc4db529-9beb-45ac-9e45-ad7bbae815f2",
        job(3),
    );
    assert_eq!(repaired[0], "OK", "{repaired:?}");
    assert_eq!(fs::read_to_string(&path).unwrap(), current);
    assert_eq!(state()[0].0, before[0].0);
    assert_eq!(state()[1], before[1]);
    assert_eq!(fs::read_dir(output).unwrap().count(), 3);
    assert_eq!(fs::read_dir(source).unwrap().count(), 3);
}

#[test]
fn open_folder_never_launches_files_or_unrelated_paths_and_explains_missing_sets() {
    let profile = tempfile::tempdir().unwrap();
    let parent = profile.path().join("Sesja & Łąka (01)");
    fs::create_dir(&parent).unwrap();
    let previews = parent.join(".previews-local");
    let job =
        |path: &Path, lang| json!({"version":1,"mode":"open_folder","lang":lang,"folder":path});
    let missing = call_in(profile.path(), ID, job(&previews, "pl"));
    assert_eq!(missing[1], "LR_FOLDER_UNAVAILABLE", "{missing:?}");
    assert!(missing[2].contains("Eksplorator") && missing[2].contains(ID));
    let report = fs::read_to_string(&missing[4]).unwrap();
    assert!(!report.contains("Łąka"));
    let details: Value = serde_json::from_str(&report).unwrap();
    assert_eq!(details["stage"], "open_folder");
    assert!(details["communication_errors"]["LR_FOLDER_UNAVAILABLE"].is_number());
    assert!(!previews.exists());
    fs::write(&previews, b"data, not a directory").unwrap();
    assert_eq!(call(job(&previews, "en"))[1], "LR_FOLDER_UNAVAILABLE");
    assert_eq!(fs::read(&previews).unwrap(), b"data, not a directory");
    for path in [
        parent.clone(),
        parent.join("file.lnk"),
        parent.join("file.jpg"),
        parent.join("..").join(".previews-local"),
        parent.join(".previews-local:stream"),
        PathBuf::from("relative/.previews-local"),
        PathBuf::from(r"\\.\C:\.previews-local"),
    ] {
        let invalid = call(job(&path, "en"));
        assert_eq!(invalid[1], "LR_FOLDER_PATH_INVALID", "{invalid:?}");
        assert!(invalid[2].contains("Explorer"));
    }
    let mut invalid = job(&previews, "pl");
    invalid["destination"] = json!(parent);
    assert_eq!(call(invalid)[1], "LR_JOB_FORMAT");
}

#[test]
fn source_guard_binds_review_to_folder_index_and_actual_files() {
    let root = tempfile::tempdir().unwrap();
    let source = root.path().join("sesja");
    fs::create_dir(&source).unwrap();
    let fixture = include_bytes!("../../../../tests/fixtures/gradient-landscape.jpg");
    let put = |name: &str| fs::write(source.join(name), fixture).unwrap();
    put("A.jpg");
    let job = json!({"version":1,"lang":"pl","mode":"source_folder","folder":source,
        "photos":[{"name":"A.jpg","selected":true,"rating":2,"flag":0}]});
    assert_eq!(call(job.clone())[0], "OK");
    let output = source.join(".previews-local");
    let index = output.join("manifest-00000000000000000001.json");
    let old = fs::read(&index).unwrap();
    put("B.jpg");
    let review = call(job.clone());
    assert_eq!(review[0], "REVIEW", "{review:?}");
    assert_eq!(review[1], "LR_SOURCE_REVIEW");
    assert!(review[2].contains("B.jpg"));
    assert_eq!(review[5].len(), 64);
    assert_eq!(fs::read_dir(&output).unwrap().count(), 2);
    assert_eq!(fs::read(&index).unwrap(), old);
    let mut approve = job.clone();
    approve["source_guard"] = json!(review[5]);
    let mut new_set = approve.clone();
    new_set["preview_directory"] = json!(".previews-local-second");
    assert_eq!(call(new_set)[1], "LR_SOURCE_REVIEW_STALE");
    assert!(!source.join(".previews-local-second").exists());
    let another = root.path().join("another");
    let foreign = another.join(".previews-local");
    fs::create_dir_all(&foreign).unwrap();
    fs::write(another.join("A.jpg"), fixture).unwrap();
    fs::write(foreign.join(index.file_name().unwrap()), &old).unwrap();
    let mut misplaced = approve.clone();
    misplaced["folder"] = json!(another);
    assert_eq!(call(misplaced)[1], "LR_OUTPUT_FOREIGN");
    assert_eq!(fs::read_dir(foreign).unwrap().count(), 1);
    let mut altered = old.clone();
    altered.push(b' ');
    fs::write(&index, &altered).unwrap();
    assert_eq!(call(approve.clone())[1], "LR_SOURCE_REVIEW_STALE");
    assert_eq!(fs::read(&index).unwrap(), altered);
    fs::write(&index, &old).unwrap();
    fs::rename(source.join("B.jpg"), source.join("C.jpg")).unwrap();
    assert_eq!(call(approve.clone())[1], "LR_SOURCE_REVIEW_STALE");
    assert_eq!(fs::read(&index).unwrap(), old);
    approve["source_guard"] = json!(call(job.clone())[5]);
    assert_eq!(call(approve.clone())[0], "OK");
    assert_eq!(call(approve)[1], "LR_SOURCE_REVIEW_STALE");
    let mut ratings = job.clone();
    ratings["photos"][0]["rating"] = json!(4);
    assert_eq!(call(ratings)[0], "OK");
    let updated = fs::read(&index).unwrap();
    fs::remove_file(source.join("C.jpg")).unwrap();
    put("D.jpg");
    let changes = call(job.clone());
    assert_eq!(changes[0], "REVIEW");
    assert!(changes[2].contains("D.jpg") && changes[2].contains("C.jpg"));
    fs::remove_file(source.join("D.jpg")).unwrap();
    fs::write(source.join("C.jpg"), b"replacement").unwrap();
    assert_eq!(call(job.clone())[0], "REVIEW");
    assert_eq!(fs::read(&index).unwrap(), updated);
    fs::write(source.join("A.jpg"), b"different session").unwrap();
    assert_eq!(call(job.clone())[1], "LR_SOURCE_SET_MISMATCH");
    assert_eq!(fs::read(&index).unwrap(), updated);
    let mut swapped: Value = serde_json::from_slice(&updated).unwrap();
    swapped["files"]["C.jpg"] = swapped["files"]["A.jpg"].clone();
    fs::write(&index, swapped.to_string()).unwrap();
    assert_eq!(call(job)[1], "LR_PREVIEW_MAPPING_MISMATCH");
    assert_eq!(fs::read_to_string(&index).unwrap(), swapped.to_string());
}

#[test]
fn source_folder_indexes_all_originals_and_refreshes_only_their_annotations() {
    let profile = tempfile::tempdir().unwrap();
    let source = profile.path().join("source");
    fs::create_dir(&source).unwrap();
    let fixture = include_bytes!("../../../../tests/fixtures/gradient-landscape.jpg");
    for name in [
        "chosen.jpg",
        "chosen.jpeg",
        "rejected.jpg",
        "uncatalogued.jpg",
    ] {
        fs::write(source.join(name), fixture).unwrap();
    }
    fs::write(source.join("sidecar.xmp"), b"not a photo").unwrap();
    let originals = || {
        [
            "chosen.jpg",
            "chosen.jpeg",
            "rejected.jpg",
            "uncatalogued.jpg",
            "sidecar.xmp",
        ]
        .map(|name| {
            let file = source.join(name);
            (
                fs::read(&file).unwrap(),
                fs::metadata(file).unwrap().modified().unwrap(),
            )
        })
    };
    let original_state = originals();
    let mut job = json!({
        "version":1,"lang":"pl","mode":"source_folder","folder":source,
        "preview_directory":".previews-local-sesja_2","quality":73,"photos":[
            {"name":"chosen.jpg","rating":3,"selected":true,"flag":1,"ai":true},
            {"name":"chosen.jpeg","rating":3,"selected":true,"flag":1,"ai":true},
            {"name":"rejected.jpg","rating":2,"selected":false,"flag":-1,"ai":false}
        ]
    });
    let reply = call_in(profile.path(), ID, job.clone());
    assert_eq!(
        (&reply[0][..], &reply[1][..]),
        ("OK", "LR_JOB_DONE"),
        "{reply:?}"
    );
    assert!(reply[2].contains("Utworzono: 4. Aktualne: 0."));
    assert_eq!(reply[5], "COUNTS_V1 4 4 0 73 4 2 3 2 1 1");
    let output = source.join(".previews-local-sesja_2");
    let phases = |id: &str| {
        let path = profile
            .path()
            .join(format!("PreviewGenerator/Logs/job-{id}.json"));
        let log: Value = serde_json::from_slice(&fs::read(path).unwrap()).unwrap();
        for key in ["decode_workers", "verify_workers"] {
            assert!((1..=4).contains(&log["counts"][key].as_u64().unwrap()));
        }
        log["phases"].clone()
    };
    let first = phases(ID);
    assert_eq!(first["verify_sources"]["operations"], 1);
    assert_eq!(first["verify_webp"]["operations"], 4);
    assert_eq!(first["verify_webp"]["failures"], 0);
    assert_eq!(first["create_staged"]["operations"], 5);
    assert_eq!(first["flush_staged"]["operations"], 5);
    assert_eq!(first["verify_staged_manifest"]["operations"], 1);
    assert_eq!(first["publish_set"]["operations"], 1);
    assert!(first["rename_output"].is_null());
    assert_eq!(Path::new(&reply[3]), output);
    assert!(!source.join(".previews-local").exists());
    let manifest = output.join("manifest-00000000000000000001.json");
    let first_bytes = fs::read(&manifest).unwrap();
    assert!(first_bytes.starts_with(b"{\n  \"summary\": {\n    \"all\": 4,"));
    let repeated = call_in(
        profile.path(),
        "4dfda5fd-1279-499b-9fec-9a9ee91f086d",
        job.clone(),
    );
    assert_eq!(repeated[0], "OK", "{repeated:?}");
    assert_eq!(repeated[5], "COUNTS_V1 4 0 4 73 4 2 3 2 1 1");
    assert_eq!(fs::read(&manifest).unwrap(), first_bytes);
    let index = || -> Value {
        serde_json::from_slice(
            &fs::read(output.join("manifest-00000000000000000001.json")).unwrap(),
        )
        .unwrap()
    };
    let saved = index();
    assert_eq!(saved["schema"], "kadrproof-manifest");
    assert_eq!(saved["version"], 3);
    assert_eq!(saved["quality"], 73);
    assert_eq!(
        saved["summary"],
        json!({"all":4,"ai":2,"combined":3,"stars":3,"ai_unknown":1,"ratings_unknown":1})
    );
    assert!(saved["lightroom"].get("rendered").is_none());
    assert_eq!(
        saved["lightroom"]["files"]["chosen.jpg"],
        json!({"rating":3,"selected":true,"flag":1,"ai":true})
    );
    assert_eq!(
        saved["lightroom"]["files"]["rejected.jpg"],
        json!({"rating":2,"selected":false,"flag":-1,"ai":false})
    );
    assert_eq!(
        saved["lightroom"]["files"]["uncatalogued.jpg"],
        json!({"rating":null,"selected":false,"flag":null,"ai":null})
    );
    assert_eq!(
        saved["display_names"],
        json!({
            "chosen.jpg":"chosen.jpg__AI__3gw.webp",
            "chosen.jpeg":"chosen.jpeg__AI__3gw.webp",
            "rejected.jpg":"rejected.jpg__POZA_AI__ODRZUCONE__2gw.webp",
            "uncatalogued.jpg":"uncatalogued.jpg__AI_NIEZNANE__OCENA_NIEZNANA.webp"
        })
    );
    let files = saved["files"].as_object().unwrap();
    assert_eq!(files.len(), 4);
    let previews = || {
        files
            .values()
            .map(|record| {
                let file = output.join(record["preview"].as_str().unwrap());
                let body = fs::read(&file).unwrap();
                assert_eq!(&body[8..12], b"WEBP");
                (body, fs::metadata(file).unwrap().modified().unwrap())
            })
            .collect::<Vec<_>>()
    };
    let preview_state = previews();
    job["quality"] = json!(90);
    job["photos"] = json!([
        {"name":"chosen.jpg","rating":1,"selected":false,"flag":-1,"ai":false},
        {"name":"chosen.jpeg","rating":0,"selected":false,"flag":-1,"ai":true},
        {"name":"uncatalogued.jpg","rating":5,"selected":true,"flag":1,"ai":true}
    ]);
    let reply = call_in(profile.path(), "39268601-ff1a-4984-adb2-543b967df841", job);
    assert_eq!(
        (&reply[0][..], &reply[1][..]),
        ("OK", "LR_JOB_DONE"),
        "{reply:?}"
    );
    assert!(reply[2].contains("Utworzono: 0. Aktualne: 4."));
    assert!(reply[2].contains("Jakość: 73. Sprawdzono: 4."));
    assert_eq!(reply[5], "COUNTS_V1 4 0 4 73 4 2 3 1 3 0");
    let second = phases("39268601-ff1a-4984-adb2-543b967df841");
    assert_eq!(second["rename_output"]["operations"], 1);
    assert!(second["create_staged"].is_null());
    let refreshed = index();
    assert_eq!(refreshed["quality"], 73);
    assert_eq!(
        refreshed["summary"],
        json!({"all":4,"ai":2,"combined":4,"stars":3,"ai_unknown":0,"ratings_unknown":0})
    );
    assert_eq!(refreshed["files"], saved["files"]);
    assert_eq!(
        refreshed["lightroom"]["files"]["uncatalogued.jpg"],
        json!({"rating":5,"selected":true,"flag":1,"ai":true})
    );
    assert_eq!(
        refreshed["lightroom"]["files"]["chosen.jpg"],
        json!({"rating":1,"selected":false,"flag":-1,"ai":false})
    );
    assert_eq!(
        refreshed["lightroom"]["files"]["rejected.jpg"],
        json!({"rating":2,"selected":false,"flag":-1,"ai":false})
    );
    assert_eq!(
        refreshed["display_names"],
        json!({
            "chosen.jpg":"chosen.jpg__POZA_AI__ODRZUCONE__1gw.webp",
            "chosen.jpeg":"chosen.jpeg__AI__ODRZUCONE__0gw.webp",
            "rejected.jpg":"rejected.jpg__POZA_AI__ODRZUCONE__2gw.webp",
            "uncatalogued.jpg":"uncatalogued.jpg__AI__5gw.webp"
        })
    );
    assert_eq!(fs::read_dir(&output).unwrap().count(), 5);
    assert_eq!(fs::read_dir(&source).unwrap().count(), 6);
    assert_eq!(previews(), preview_state);
    assert_eq!(originals(), original_state);
}

#[test]
fn source_folder_keeps_known_ai_when_refreshing_ratings_without_an_ai_source() {
    let profile = tempfile::tempdir().unwrap();
    let source = profile.path().join("source");
    fs::create_dir(&source).unwrap();
    let landscape = include_bytes!("../../../../tests/fixtures/gradient-landscape.jpg");
    for name in ["ai.jpg", "non-ai.jpg", "replaced.jpg"] {
        fs::write(source.join(name), landscape).unwrap();
    }
    let mut job = json!({
        "version":1,"lang":"en","mode":"source_folder","folder":source,"photos":[
            {"name":"ai.jpg","rating":3,"selected":true,"ai":true},
            {"name":"non-ai.jpg","rating":2,"selected":false,"ai":false},
            {"name":"replaced.jpg","rating":1,"selected":false,"ai":true,"flag":1}
        ]
    });
    let reply = call_in(profile.path(), ID, job.clone());
    assert_eq!(reply[0], "OK", "{reply:?}");

    let replacement = source.join("replacement.tmp");
    fs::write(
        &replacement,
        include_bytes!("../../../../tests/fixtures/gradient-portrait.jpg"),
    )
    .unwrap();
    fs::rename(replacement, source.join("replaced.jpg")).unwrap();
    job["photos"] = json!([
        {"name":"ai.jpg","rating":5,"selected":true,"ai":null},
        {"name":"non-ai.jpg","rating":4,"selected":false,"ai":null},
        {"name":"replaced.jpg","rating":3,"selected":false,"ai":null}
    ]);
    let review_id = "39268601-ff1a-4984-adb2-543b967df841";
    let review = call_in(profile.path(), review_id, job.clone());
    assert_eq!(review[0], "REVIEW", "{review:?}");
    assert!(review[2].contains("Changed (1) — replaced.jpg"));
    // The Lightroom bridge consumes the review and keeps one job ID for the final report.
    fs::remove_file(profile.path().join(format!("preview-{review_id}.result"))).unwrap();
    job["source_guard"] = json!(review[5]);
    let reply = call_in(profile.path(), "39268601-ff1a-4984-adb2-543b967df841", job);
    assert_eq!(reply[0], "OK", "{reply:?}");
    let log = fs::read_to_string(
        profile
            .path()
            .join(format!("PreviewGenerator/Logs/job-{review_id}.json")),
    )
    .unwrap();
    assert!(
        log.contains("LR_JOB_DONE") && !log.contains("replaced.jpg") && !log.contains(&review[5])
    );
    let index: Value = serde_json::from_slice(
        &fs::read(source.join(".previews-local/manifest-00000000000000000001.json")).unwrap(),
    )
    .unwrap();
    let photos = &index["lightroom"]["files"];
    assert_eq!(photos["ai.jpg"]["ai"], true);
    assert_eq!(photos["ai.jpg"]["rating"], 5);
    assert_eq!(photos["non-ai.jpg"]["ai"], false);
    assert_eq!(photos["non-ai.jpg"]["rating"], 4);
    assert!(photos["replaced.jpg"]["ai"].is_null());
    assert_eq!(photos["replaced.jpg"].get("flag"), Some(&Value::Null));
    assert_eq!(photos["replaced.jpg"]["rating"], 3);
    assert_eq!(
        index["display_names"],
        json!({
            "ai.jpg":"ai.jpg__AI__5gw.webp",
            "non-ai.jpg":"non-ai.jpg__POZA_AI__4gw.webp",
            "replaced.jpg":"replaced.jpg__AI_NIEZNANE__3gw.webp"
        })
    );
}

#[test]
fn source_folder_rejects_an_extra_original_when_lightroom_supplies_a_full_snapshot() {
    let profile = tempfile::tempdir().unwrap();
    let source = profile.path().join("source");
    fs::create_dir(&source).unwrap();
    let fixture = include_bytes!("../../../../tests/fixtures/gradient-landscape.jpg");
    fs::write(source.join("original.jpg"), fixture).unwrap();
    let mut job = json!({
        "version":1,"lang":"en","mode":"source_folder","folder":source,"full_snapshot":true,
        "photos":[{"name":"original.jpg","rating":2,"selected":true,"ai":true}]
    });
    let reply = call_in(profile.path(), ID, job.clone());
    assert_eq!(reply[0], "OK", "{reply:?}");
    let output = source.join(".previews-local");
    let manifest = output.join("manifest-00000000000000000001.json");
    let published = fs::read(&manifest).unwrap();

    fs::write(source.join("added.jpg"), fixture).unwrap();
    job["photos"][0]["rating"] = json!(5);
    let reply = call_in(profile.path(), "39268601-ff1a-4984-adb2-543b967df841", job);
    assert_eq!(
        (&reply[0][..], &reply[1][..]),
        ("ERROR", "LR_SELECTION_NAMES"),
        "{reply:?}"
    );
    assert_eq!(fs::read(manifest).unwrap(), published);
    assert_eq!(fs::read_dir(output).unwrap().count(), 2);
}

#[test]
fn source_folder_uses_the_default_without_catalog_annotations() {
    let profile = tempfile::tempdir().unwrap();
    let source = profile.path().join("source");
    fs::create_dir(&source).unwrap();
    fs::write(
        source.join("original.jpg"),
        include_bytes!("../../../../tests/fixtures/gradient-landscape.jpg"),
    )
    .unwrap();
    let reply = call_in(
        profile.path(),
        ID,
        json!({
            "version":1,"lang":"en","mode":"source_folder","folder":source,"photos":[]
        }),
    );
    assert_eq!(
        (&reply[0][..], &reply[1][..]),
        ("OK", "LR_JOB_DONE"),
        "{reply:?}"
    );
    assert_eq!(Path::new(&reply[3]), source.join(".previews-local"));
    let output = Path::new(&reply[3]);
    let index: Value = serde_json::from_slice(
        &fs::read(output.join("manifest-00000000000000000001.json")).unwrap(),
    )
    .unwrap();
    assert_eq!(
        index["summary"],
        json!({"all":1,"ai":null,"combined":null,"stars":0,"ai_unknown":1,"ratings_unknown":1})
    );
    assert_eq!(index.get("ai_source"), Some(&Value::Null));
    assert_eq!(reply[5], "COUNTS_V1 1 1 0 80 1 - - - - 1");
}

#[test]
fn source_folder_tracks_flags_independently_on_refresh() {
    let src = tempfile::tempdir().unwrap();
    for name in ["a.jpg", "b.jpg", "c.jpg", "outside.jpg"] {
        fs::write(
            src.path().join(name),
            include_bytes!("../../../../tests/fixtures/gradient-landscape.jpg"),
        )
        .unwrap();
    }
    let mut job = json!({
        "version":1,"lang":"pl","mode":"source_folder","folder":src.path(),
        "full_snapshot":true,"ai_source":"partial_import","photos":[
            {"name":"a.jpg","rating":0,"selected":false,"flag":1,"ai":true},
            {"name":"b.jpg","rating":4,"selected":true,"flag":0,"ai":true},
            {"name":"c.jpg","rating":3,"selected":false,"flag":-1,"ai":true},
            {"name":"outside.jpg","rating":null,"selected":false,"flag":null,"ai":false}
        ]
    });
    let first = call(job.clone());
    assert_eq!(first[0], "OK", "{first:?}");
    let manifest = Path::new(&first[3]).join("manifest-00000000000000000001.json");
    let read = || serde_json::from_slice::<Value>(&fs::read(&manifest).unwrap()).unwrap();
    let before = read();
    assert_eq!(before["lightroom"]["files"]["a.jpg"]["flag"], 1);
    assert_eq!(before["lightroom"]["files"]["b.jpg"]["flag"], 0);
    assert_eq!(before["lightroom"]["files"]["c.jpg"]["flag"], -1);
    job["photos"][0]["flag"] = Value::Null;
    job["photos"][1]["flag"] = json!(1);
    job["photos"][2].as_object_mut().unwrap().remove("flag");
    let refresh = call(job.clone());
    assert_eq!(refresh[0], "OK", "{refresh:?}");
    let after = read();
    let mut expected = before["lightroom"]["files"].clone();
    expected["b.jpg"]["flag"] = json!(1);
    assert_eq!(after["lightroom"]["files"], expected);
    assert_eq!(after["files"], before["files"]);
    assert_eq!(refresh[5], "COUNTS_V1 4 0 4 80 4 3 2 2 1 1");

    job["photos"][0]["flag"] = json!(0);
    job["photos"][1]["flag"] = json!(-1);
    job["photos"][2]["flag"] = json!(0);
    let cleared = call(job.clone());
    assert_eq!(cleared[0], "OK", "{cleared:?}");
    expected["a.jpg"]["flag"] = json!(0);
    expected["b.jpg"]["flag"] = json!(-1);
    expected["c.jpg"]["flag"] = json!(0);
    assert_eq!(read()["lightroom"]["files"], expected);
    assert_eq!(read()["files"], before["files"]);
    assert_eq!(cleared[5], "COUNTS_V1 4 0 4 80 4 3 2 0 1 1");

    // An original removed from the catalog has no current flag or rating.
    job["photos"][0]["selected"] = json!(true);
    job["photos"][1] = json!({
        "name":"b.jpg","rating":null,"selected":false,"flag":null,"ai":false
    });
    let removed = call(job.clone());
    assert_eq!(removed[0], "OK", "{removed:?}");
    let outside = read();
    assert_eq!(
        outside["lightroom"]["files"]["b.jpg"].get("flag"),
        Some(&Value::Null)
    );
    job["photos"][0]["flag"] = json!(2);
    assert_eq!(call(job)[1], "LR_JOB_SELECTION");
    assert_eq!(read(), outside);
}

#[test]
fn library_counts_picks_separately_and_clears_only_explicit_zeroes() {
    let src = tempfile::tempdir().unwrap();
    for name in ["a.jpg", "b.jpg", "c.jpg"] {
        fs::write(
            src.path().join(name),
            include_bytes!("../../../../tests/fixtures/gradient-landscape.jpg"),
        )
        .unwrap();
    }
    let mut job = json!({
        "version":1,"lang":"en","mode":"generate","quality":80,"folder":src.path(),"photos":[
            {"name":"a.jpg","rating":0,"selected":false,"flag":1},
            {"name":"b.jpg","rating":0,"selected":false,"flag":-1},
            {"name":"c.jpg","rating":0,"selected":true,"flag":0}
        ]
    });
    let first = call(job.clone());
    assert_eq!(first[0], "OK", "{first:?}");
    assert_eq!(first[5], "COUNTS_V1 3 3 0 80 3 - 0 1 1 1");
    let manifest = Path::new(&first[3]).join("manifest-00000000000000000001.json");
    let read = || serde_json::from_slice::<Value>(&fs::read(&manifest).unwrap()).unwrap();
    let before = read();
    assert_eq!(before["lightroom"]["files"]["a.jpg"]["flag"], 1);
    job["mode"] = json!("ratings");
    job["photos"][0]["flag"] = json!(0);
    job["photos"][1].as_object_mut().unwrap().remove("flag");
    let changed = call(job.clone());
    assert_eq!(changed[0], "OK", "{changed:?}");
    assert_eq!(changed[5], "COUNTS_V1 3 0 3 80 3 - 0 0 1 2");
    let after = read();
    assert_eq!(after["files"], before["files"]);
    assert_eq!(after["lightroom"]["files"]["a.jpg"]["flag"], 0);
    assert_eq!(after["lightroom"]["files"]["b.jpg"]["flag"], -1);
    job["photos"][0]["flag"] = json!(2);
    let error = call(job);
    assert_eq!(error[1], "LR_JOB_SELECTION");
    assert!(error[5].is_empty());
    assert_eq!(read(), after);
}

#[test]
fn classic_ratings_refresh_preserves_ai_and_flags_from_a_source_folder() {
    let profile = tempfile::tempdir().unwrap();
    let source = profile.path().join("source");
    fs::create_dir(&source).unwrap();
    fs::write(
        source.join("chosen.jpg"),
        include_bytes!("../../../../tests/fixtures/gradient-landscape.jpg"),
    )
    .unwrap();
    let reply = call_in(
        profile.path(),
        ID,
        json!({
            "version":1,"lang":"pl","mode":"source_folder","folder":source,"ai_source":"flags",
            "photos":[{"name":"chosen.jpg","rating":3,"selected":true,"flag":1,"ai":true}]
        }),
    );
    assert_eq!(reply[0], "OK", "{reply:?}");
    let output = source.join(".previews-local");
    let manifest = output.join("manifest-00000000000000000001.json");
    let mut legacy: Value = serde_json::from_slice(&fs::read(&manifest).unwrap()).unwrap();
    legacy.as_object_mut().unwrap().remove("display_names");
    legacy.as_object_mut().unwrap().remove("summary");
    fs::write(&manifest, serde_json::to_vec(&legacy).unwrap()).unwrap();

    let preview = output.join(legacy["files"]["chosen.jpg"]["preview"].as_str().unwrap());
    let before = fs::read(&preview).unwrap();
    let modified = fs::metadata(&preview).unwrap().modified().unwrap();
    let ratings_job = json!({
        "version":1,"lang":"pl","mode":"ratings","folder":source,
        "photos":[{"name":"chosen.jpg","rating":3,"selected":true}]
    });
    let reply = call_in(
        profile.path(),
        "39268601-ff1a-4984-adb2-543b967df841",
        ratings_job.clone(),
    );
    assert_eq!(reply[0], "OK", "{reply:?}");
    let index: Value = serde_json::from_slice(&fs::read(&manifest).unwrap()).unwrap();
    assert_eq!(index["lightroom"], legacy["lightroom"]);
    assert_eq!(reply[5], "COUNTS_V1 1 0 1 80 1 1 1 1 0 0");
    assert_eq!(index["ai_source"], "flags");
    assert_eq!(
        index["summary"],
        json!({"all":1,"ai":1,"combined":1,"stars":1,"ai_unknown":0,"ratings_unknown":0})
    );
    assert_eq!(
        index["display_names"],
        json!({"chosen.jpg":"chosen.jpg__AI__3gw.webp"})
    );
    let pretty_bytes = fs::read(&manifest).unwrap();
    assert!(pretty_bytes.starts_with(b"{\n  \""));
    fs::write(&manifest, serde_json::to_vec(&index).unwrap()).unwrap();
    for id in [
        "dc4db529-9beb-45ac-9e45-ad7bbae815f2",
        "934a0426-71be-4c7e-9107-b7772eeb6de4",
    ] {
        let reply = call_in(profile.path(), id, ratings_job.clone());
        assert_eq!(reply[0], "OK", "{reply:?}");
        assert_eq!(fs::read(&manifest).unwrap(), pretty_bytes);
    }

    let mut ratings_job = ratings_job;
    ratings_job["photos"][0]["rating"] = json!(0);
    let reply = call_in(
        profile.path(),
        "4f463170-fac9-4478-b587-4d024394c029",
        ratings_job,
    );
    assert_eq!(reply[0], "OK", "{reply:?}");
    assert!(fs::read(&manifest).unwrap().starts_with(b"{\n  \""));
    let index: Value = serde_json::from_slice(&fs::read(&manifest).unwrap()).unwrap();
    assert_eq!(index["ai_source"], "flags");
    assert_eq!(
        index["summary"],
        json!({"all":1,"ai":1,"combined":1,"stars":0,"ai_unknown":0,"ratings_unknown":0})
    );
    assert_eq!(
        index["lightroom"]["files"]["chosen.jpg"],
        json!({"rating":0,"selected":true,"flag":1,"ai":true})
    );
    assert_eq!(
        index["display_names"],
        json!({"chosen.jpg":"chosen.jpg__AI__0gw.webp"})
    );
    assert_eq!(index["files"], legacy["files"]);
    assert_eq!(fs::read(&preview).unwrap(), before);
    assert_eq!(
        fs::metadata(&preview).unwrap().modified().unwrap(),
        modified
    );
    assert_eq!(fs::read_dir(&output).unwrap().count(), 2);
}

#[test]
fn source_folder_rejects_names_outside_the_preview_directory_contract() {
    for name in [
        ".previews-local-../sibling",
        ".previews-local-",
        ".previews-local-_name",
        ".previews-local-UPPER",
        ".previews-local-123456789012345678901234567890123",
        "..\\originals",
    ] {
        let profile = tempfile::tempdir().unwrap();
        let source = profile.path().join("source");
        fs::create_dir(&source).unwrap();
        fs::write(source.join("original.jpg"), b"unused").unwrap();
        let reply = call_in(
            profile.path(),
            ID,
            json!({
                "version":1,"lang":"pl","mode":"source_folder","folder":source,
                "preview_directory":name,"photos":[{"name":"original.jpg","selected":true}]
            }),
        );
        assert_eq!(
            (&reply[0][..], &reply[1][..]),
            ("ERROR", "LR_OUTPUT_NAME"),
            "{reply:?}"
        );
        assert_eq!(fs::read_dir(&source).unwrap().count(), 1);
    }
}

#[test]
fn folder_export_refuses_an_incomplete_source_list_or_missing_rendered_copy() {
    let profile = tempfile::tempdir().unwrap();
    let source = profile.path().join("source");
    let dest = profile.path().join("destination");
    for path in [&source, &dest] {
        fs::create_dir(path).unwrap();
    }
    for name in ["chosen.jpg", "unlisted.jpg"] {
        fs::write(source.join(name), b"irrelevant before validation").unwrap();
    }
    fs::write(dest.join("chosen.jpg"), b"unused").unwrap();
    let mut job = json!({"version":1,"lang":"en","mode":"folder_export","folder":source,"destination":dest,
        "photos":[{"name":"chosen.jpg","rating":0,"selected":true}]
    });
    let reply = call_in(profile.path(), ID, job.clone());
    assert_eq!(reply[1], "LR_SELECTION_NAMES");
    assert!(!dest.join(".previews-local").exists());
    fs::remove_file(dest.join("chosen.jpg")).unwrap();
    job["photos"]
        .as_array_mut()
        .unwrap()
        .push(json!({"name":"unlisted.jpg","selected":false}));
    let reply = call_in(profile.path(), "39268601-ff1a-4984-adb2-543b967df841", job);
    assert_eq!(reply[1], "LR_EXPORT_FILE_UNAVAILABLE");
    assert!(!dest.join(".previews-local").exists());
}

#[test]
fn export_defaults_to_eighty_and_accepts_quality_from_one_to_one_hundred() {
    for (quality, expected) in [
        (None, 80),
        (Some(1), 1),
        (Some(100), 100),
        (Some(0), 0),
        (Some(101), 0),
    ] {
        let dest = tempfile::tempdir().unwrap();
        fs::write(
            dest.path().join("export.jpg"),
            include_bytes!("../../../../tests/fixtures/gradient-landscape.jpg"),
        )
        .unwrap();
        let mut job = json!({
            "version":1,"lang":"pl","mode":"export","folder":dest.path(),
            "photos":[{"name":"export.jpg","selected":true,"rating":0}]
        });
        if let Some(quality) = quality {
            job["quality"] = json!(quality);
        }
        let reply = call(job);
        let output = dest.path().join(".previews-local");
        if expected == 0 {
            assert_eq!(
                (&reply[0][..], &reply[1][..]),
                ("ERROR", "KADR_QUALITY_RANGE"),
                "{reply:?}"
            );
            assert!(!output.exists());
        } else {
            assert_eq!(
                (&reply[0][..], &reply[1][..]),
                ("OK", "LR_JOB_DONE"),
                "{reply:?}"
            );
            let manifest: Value = serde_json::from_slice(
                &fs::read(output.join("manifest-00000000000000000001.json")).unwrap(),
            )
            .unwrap();
            assert_eq!(manifest["quality"], expected);
        }
    }
}

#[test]
fn export_must_use_the_rendered_folder_and_only_selected_entries() {
    let dest = tempfile::tempdir().unwrap();
    let job = json!({
        "version":1,"lang":"en","mode":"export","folder":dest.path(),"destination":null,
        "quality":80,"photos":[{"name":"export.jpg","selected":false,"rating":0}]
    });
    assert_eq!(call(job.clone())[1], "LR_JOB_SELECTION");
    let mut invalid = job;
    invalid["photos"][0]["selected"] = json!(true);
    invalid["destination"] = json!(dest.path());
    assert_eq!(call(invalid)[1], "LR_JOB_FORMAT");
    assert!(!dest.path().join(".previews-local").exists());
}

#[test]
fn ratings_without_a_saved_set_ask_to_generate_previews_first() {
    let source = tempfile::tempdir().unwrap();
    fs::write(
        source.path().join("photo.jpg"),
        include_bytes!("../../../../tests/fixtures/gradient-landscape.jpg"),
    )
    .unwrap();
    for (lang, instruction) in [
        ("pl", "Najpierw wygeneruj"),
        ("en", "Generate previews first"),
    ] {
        let reply = call(json!({
            "version":1,"lang":lang,"mode":"ratings","folder":source.path(),
            "photos":[{"name":"photo.jpg","selected":true,"rating":1}]
        }));
        assert_eq!(reply[1], "LR_SELECTION_MISSING");
        assert!(reply[2].contains(instruction), "{reply:?}");
    }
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
            "installedVersion": env!("CARGO_PKG_VERSION"),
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
