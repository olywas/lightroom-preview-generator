//! Local, opt-in support snapshot. Neither log bodies nor arbitrary paths are
//! forwarded. A damaged or busy log must not hide the rest of the evidence.
use super::{COMPONENT, MAX_RECORD_BYTES, discard, lock, log_directory, make_directory, valid_id};
use serde_json::{Value, json};
use std::fs::{self, File};
use std::io::{self, Read, Write};
use std::os::windows::fs::{MetadataExt, OpenOptionsExt};
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};
use windows_sys::Win32::Foundation::{GENERIC_READ, GENERIC_WRITE};
use windows_sys::Win32::Storage::FileSystem::{
    DELETE, FILE_ATTRIBUTE_REPARSE_POINT, FILE_FLAG_OPEN_REPARSE_POINT, FILE_SHARE_DELETE,
    FILE_SHARE_READ, FILE_SHARE_WRITE,
};

const SCHEMA: &str = "preview-generator-diagnostics-v1";
const MAX_REPORT: usize = 4 * 1024 * 1024;
const KEEP: usize = 6;
const LIGHTROOM: &str = "PreviewGeneratorLightroom";

fn read_bounded(path: &Path, limit: u64, for_cleanup: bool) -> io::Result<(File, Vec<u8>)> {
    let (access, share) = if for_cleanup {
        (GENERIC_READ | DELETE, FILE_SHARE_READ)
    } else {
        (
            GENERIC_READ,
            FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
        )
    };
    let file = File::options()
        .read(true)
        .access_mode(access)
        .share_mode(share)
        .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
        .open(path)?;
    let metadata = file.metadata()?;
    if !metadata.is_file()
        || metadata.len() > limit
        || metadata.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0
    {
        return Err(io::ErrorKind::InvalidData.into());
    }
    let mut bytes = Vec::new();
    (&file).take(limit + 1).read_to_end(&mut bytes)?;
    if bytes.len() as u64 > limit {
        return Err(io::ErrorKind::InvalidData.into());
    }
    Ok((file, bytes))
}

fn code(value: &str) -> bool {
    value.len() <= 96
        && (value == "OK" || value.starts_with("LR_") || value.starts_with("KADR_"))
        && value
            .bytes()
            .all(|b| b.is_ascii_uppercase() || b.is_ascii_digit() || b == b'_')
}

fn phase(key: &str) -> bool {
    matches!(
        key,
        "parse"
            | "check"
            | "install"
            | "generate"
            | "ratings"
            | "replace"
            | "export"
            | "folder_export"
            | "source_folder"
            | "catalog"
            | "progress"
            | "render"
            | "retry"
            | "statistics"
            | "updates"
            | "worker"
            | "diagnostics"
            | "unknown"
            | "session"
            | "output"
            | "scan"
            | "lightroom"
            | "read"
            | "decode"
            | "publish"
            | "create_staging"
            | "read_job"
            | "parse_job"
            | "run_job"
            | "inspect_sources"
            | "inspect_rendered"
            | "inspect_existing_webp"
            | "open_source_folder"
            | "read_attributes"
            | "read_source"
            | "read_manifest"
            | "generate_webp"
            | "write_webp"
            | "write_manifest"
            | "publish_set"
            | "verify_manifest"
            | "verify_rendered"
            | "verify_set"
            | "verify_sources"
            | "verify_webp"
            | "create_temporary"
            | "write_temporary"
            | "flush_temporary"
            | "reopen_temporary"
            | "identify_temporary"
            | "verify_temporary"
            | "retry_without_writer"
            | "rename_output"
            | "finish_output"
            | "track_output"
            | "rename_output_directory"
            | "create_lock"
            | "open_parent"
            | "open_output"
            | "publish_manifest"
            | "publish_directory"
            | "retry_rename"
            | "discard_temporary"
            | "verify_replacement_target"
            | "retry_create"
            | "retry_flush"
            | "retry_track"
    )
}

fn sanitize(input: &Value) -> Value {
    let mut out = json!({});
    for (key, value) in input.as_object().into_iter().flatten() {
        let text = value.as_str().unwrap_or_default();
        let allowed = match key.as_str() {
            "component" => matches!(text, COMPONENT | LIGHTROOM),
            "version" => super::super::valid_version(text),
            "event_id" | "client_event_id" | "job_id" => valid_id(text),
            "code" | "cause_code" => code(text),
            "stage" | "operation" => phase(text),
            "status" => matches!(text, "RUNNING" | "OK" | "ERROR" | "UPDATE" | "CANCELLED"),
            "cancelled" | "cancel_requested" => value.is_boolean(),
            "entryStatus" | "diskStatus" | "catalogStatus" | "membershipStatus"
            | "ratingsStatus" | "flagsStatus" | "selectionStatus" => {
                matches!(text, "complete" | "partial" | "unavailable")
            }
            "os_code"
            | "libraw_status"
            | "count"
            | "elapsed_ms"
            | "max_ms"
            | "operations"
            | "failures"
            | "slow_operations"
            | "additional_errors"
            | "last_progress_ms_ago"
            | "unix_time"
            | "requested"
            | "total"
            | "generated"
            | "skipped"
            | "failed"
            | "unprocessed"
            | "quality"
            | "selected"
            | "rejected"
            | "ai_known"
            | "exported"
            | "entryCount"
            | "fileCount"
            | "folderCount"
            | "originalCount"
            | "rawCount"
            | "jpegCount"
            | "xmpCount"
            | "otherCount"
            | "catalogCount"
            | "pickedCount"
            | "rejectedCount"
            | "ratedCount"
            | "selectedCount"
            | "selectedRatedCount"
            | "selectedVirtualCount"
            | "selectedUnknownCount"
            | "processed"
            | "idleMs"
            | "exitCode" => value.is_i64() || value.is_u64(),
            _ => false,
        };
        if allowed {
            out[key] = value.clone();
        }
    }
    out
}

fn event(raw: &[u8], id: Option<&str>) -> Option<Value> {
    let source: Value = serde_json::from_slice(raw).ok()?;
    let mut row = sanitize(&source);
    row["unix_time"].as_u64()?;
    match id {
        Some(id)
            if row["component"] == COMPONENT && row["job_id"] == id && row["event_id"] == id => {}
        // The 0.1.1 update client wrote only a job ID and a null event ID.
        Some(id)
            if row["component"] == COMPONENT
                && row["job_id"] == id
                && source.get("event_id") == Some(&Value::Null)
                && row["version"] == "0.1.1"
                && row["stage"] == "check"
                && row["code"] == "LR_UPDATE_CLIENT" =>
        {
            row["status"] = "ERROR".into();
        }
        None if row["component"] == LIGHTROOM && row["code"].is_string() => {}
        _ => return None,
    }
    for field in ["counts", "statuses"] {
        if source[field].is_object() {
            row[field] = sanitize(&source[field]);
        }
    }
    if let Some(errors) = source["errors"].as_array() {
        row["errors"] = Value::Array(errors.iter().take(8).map(sanitize).collect());
    }
    for field in ["phases", "active_ms", "communication_errors"] {
        for (key, value) in source[field].as_object().into_iter().flatten() {
            if field == "phases" && phase(key) {
                row[field][key] = sanitize(value);
            } else if (field == "active_ms" && phase(key) && value.is_u64())
                || (field == "communication_errors"
                    && code(key)
                    && (value.is_i64() || value.is_null()))
            {
                row[field][key] = value.clone();
            }
        }
    }
    Some(row)
}

fn snapshot(dir: &Path, id: &str) -> io::Result<Vec<u8>> {
    let mut events = Vec::new();
    let mut skipped = 0usize;
    let mut files = Vec::new();
    for item in fs::read_dir(dir)?.flatten() {
        let name = item.file_name().to_string_lossy().into_owned();
        let worker = name
            .strip_prefix("job-")
            .or_else(|| name.strip_prefix("running-"))
            .and_then(|s| s.strip_suffix(".json"))
            .filter(|s| valid_id(s));
        let segment = name
            .strip_prefix("lightroom-")
            .and_then(|s| s.strip_suffix(".jsonl"))
            .is_some_and(|s| !s.is_empty() && s.bytes().all(|b| b.is_ascii_digit() || b == b'-'));
        if worker.is_none() && !segment {
            continue;
        }
        if let Ok(meta) = item.metadata()
            && meta.is_file()
            && meta.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT == 0
        {
            files.push((
                meta.last_write_time(),
                item.path(),
                worker.map(str::to_string),
            ));
        }
    }
    files.sort_unstable_by_key(|item| std::cmp::Reverse(item.0));
    skipped += files.len().saturating_sub(300);
    let mut budget = 5 * 1024 * 1024;
    for (_, path, job) in files.into_iter().take(300) {
        let limit = if job.is_some() {
            MAX_RECORD_BYTES
        } else {
            65536
        };
        let Ok((_, bytes)) = read_bounded(&path, limit, false) else {
            skipped += 1;
            continue;
        };
        if bytes.len() > budget {
            skipped += 1;
            continue;
        }
        budget -= bytes.len();
        if let Some(job) = job {
            if let Some(row) = event(&bytes, Some(&job)) {
                events.push(row);
            } else {
                skipped += 1;
            }
        } else {
            for line in bytes.split_inclusive(|b| *b == b'\n') {
                if line.ends_with(b"\n")
                    && let Some(row) = event(line, None)
                {
                    events.push(row);
                } else {
                    skipped += 1;
                }
            }
        }
    }
    events.sort_by_key(|row| row["unix_time"].as_u64());
    let mut budget = MAX_REPORT - 4096;
    let mut kept = 0;
    for row in events.iter().rev() {
        let size = serde_json::to_vec_pretty(row)?.len();
        if size > budget {
            break;
        }
        budget -= size;
        kept += 1;
    }
    skipped += events.len() - kept;
    events.drain(..events.len() - kept);
    let last_failure = events.iter().rev().find(|row| row["status"] == "ERROR");
    let last_error = last_failure.map(|row| {
        json!({
            "job_id":row["job_id"], "unix_time":row["unix_time"], "code":row["code"],
            "errors":row["errors"], "communication_errors":row["communication_errors"]
        })
    });
    let mut snapshot = json!({
        "schema":SCHEMA,"report_id":id,"version":env!("CARGO_PKG_VERSION"),
        "unix_time":SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default().as_secs(),
        "platform":std::env::consts::OS,"arch":std::env::consts::ARCH,
        "events":events,"skipped":skipped,"last_worker_error":last_error
    });
    loop {
        let bytes = serde_json::to_vec_pretty(&snapshot)?;
        if bytes.len() <= MAX_REPORT {
            return Ok(bytes);
        }
        let rows = snapshot["events"].as_array_mut().unwrap();
        let cut = rows.len().div_ceil(8);
        rows.drain(..cut);
        skipped += cut;
        snapshot["skipped"] = skipped.into();
    }
}

fn rotate_reports(dir: &Path, current: &Path) -> io::Result<()> {
    let mut reports = Vec::new();
    for item in fs::read_dir(dir)?.flatten() {
        let name = item.file_name();
        let id = name
            .to_str()
            .and_then(|s| s.strip_prefix("diagnostics-"))
            .and_then(|s| s.strip_suffix(".json"))
            .filter(|s| valid_id(s));
        let Some(id) = id else { continue };
        if item.path() == current {
            continue;
        }
        let Ok((file, bytes)) = read_bounded(&item.path(), MAX_REPORT as u64, true) else {
            continue;
        };
        if let Ok(row) = serde_json::from_slice::<Value>(&bytes)
            && row["schema"] == SCHEMA
            && row["report_id"] == id
            && row["events"].is_array()
        {
            reports.push((file.metadata()?.last_write_time(), file));
        }
    }
    reports.sort_by_key(|(time, _)| *time);
    for (_, file) in reports.iter().take(reports.len().saturating_sub(KEEP - 1)) {
        discard(file)?;
    }
    Ok(())
}

fn write_report(id: &str) -> io::Result<PathBuf> {
    let (logs, _guards) = log_directory()?;
    let dir = logs.with_file_name("Reports");
    let _reports = make_directory(&dir)?;
    let _lock = lock(&dir.join(".report.lock"))?;
    let bytes = snapshot(&logs, id)?;
    let path = dir.join(format!("diagnostics-{id}.json"));
    let mut file = File::options()
        .write(true)
        .create_new(true)
        .share_mode(0)
        .access_mode(GENERIC_WRITE | DELETE)
        .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
        .open(&path)?;
    if let Err(error) = file.write_all(&bytes).and_then(|_| file.sync_all()) {
        let _ = discard(&file);
        return Err(error);
    }
    let _ = rotate_reports(&dir, &path);
    Ok(path)
}

pub(crate) fn export(id: &str) -> io::Result<bool> {
    let mut reply = File::create_new(std::env::temp_dir().join(format!("preview-{id}.result")))?;
    match write_report(id) {
        Ok(path) => {
            writeln!(
                reply,
                "OK\nLR_DIAGNOSTICS_REPORT_READY\nZapisano raport diagnostyczny.\n\n{}",
                super::super::one_line(&path.to_string_lossy())
            )?;
            Ok(true)
        }
        Err(error) => {
            let communication = super::CommunicationErrors::default();
            communication.record("LR_DIAGNOSTICS_REPORT_WRITE_FAILED", &error);
            let _ = super::write_job(
                id,
                &super::super::error("LR_DIAGNOSTICS_REPORT_WRITE_FAILED", false),
                "diagnostics",
                std::time::Duration::ZERO,
                Default::default(),
                communication,
            );
            writeln!(
                reply,
                "ERROR\nLR_DIAGNOSTICS_REPORT_WRITE_FAILED\nNie można zapisać raportu. Sprawdź miejsce i dostęp do profilu użytkownika. [{id}]\n\n"
            )?;
            Ok(false)
        }
    }
}
