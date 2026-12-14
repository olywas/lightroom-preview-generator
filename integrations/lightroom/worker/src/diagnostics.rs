use super::{Reply, valid_id};
use crate::engine::metrics::{MetricsData, milliseconds};
use std::fs::{self, File};
use std::io::{self, Read, Write};
use std::os::windows::fs::{MetadataExt, OpenOptionsExt};
use std::os::windows::io::AsRawHandle;
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime, UNIX_EPOCH};
use windows_sys::Win32::Foundation::GENERIC_READ;
use windows_sys::Win32::Storage::FileSystem::{
    DELETE, FILE_ATTRIBUTE_REPARSE_POINT, FILE_DISPOSITION_INFO, FILE_FLAG_BACKUP_SEMANTICS,
    FILE_FLAG_DELETE_ON_CLOSE, FILE_FLAG_OPEN_REPARSE_POINT, FILE_READ_ATTRIBUTES, FILE_SHARE_READ,
    FILE_SHARE_WRITE, FileDispositionInfo, SetFileInformationByHandle,
};

const COMPONENT: &str = "PreviewGeneratorWorker";
const MAX_FILES: usize = 256;
const MAX_RECORD_BYTES: u64 = 4096;

pub(super) fn write_job(
    id: &str,
    reply: &Reply,
    stage: &str,
    duration: Duration,
    metrics: MetricsData,
) -> Option<PathBuf> {
    let profile = PathBuf::from(std::env::var_os("LOCALAPPDATA")?);
    let _profile = guard_directory(&profile).ok()?;
    let app = profile.join("PreviewGenerator");
    let _app = make_directory(&app).ok()?;
    let dir = app.join("Logs");
    let _directory = make_directory(&dir).ok()?;

    let path = dir.join(format!("job-{id}.json"));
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
        "status": reply.status,
        "job_id": id,
        "code": code,
        "event_id": id,
        "unix_time": SystemTime::now().duration_since(UNIX_EPOCH).ok()?.as_secs(),
        "elapsed_ms": milliseconds(duration),
        "counts": metrics.counts,
        "phases": metrics.phases,
        "errors": metrics.errors,
        "additional_errors": metrics.additional_errors,
    });
    if let Some(client_id) = &reply.client_event_id {
        record["client_event_id"] = serde_json::Value::String(client_id.clone());
    }
    let bytes = serde_json::to_vec(&record).ok()?;
    if bytes.len() as u64 > MAX_RECORD_BYTES {
        return None;
    }
    let _lock = lock(&dir.join(".worker-log.lock")).ok()?;
    let mut file = File::options()
        .write(true)
        .create_new(true)
        .access_mode(windows_sys::Win32::Foundation::GENERIC_WRITE | DELETE)
        .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
        .share_mode(0)
        .open(&path)
        .ok()?;
    if file.write_all(&bytes).is_err() {
        let _ = discard(&file);
        return None;
    }
    drop(file);
    rotate(&dir, &path);
    Some(path)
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
            let id = name.to_str()?.strip_prefix("job-")?.strip_suffix(".json")?;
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

fn discard(file: &File) -> io::Result<()> {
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
