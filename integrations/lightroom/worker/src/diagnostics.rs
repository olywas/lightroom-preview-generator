use super::{Reply, valid_id};
pub(super) mod report;
use crate::engine::metrics::{Metrics, MetricsData, io_reason, milliseconds};
use serde::Serialize;
use std::collections::BTreeMap;
use std::fs::{self, File};
use std::io::{self, Read, Write};
use std::os::windows::fs::{MetadataExt, OpenOptionsExt};
use std::os::windows::io::AsRawHandle;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, mpsc};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use windows_sys::Win32::Foundation::GENERIC_READ;
use windows_sys::Win32::Storage::FileSystem::{
    DELETE, FILE_ATTRIBUTE_REPARSE_POINT, FILE_DISPOSITION_INFO, FILE_FLAG_BACKUP_SEMANTICS,
    FILE_FLAG_DELETE_ON_CLOSE, FILE_FLAG_OPEN_REPARSE_POINT, FILE_READ_ATTRIBUTES, FILE_SHARE_READ,
    FILE_SHARE_WRITE, FileDispositionInfo, SetFileInformationByHandle,
};

const COMPONENT: &str = "PreviewGeneratorWorker";
const MAX_FILES: usize = 256;
const MAX_RECORD_BYTES: u64 = 16 * 1024;

#[derive(Default)]
pub(super) struct CommunicationErrors {
    records: Mutex<CommunicationRecords>,
    cancelled: std::sync::atomic::AtomicBool,
}

#[derive(Default)]
struct CommunicationRecords {
    codes: BTreeMap<&'static str, Option<i32>>,
    details: Vec<CommunicationFailure>,
    additional: usize,
}

#[derive(Eq, PartialEq, Serialize)]
struct CommunicationCause {
    code: &'static str,
    stage: &'static str,
    role: &'static str,
    operation: &'static str,
    reason: &'static str,
    #[serde(skip_serializing_if = "Option::is_none")]
    os_code: Option<i32>,
}

#[derive(Serialize)]
struct CommunicationFailure {
    #[serde(flatten)]
    cause: CommunicationCause,
    count: usize,
}

impl CommunicationErrors {
    pub(super) fn note_cancel(&self) {
        self.cancelled
            .store(true, std::sync::atomic::Ordering::Relaxed);
    }

    pub(super) fn record(&self, code: &'static str, error: &io::Error) {
        if let Ok(mut records) = self.records.lock() {
            records.codes.entry(code).or_insert(error.raw_os_error());
        }
    }

    pub(super) fn record_step(
        &self,
        code: &'static str,
        role: &'static str,
        operation: &'static str,
        error: &io::Error,
    ) {
        let cause = CommunicationCause {
            code,
            stage: "communication",
            role,
            operation,
            reason: io_reason(error),
            os_code: error.raw_os_error(),
        };
        if let Ok(mut records) = self.records.lock() {
            records.codes.entry(code).or_insert(cause.os_code);
            if let Some(record) = records
                .details
                .iter_mut()
                .find(|record| record.cause == cause)
            {
                record.count = record.count.saturating_add(1);
            } else if records.details.len() < 8 {
                records
                    .details
                    .push(CommunicationFailure { cause, count: 1 });
            } else {
                records.additional = records.additional.saturating_add(1);
            }
        }
    }

    fn add_to(&self, record: &mut serde_json::Value, running: bool) {
        if let Ok(records) = self.records.lock() {
            if running || !records.codes.is_empty() {
                record["communication_errors"] = serde_json::json!(records.codes);
            }
            if !records.details.is_empty() {
                record["communication_details"] = serde_json::json!(records.details);
            }
            if records.additional != 0 {
                record["additional_communication_errors"] = records.additional.into();
            }
        }
    }
}

fn stamp(record: &mut serde_json::Value, time: Duration) {
    record["unix_time"] = time.as_secs().into();
    record["unix_ms"] = milliseconds(time).into();
}

fn record_bytes(record: serde_json::Value) -> io::Result<Vec<u8>> {
    let bytes = serde_json::to_vec(&record)?;
    if bytes.len() as u64 <= MAX_RECORD_BYTES {
        return Ok(bytes);
    }
    let mut minimal = serde_json::json!({"truncated": true});
    for key in [
        "component",
        "version",
        "event_id",
        "job_id",
        "stage",
        "status",
        "code",
        "cancel_requested",
        "unix_time",
        "unix_ms",
        "elapsed_ms",
        "counts",
    ] {
        if let Some(value) = record.get(key) {
            minimal[key] = value.clone();
        }
    }
    let bytes = serde_json::to_vec(&minimal)?;
    if bytes.len() as u64 <= MAX_RECORD_BYTES {
        Ok(bytes)
    } else {
        Err(io::ErrorKind::InvalidData.into())
    }
}

fn log_directory() -> io::Result<(PathBuf, [File; 3])> {
    let profile = PathBuf::from(std::env::var_os("LOCALAPPDATA").ok_or(io::ErrorKind::NotFound)?);
    let user = guard_directory(&profile)?;
    let app = profile.join("PreviewGenerator");
    let application = make_directory(&app)?;
    let dir = app.join("Logs");
    let logs = make_directory(&dir)?;
    Ok((dir, [user, application, logs]))
}

// Keep a local last-known state even when the network call has not returned.
// The read guard pins the file against replacement. No write/delete
// handle is held between samples, so a ZIP reader can collect a stalled job.
pub(super) struct Running {
    pin: File,
    path: PathBuf,
    _guards: [File; 3],
    started: Instant,
}

impl Running {
    pub(super) fn start(id: &str) -> io::Result<Self> {
        let (dir, guards) = log_directory()?;
        let path = dir.join(format!("running-{id}.json"));
        let _lock = lock(&dir.join(".worker-log.lock"))?;
        let pin = File::options()
            .access_mode(GENERIC_READ)
            .write(true)
            .create_new(true)
            .share_mode(FILE_SHARE_READ | FILE_SHARE_WRITE)
            .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
            .open(&path)?;
        rotate(&dir, &path);
        Ok(Self {
            pin,
            path,
            _guards: guards,
            started: Instant::now(),
        })
    }

    fn save(
        &mut self,
        id: &str,
        stage: &str,
        requested: usize,
        metrics: &Metrics,
        communication: &CommunicationErrors,
    ) -> io::Result<()> {
        let mut record = metrics
            .snapshot(requested)
            .ok_or(io::ErrorKind::InvalidData)?;
        record["component"] = COMPONENT.into();
        record["version"] = env!("CARGO_PKG_VERSION").into();
        record["event_id"] = id.into();
        record["job_id"] = id.into();
        record["stage"] = stage.into();
        record["status"] = "RUNNING".into();
        record["cancel_requested"] = communication
            .cancelled
            .load(std::sync::atomic::Ordering::Relaxed)
            .into();
        stamp(
            &mut record,
            SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap_or_default(),
        );
        record["elapsed_ms"] = milliseconds(self.started.elapsed()).into();
        communication.add_to(&mut record, true);
        let mut bytes = record_bytes(record)?;
        // Never truncate the previous snapshot before a new one is ready.
        bytes.resize(MAX_RECORD_BYTES as usize, b' ');
        let mut writer = File::options()
            .write(true)
            .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
            .share_mode(FILE_SHARE_READ)
            .open(&self.path)?;
        let metadata = writer.metadata()?;
        if !metadata.is_file() || metadata.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0 {
            return Err(io::ErrorKind::InvalidData.into());
        }
        writer.write_all(&bytes)
    }

    pub(super) fn finish(self, id: &str) {
        drop(self.pin);
        if let Some((file, _)) = open_record(&self.path, id) {
            let _ = discard(&file);
        }
    }
}

pub(super) fn observe<T>(
    running: &mut Running,
    id: &str,
    stage: &str,
    requested: usize,
    metrics: &Metrics,
    communication: &CommunicationErrors,
    work: impl FnOnce() -> T,
) -> T {
    let mut save = || {
        if let Err(error) = running.save(id, stage, requested, metrics, communication) {
            communication.record("LR_LOG_SNAPSHOT_WRITE", &error);
        }
    };
    save();
    std::thread::scope(|scope| {
        let (stop, receiver) = mpsc::channel::<()>();
        let monitor = std::thread::Builder::new()
            .name("preview-diagnostics".into())
            .spawn_scoped(scope, move || {
                while receiver.recv_timeout(Duration::from_secs(2))
                    == Err(mpsc::RecvTimeoutError::Timeout)
                {
                    save();
                }
            });
        if let Err(error) = monitor {
            communication.record("LR_LOG_SNAPSHOT_THREAD", &error);
        }
        let result = work();
        drop(stop);
        result
    })
}

pub(super) struct LogFailure {
    pub code: &'static str,
    pub error: io::Error,
}

fn log_failure(code: &'static str) -> impl FnOnce(io::Error) -> LogFailure {
    move |error| LogFailure { code, error }
}

pub(super) fn write_job(
    id: &str,
    reply: &Reply,
    stage: &str,
    duration: Duration,
    metrics: MetricsData,
    communication: CommunicationErrors,
) -> Result<PathBuf, LogFailure> {
    write_job_record("job", id, reply, stage, duration, metrics, communication)
}

pub(super) fn write_transport(
    id: &str,
    code: &'static str,
    en: bool,
    duration: Duration,
    operation: &'static str,
    error: &io::Error,
) -> Option<PathBuf> {
    let communication = CommunicationErrors::default();
    let reply = super::error(code, en);
    communication.record_step(code, "result", operation, error);
    write_job_record(
        "transport",
        id,
        &reply,
        "communication",
        duration,
        MetricsData::default(),
        communication,
    )
    .ok()
}

fn write_job_record(
    prefix: &str,
    id: &str,
    reply: &Reply,
    stage: &str,
    duration: Duration,
    metrics: MetricsData,
    communication: CommunicationErrors,
) -> Result<PathBuf, LogFailure> {
    let (dir, _guards) =
        log_directory().map_err(log_failure("LR_DIAGNOSTICS_LOG_DIRECTORY_FAILED"))?;

    let path = dir.join(format!("{prefix}-{id}.json"));
    let code = if reply.code.len() <= 64
        && (reply.code.starts_with("LR_") || reply.code.starts_with("KADR_"))
        && reply
            .code
            .bytes()
            .all(|byte| byte.is_ascii_uppercase() || byte.is_ascii_digit() || byte == b'_')
    {
        reply.code.as_str()
    } else {
        "LR_DIAGNOSTICS_UNKNOWN_CODE"
    };
    let mut record = serde_json::json!({
        "component": COMPONENT,
        "version": env!("CARGO_PKG_VERSION"),
        "stage": stage,
        "status": if code == "LR_JOB_CANCELLED" { "CANCELLED" } else { reply.status.as_str() },
        "cancel_requested": communication.cancelled.load(std::sync::atomic::Ordering::Relaxed),
        "job_id": id,
        "code": code,
        "event_id": id,
        "elapsed_ms": milliseconds(duration),
        "counts": metrics.counts,
        "phases": metrics.phases,
        "publication": metrics.publication,
        "errors": metrics.errors,
        "additional_errors": metrics.additional_errors,
    });
    stamp(
        &mut record,
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_err(io::Error::other)
            .map_err(log_failure("LR_LOG_JOB_SERIALIZE_FAILED"))?,
    );
    if code == "LR_JOB_CANCELLED" {
        record["counts"]["cancelled"] = true.into();
    }
    if let Some(client_id) = &reply.client_event_id {
        record["client_event_id"] = serde_json::Value::String(client_id.clone());
    }
    communication.add_to(&mut record, false);
    let bytes = record_bytes(record).map_err(log_failure("LR_LOG_JOB_SERIALIZE_FAILED"))?;
    let _lock =
        lock(&dir.join(".worker-log.lock")).map_err(log_failure("LR_LOG_JOB_LOCK_FAILED"))?;
    let mut file = File::options()
        .write(true)
        .create_new(true)
        .access_mode(windows_sys::Win32::Foundation::GENERIC_WRITE | DELETE)
        .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
        .share_mode(0)
        .open(&path)
        .map_err(log_failure("LR_LOG_JOB_CREATE_FAILED"))?;
    if let Err(error) = file.write_all(&bytes) {
        let _ = discard(&file);
        return Err(LogFailure {
            code: "LR_LOG_JOB_WRITE_FAILED",
            error,
        });
    }
    drop(file);
    rotate(&dir, &path);
    Ok(path)
}

fn guard_directory(path: &Path) -> io::Result<File> {
    let directory = File::options()
        .access_mode(FILE_READ_ATTRIBUTES)
        .share_mode(FILE_SHARE_READ | FILE_SHARE_WRITE)
        .custom_flags(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT)
        .open(path)?;
    let metadata = directory.metadata()?;
    if !metadata.is_dir() || metadata.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0 {
        return Err(io::Error::other("Invalid diagnostics directory"));
    }
    Ok(directory)
}

fn make_directory(path: &Path) -> io::Result<File> {
    match fs::create_dir(path) {
        Ok(()) => {}
        Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {}
        Err(error) => return Err(error),
    }
    guard_directory(path)
}

fn lock(path: &Path) -> io::Result<File> {
    let open = || {
        File::options()
            .write(true)
            .create_new(true)
            .share_mode(0)
            .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_DELETE_ON_CLOSE)
            .open(path)
    };
    for _ in 0..15 {
        match open() {
            Ok(file) => return Ok(file),
            Err(error) if matches!(error.raw_os_error(), Some(5 | 32 | 80 | 183)) => {
                std::thread::sleep(Duration::from_millis(10))
            }
            Err(error) => return Err(error),
        }
    }
    open()
}

fn rotate(directory: &Path, current: &Path) {
    let Ok(entries) = fs::read_dir(directory) else {
        return;
    };
    let candidates: Vec<_> = entries
        .flatten()
        .filter_map(|entry| {
            let path = entry.path();
            if path == current {
                return None;
            }
            let name = entry.file_name();
            let name = name.to_str()?;
            let id = name
                .strip_prefix("job-")
                .or_else(|| name.strip_prefix("running-"))
                .or_else(|| name.strip_prefix("transport-"))?
                .strip_suffix(".json")?;
            let metadata = entry.metadata().ok()?;
            (valid_id(id)
                && metadata.is_file()
                && metadata.len() <= MAX_RECORD_BYTES
                && metadata.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT == 0)
                .then(|| (path, id.to_owned()))
        })
        .collect();
    if candidates.len() < MAX_FILES {
        return;
    }
    let mut owned: Vec<_> = candidates
        .into_iter()
        .filter_map(|(path, id)| {
            let (_, unix_time) = open_record(&path, &id)?;
            Some((unix_time, path, id))
        })
        .collect();
    owned.sort_unstable();
    for (_, path, id) in owned.iter().take(owned.len().saturating_sub(MAX_FILES - 1)) {
        if let Some((file, _)) = open_record(path, id) {
            let _ = discard(&file);
        }
    }
}

fn open_record(path: &Path, id: &str) -> Option<(File, u64)> {
    let file = File::options()
        .read(true)
        .access_mode(GENERIC_READ | DELETE)
        .share_mode(FILE_SHARE_READ)
        .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
        .open(path)
        .ok()?;
    let metadata = file.metadata().ok()?;
    if !metadata.is_file()
        || metadata.len() > MAX_RECORD_BYTES
        || metadata.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0
    {
        return None;
    }
    let mut bytes = Vec::new();
    (&file)
        .take(MAX_RECORD_BYTES + 1)
        .read_to_end(&mut bytes)
        .ok()?;
    let record: serde_json::Value = serde_json::from_slice(&bytes).ok()?;
    if record["component"] != COMPONENT || record["job_id"] != id || record["event_id"] != id {
        return None;
    }
    Some((file, record["unix_time"].as_u64()?))
}

pub(super) fn discard(file: &File) -> io::Result<()> {
    let disposition = FILE_DISPOSITION_INFO { DeleteFile: true };
    // SAFETY: This handle still refers to the verified file and denies replacement or modification.
    if unsafe {
        SetFileInformationByHandle(
            file.as_raw_handle(),
            FileDispositionInfo,
            (&raw const disposition).cast(),
            size_of::<FILE_DISPOSITION_INFO>() as u32,
        )
    } == 0
    {
        Err(io::Error::last_os_error())
    } else {
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn oversized_record_retains_its_incident_and_timing_without_optional_payload() {
        let mut original = serde_json::json!({
            "component":COMPONENT, "job_id":"test", "event_id":"test",
            "stage":"source_folder", "code":"LR_DESTINATION_WRITE_FAILED", "status":"ERROR",
            "counts":{"requested":842}, "errors":["x".repeat(MAX_RECORD_BYTES as usize)]
        });
        stamp(&mut original, Duration::from_millis(1423));
        let bytes = record_bytes(original).unwrap();
        let record: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
        assert!(bytes.len() as u64 <= MAX_RECORD_BYTES);
        assert_eq!(record["truncated"], true);
        assert_eq!(record["job_id"], "test");
        assert_eq!(record["event_id"], "test");
        assert_eq!(record["code"], "LR_DESTINATION_WRITE_FAILED");
        assert_eq!(record["status"], "ERROR");
        assert_eq!(record["unix_time"], 1);
        assert_eq!(record["unix_ms"], 1423);
        assert_eq!(record["counts"]["requested"], 842);
        assert!(record.get("errors").is_none());
    }

    #[test]
    fn progress_collision_keeps_the_file_and_records_its_operation() {
        let temp = tempfile::tempdir().unwrap();
        let path = temp.path().join("foreign.progress");
        fs::write(&path, "foreign").unwrap();
        let communication = CommunicationErrors::default();
        let mut progress = crate::job_channel::ProgressFile::new(&path, &communication);
        progress.publish(1, 1);
        progress.publish(1, 1);
        drop(progress);
        let guard = || guard_directory(temp.path()).unwrap();
        let snapshot = temp.path().join("running.json");
        let mut running = Running {
            pin: File::options()
                .access_mode(GENERIC_READ)
                .write(true)
                .create_new(true)
                .share_mode(FILE_SHARE_READ | FILE_SHARE_WRITE)
                .open(&snapshot)
                .unwrap(),
            path: snapshot.clone(),
            _guards: [guard(), guard(), guard()],
            started: Instant::now(),
        };
        running
            .save(
                "synthetic",
                "source_folder",
                1,
                &Metrics::default(),
                &communication,
            )
            .unwrap();
        drop(running);
        let log: serde_json::Value = serde_json::from_slice(&fs::read(snapshot).unwrap()).unwrap();
        assert!(matches!(
            log["communication_errors"]["LR_PROGRESS_WRITE_FAILED"].as_i64(),
            Some(80 | 183)
        ));
        let details = &log["communication_details"][0];
        assert_eq!(details["role"], "progress");
        assert_eq!(details["operation"], "create");
        assert_eq!(details["reason"], "already_exists");
        assert_eq!(details["count"], 2);
        assert_eq!(fs::read_to_string(path).unwrap(), "foreign");
    }

    #[test]
    fn a_stalled_operation_leaves_a_readable_local_snapshot() {
        let temp = tempfile::tempdir().unwrap();
        let path = temp.path().join("running.json");
        let guard = || guard_directory(temp.path()).unwrap();
        let mut running = Running {
            pin: File::options()
                .access_mode(GENERIC_READ)
                .write(true)
                .create_new(true)
                .share_mode(FILE_SHARE_READ | FILE_SHARE_WRITE)
                .open(&path)
                .unwrap(),
            path: path.clone(),
            _guards: [guard(), guard(), guard()],
            started: Instant::now(),
        };
        let metrics = Metrics::default();
        let communication = CommunicationErrors::default();
        observe(
            &mut running,
            "synthetic",
            "source_folder",
            486,
            &metrics,
            &communication,
            || {
                communication.note_cancel();
                metrics
                    .measure("rename_output", || {
                        let deadline = Instant::now() + Duration::from_secs(8);
                        loop {
                            if let Ok(bytes) = fs::read(&path)
                                && let Ok(value) =
                                    serde_json::from_slice::<serde_json::Value>(&bytes)
                                && value["active_ms"]["rename_output"].as_u64().unwrap_or(0) > 0
                            {
                                assert_eq!(value["counts"]["requested"], 486);
                                assert_eq!(value["cancel_requested"], true);
                                break;
                            }
                            assert!(
                                Instant::now() < deadline,
                                "no heartbeat during a blocked write"
                            );
                            std::thread::sleep(Duration::from_millis(50));
                        }
                        Ok::<_, io::Error>(())
                    })
                    .unwrap()
            },
        );
        drop(running);
        let record: serde_json::Value = serde_json::from_slice(&fs::read(path).unwrap()).unwrap();
        assert_eq!(record["status"], "RUNNING");
        assert!(record["elapsed_ms"].as_u64().unwrap() >= 1900);
    }
}
