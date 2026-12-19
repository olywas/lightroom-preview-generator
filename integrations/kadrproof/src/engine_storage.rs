use super::metrics::Publication;
use super::{Metrics, incident_id};
use serde::{Deserialize, Serialize};
use std::ffi::OsStr;
use std::fmt;
use std::fs::{self, File, Metadata};
use std::io::{self, Read, Write};
use std::mem::{offset_of, size_of};
use std::os::windows::ffi::OsStrExt;
use std::os::windows::fs::{MetadataExt, OpenOptionsExt};
use std::os::windows::io::{AsRawHandle, FromRawHandle};
use std::path::{Component, Path, PathBuf, Prefix};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;
use std::time::Instant;
use windows_sys::Win32::Foundation::{
    ERROR_ACCESS_DENIED, ERROR_LOCK_VIOLATION, ERROR_SHARING_VIOLATION, GENERIC_READ,
    GENERIC_WRITE, INVALID_HANDLE_VALUE,
};
use windows_sys::Win32::Storage::FileSystem::{
    DELETE, FILE_ATTRIBUTE_HIDDEN, FILE_ATTRIBUTE_NORMAL, FILE_ATTRIBUTE_OFFLINE,
    FILE_ATTRIBUTE_RECALL_ON_DATA_ACCESS, FILE_ATTRIBUTE_RECALL_ON_OPEN,
    FILE_ATTRIBUTE_REPARSE_POINT, FILE_BASIC_INFO, FILE_DISPOSITION_INFO,
    FILE_FLAG_BACKUP_SEMANTICS, FILE_FLAG_DELETE_ON_CLOSE, FILE_FLAG_OPEN_REPARSE_POINT,
    FILE_ID_INFO, FILE_READ_ATTRIBUTES, FILE_REMOTE_PROTOCOL_INFO, FILE_RENAME_INFO,
    FILE_SHARE_DELETE, FILE_SHARE_READ, FILE_SHARE_WRITE, FILE_WRITE_ATTRIBUTES, FileBasicInfo,
    FileDispositionInfo, FileIdInfo, FileRemoteProtocolInfo, FileRenameInfo,
    GetFileInformationByHandleEx, ReOpenFile, SetFileInformationByHandle,
};
use windows_sys::Win32::System::SystemInformation::{GlobalMemoryStatusEx, MEMORYSTATUSEX};

const DISALLOWED_ATTRIBUTES: u32 = FILE_ATTRIBUTE_REPARSE_POINT
    | FILE_ATTRIBUTE_OFFLINE
    | FILE_ATTRIBUTE_RECALL_ON_OPEN
    | FILE_ATTRIBUTE_RECALL_ON_DATA_ACCESS;
const SHARE_ALL: u32 = FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE;
const SHARING_RETRY_DELAYS_MS: [u64; 3] = [20, 80, 200];
#[path = "engine_storage_commit.rs"]
mod publication;

pub(super) fn available_memory() -> u64 {
    let mut status = MEMORYSTATUSEX {
        dwLength: size_of::<MEMORYSTATUSEX>() as u32,
        ..MEMORYSTATUSEX::default()
    };
    // SAFETY: status is writable and its length matches the Windows structure.
    if unsafe { GlobalMemoryStatusEx(&mut status) } != 0 {
        status.ullAvailPhys
    } else {
        0
    }
}

pub(super) struct Directory {
    pub path: PathBuf,
    guard: File,
    // Set only by stage(), never inferred from a folder name supplied by the user.
    private_stage: bool,
}

fn unavailable() -> io::Error {
    io::Error::other("element jest przekierowaniem, plikiem wirtualnym lub ma inny typ")
}

fn regular(metadata: &Metadata, directory: bool) -> bool {
    metadata.file_attributes() & DISALLOWED_ATTRIBUTES == 0
        && if directory {
            metadata.is_dir()
        } else {
            metadata.is_file()
        }
}

pub(super) fn absolute(path: &Path) -> io::Result<PathBuf> {
    let path = std::path::absolute(path)?;
    let Some(Component::Prefix(prefix)) = path.components().next() else {
        return Err(unavailable());
    };
    if matches!(
        prefix.kind(),
        Prefix::Disk(_) | Prefix::VerbatimDisk(_) | Prefix::UNC(_, _) | Prefix::VerbatimUNC(_, _)
    ) {
        Ok(path)
    } else {
        Err(unavailable())
    }
}

pub(super) fn guard_ancestors(path: &Path) -> io::Result<Vec<Directory>> {
    let ancestors: Vec<_> = path.ancestors().filter(|path| path.has_root()).collect();
    ancestors.into_iter().rev().map(Directory::open).collect()
}

impl Directory {
    fn publication(&self, target: &'static str, path: &Path) -> Publication {
        // The Windows SMB redirector can reject a merely 4-byte aligned output
        // buffer with ERROR_NOACCESS (998), despite the struct's DWORD fields.
        #[repr(align(8))]
        struct Aligned(FILE_REMOTE_PROTOCOL_INFO);
        let mut buffer = Aligned(FILE_REMOTE_PROTOCOL_INFO {
            StructureVersion: 1,
            StructureSize: size_of::<FILE_REMOTE_PROTOCOL_INFO>() as u16,
            ..Default::default()
        });
        let info = &mut buffer.0;
        let mut evidence = Publication {
            target,
            path_units: path.as_os_str().encode_wide().count(),
            outcome: "preparing",
            ..Default::default()
        };
        // SAFETY: this live directory handle and sized output buffer belong to us.
        // A provider can decline the query. A failed query never implies a local disk.
        if unsafe {
            GetFileInformationByHandleEx(
                self.guard.as_raw_handle(),
                FileRemoteProtocolInfo,
                std::ptr::from_mut(info).cast(),
                size_of::<FILE_REMOTE_PROTOCOL_INFO>() as u32,
            )
        } != 0
        {
            evidence.protocol = Some(info.Protocol);
            evidence.protocol_major = Some(info.ProtocolMajorVersion);
            evidence.protocol_minor = Some(info.ProtocolMinorVersion);
        } else {
            evidence.protocol_error = io::Error::last_os_error().raw_os_error();
        }
        evidence
    }

    pub fn record_destination(&self, target: &'static str, metrics: &Metrics) {
        metrics.publication(&self.publication(target, &self.path));
    }

    pub fn open(path: &Path) -> io::Result<Self> {
        Self::open_with_access(path, FILE_READ_ATTRIBUTES)
    }

    fn open_with_access(path: &Path, access: u32) -> io::Result<Self> {
        // Check before opening and on the resulting handle. Keep every ancestor pinned while
        // publishing. Omit delete sharing to prevent moving or replacing any directory in
        // the pinned chain. Check list permission separately when enumerating the target.
        if !regular(&fs::symlink_metadata(path)?, true) {
            return Err(unavailable());
        }
        let guard = File::options()
            .access_mode(access)
            .custom_flags(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT)
            .share_mode(FILE_SHARE_READ | FILE_SHARE_WRITE)
            .open(path)?;
        if !regular(&guard.metadata()?, true) {
            return Err(unavailable());
        }
        Ok(Self {
            path: path.to_owned(),
            guard,
            private_stage: false,
        })
    }

    pub fn stage(parent: &Directory) -> io::Result<Self> {
        let path = parent
            .path
            .join(format!(".kadrproof-export-{}", incident_id()));
        fs::create_dir(&path)?;
        match Self::open_with_access(&path, FILE_READ_ATTRIBUTES | DELETE) {
            Ok(mut directory) => {
                directory.private_stage = true;
                Ok(directory)
            }
            Err(error) => {
                let _ = fs::remove_dir(path);
                Err(error)
            }
        }
    }

    pub fn publish_directory(
        &self,
        destination: &Path,
        cancel: &AtomicBool,
        metrics: &Metrics,
    ) -> io::Result<()> {
        publication::commit(self, destination, None, cancel, metrics, || {
            rename(&self.guard, destination, false)
        })
    }

    pub fn is_private_stage(&self) -> bool {
        self.private_stage
    }

    pub fn open_optional(path: &Path) -> io::Result<Option<Self>> {
        optional(Self::open(path))
    }

    pub fn make(path: &Path) -> io::Result<Self> {
        match fs::create_dir(path) {
            Ok(()) => {}
            Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {}
            Err(error) => return Err(error),
        }
        Self::open(path)
    }

    pub fn ensure_hidden(&self) -> io::Result<()> {
        if self.guard.metadata()?.file_attributes() & FILE_ATTRIBUTE_HIDDEN != 0 {
            return Ok(());
        }
        let directory = File::options()
            .access_mode(FILE_READ_ATTRIBUTES | FILE_WRITE_ATTRIBUTES)
            .custom_flags(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT)
            .share_mode(FILE_SHARE_READ | FILE_SHARE_WRITE)
            .open(&self.path)?;
        let attributes = directory.metadata()?.file_attributes();
        let basic = FILE_BASIC_INFO {
            FileAttributes: (attributes & !FILE_ATTRIBUTE_NORMAL) | FILE_ATTRIBUTE_HIDDEN,
            ..Default::default()
        };
        // SAFETY: the guard pins this directory. The buffer has the type and size
        // required by FileBasicInfo. Zero times leave the current timestamps alone.
        if unsafe {
            SetFileInformationByHandle(
                directory.as_raw_handle(),
                FileBasicInfo,
                (&raw const basic).cast(),
                size_of::<FILE_BASIC_INFO>() as u32,
            )
        } == 0
        {
            return Err(io::Error::last_os_error());
        }
        Ok(())
    }

    pub fn identity(&self) -> io::Result<(u64, [u8; 16])> {
        let stamp = SourceStamp::read(&self.guard)?;
        Ok((stamp.volume, stamp.file_id))
    }
}

pub(super) fn optional<T>(value: io::Result<T>) -> io::Result<Option<T>> {
    match value {
        Ok(value) => Ok(Some(value)),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(error) => Err(error),
    }
}

pub(super) fn read_file(path: &Path) -> io::Result<File> {
    open_regular(path, FILE_SHARE_READ, None)
}

pub(super) fn source_attributes(path: &Path) -> io::Result<SourceStamp> {
    let file = open_regular(path, FILE_SHARE_READ, Some(FILE_READ_ATTRIBUTES))?;
    SourceStamp::read(&file)
}

pub(super) fn lock_file(path: &Path) -> io::Result<File> {
    open_regular(path, 0, None)
}

// Inspect and discard through the same handle. Never follow a reparse point
// or remove a replacement by name after validating a different file.
pub(super) fn open_for_cleanup(path: &Path) -> io::Result<File> {
    open_regular(path, 0, Some(GENERIC_READ | DELETE))
}

pub(super) fn transient_lock(path: &Path) -> io::Result<File> {
    File::options()
        .write(true)
        .create_new(true)
        .custom_flags(FILE_FLAG_DELETE_ON_CLOSE | FILE_FLAG_OPEN_REPARSE_POINT)
        .share_mode(0)
        .open(path)
}

fn open_regular(path: &Path, share: u32, access: Option<u32>) -> io::Result<File> {
    if !regular(&fs::symlink_metadata(path)?, false) {
        return Err(unavailable());
    }
    let mut options = File::options();
    options.read(true);
    if let Some(access) = access {
        options.access_mode(access);
    }
    let file = options
        .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
        .share_mode(share)
        .open(path)?;
    if regular(&file.metadata()?, false) {
        Ok(file)
    } else {
        Err(unavailable())
    }
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub(super) struct SourceStamp {
    pub size: u64,
    pub write_time: u64,
    created: u64,
    changed: i64,
    volume: u64,
    file_id: [u8; 16],
}

impl SourceStamp {
    pub fn read(file: &File) -> io::Result<Self> {
        let info = file.metadata()?;
        let mut basic = FILE_BASIC_INFO::default();
        let mut identity = FILE_ID_INFO::default();
        // A filesystem can decline these extra queries. Size and times from the guarded file
        // remain available, including on shares which lack stable volume and file IDs.
        // SAFETY: Each output points to a live, correctly-sized Windows structure.
        let (has_basic, has_id) = unsafe {
            (
                GetFileInformationByHandleEx(
                    file.as_raw_handle(),
                    FileBasicInfo,
                    (&mut basic as *mut FILE_BASIC_INFO).cast(),
                    size_of::<FILE_BASIC_INFO>() as u32,
                ) != 0,
                GetFileInformationByHandleEx(
                    file.as_raw_handle(),
                    FileIdInfo,
                    (&mut identity as *mut FILE_ID_INFO).cast(),
                    size_of::<FILE_ID_INFO>() as u32,
                ) != 0,
            )
        };
        Ok(Self {
            size: info.file_size(),
            write_time: info.last_write_time(),
            created: info.creation_time(),
            changed: if has_basic { basic.ChangeTime } else { 0 },
            volume: if has_id {
                identity.VolumeSerialNumber
            } else {
                0
            },
            file_id: if has_id {
                identity.FileId.Identifier
            } else {
                [0; 16]
            },
        })
    }
}

pub(super) fn publish(parent: &Directory, name: &OsStr, data: &[u8]) -> io::Result<()> {
    publish_with(parent, name, data, false, || Ok(()))
}

enum WriteMode<'a> {
    File(bool),
    Index {
        expected: &'a str,
        cancel: &'a AtomicBool,
        metrics: &'a Metrics,
    },
}

pub(super) fn publish_index(
    parent: &Directory,
    name: &OsStr,
    data: &[u8],
    expected: &str,
    cancel: &AtomicBool,
    metrics: &Metrics,
) -> io::Result<()> {
    publish_inner(
        parent,
        name,
        data,
        WriteMode::Index {
            expected,
            cancel,
            metrics,
        },
        |_, _| Ok(()),
        rename,
        Some(metrics),
    )
}

pub(super) fn publish_with(
    parent: &Directory,
    name: &OsStr,
    data: &[u8],
    replace: bool,
    finish: impl FnOnce() -> io::Result<()>,
) -> io::Result<()> {
    publish_inner(
        parent,
        name,
        data,
        WriteMode::File(replace),
        |_, _| finish(),
        rename,
        None,
    )
}

pub(super) fn publish_measured(
    parent: &Directory,
    name: &OsStr,
    data: &[u8],
    replace: bool,
    metrics: Option<&Metrics>,
) -> io::Result<()> {
    publish_inner(
        parent,
        name,
        data,
        WriteMode::File(replace),
        |_, _| Ok(()),
        rename,
        metrics,
    )
}

pub(super) struct PublishedFile {
    path: PathBuf,
    guard: File,
}

impl PublishedFile {
    pub fn remove(&self) -> io::Result<()> {
        let file = match open_regular(&self.path, 0, Some(DELETE | FILE_READ_ATTRIBUTES)) {
            Ok(file) => file,
            Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(()),
            Err(error) => return Err(error),
        };
        let expected = SourceStamp::read(&self.guard)?;
        let present = SourceStamp::read(&file)?;
        if expected.file_id == [0; 16] || present.file_id == [0; 16] {
            return Err(io::Error::other(
                "Cannot verify ownership of the published file",
            ));
        }
        if present.volume == expected.volume && present.file_id == expected.file_id {
            delete_file(&file)?;
        }
        Ok(())
    }
}

pub(super) fn publish_recorded(
    parent: &Directory,
    name: &OsStr,
    data: &[u8],
    metrics: Option<&Metrics>,
) -> io::Result<PublishedFile> {
    publish_inner(
        parent,
        name,
        data,
        WriteMode::File(false),
        |file, path| {
            // A metadata-only handle keeps the original file identity alive, even if
            // someone moves the file, and lets ordinary readers open it for verification.
            let guard = retry_sharing_violation("track_output", || pin_file(file, path))?;
            Ok(PublishedFile {
                path: path.to_owned(),
                guard,
            })
        },
        rename,
        metrics,
    )
}

fn measure_write<T>(
    metrics: Option<&Metrics>,
    step: &'static str,
    action: impl FnOnce() -> io::Result<T>,
) -> io::Result<T> {
    let result = if let Some(metrics) = metrics {
        metrics.measure(step, action)
    } else {
        action()
    };
    result.map_err(|error| {
        if write_failure(&error).is_some() {
            error
        } else {
            write_error(step, error)
        }
    })
}

fn publish_inner<T>(
    parent: &Directory,
    name: &OsStr,
    data: &[u8],
    mode: WriteMode<'_>,
    finish: impl FnOnce(&File, &Path) -> io::Result<T>,
    mut rename_output: impl FnMut(&File, &Path, bool) -> io::Result<()>,
    metrics: Option<&Metrics>,
) -> io::Result<T> {
    debug_assert!(matches!(
        Path::new(name).components().collect::<Vec<_>>().as_slice(),
        [Component::Normal(_)]
    ));
    let destination = parent.path.join(name);
    let replace = !matches!(mode, WriteMode::File(false));
    if parent.is_private_stage() {
        // The entire new gallery is published by a single directory rename.
        // Some SMB servers reject renaming children of a directory held with
        // DELETE access. No per-file move or relaxation of the directory guard
        // is needed here. Never use this path for updates to a visible set.
        if replace || Path::new(name).file_name() != Some(name) {
            return Err(io::ErrorKind::InvalidInput.into());
        }
        let mut file = measure_write(metrics, "create_staged", || {
            retry_sharing_violation("create_staged", || {
                File::options()
                    .access_mode(GENERIC_WRITE | DELETE)
                    .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
                    .create_new(true)
                    .share_mode(0)
                    .write(true)
                    .open(&destination)
            })
        })?;
        let result = (|| {
            measure_write(metrics, "write_staged", || file.write_all(data))?;
            measure_write(metrics, "flush_staged", || {
                retry_sharing_violation("flush_staged", || file.sync_all())
            })?;
            measure_write(metrics, "finish_staged", || finish(&file, &destination))
        })();
        if result.is_err() {
            let _ = measure_write(metrics, "discard_staged", || {
                retry_sharing_violation("discard_staged", || delete_file(&file))
            });
        }
        return result;
    }
    let temporary = parent
        .path
        .join(format!(".kadrproof-{}.part", incident_id()));
    let mut file = measure_write(metrics, "create_temporary", || {
        retry_sharing_violation("create_temporary", || {
            File::options()
                .write(true)
                .access_mode(GENERIC_WRITE | DELETE)
                .create_new(true)
                .share_mode(0)
                .open(&temporary)
        })
    })?;
    let result = (|| {
        measure_write(metrics, "write_temporary", || file.write_all(data))?;
        measure_write(metrics, "flush_temporary", || {
            retry_sharing_violation("flush_temporary", || file.sync_all())
        })?;
        if let WriteMode::Index {
            expected,
            cancel,
            metrics,
        } = mode
        {
            metrics.measure("rename_output", || {
                publication::commit(
                    parent,
                    &destination,
                    Some(expected),
                    cancel,
                    metrics,
                    || rename_output(&file, &destination, true),
                )
            })?;
            return measure_write(Some(metrics), "finish_output", || {
                finish(&file, &destination)
            });
        }
        let previous_target = if replace {
            replacement_stamp(&destination).ok()
        } else {
            None
        };
        let mut attempt = 0;
        measure_write(metrics, "rename_output", || {
            retry_sharing_violation("rename_output", || {
                attempt += 1;
                if attempt > 1
                    && let Some(expected) = &previous_target
                {
                    let current = replacement_stamp(&destination)
                        .map_err(|error| write_error("verify_replacement_target", error))?;
                    if !same_identity(expected, &current) || expected != &current {
                        return Err(write_error(
                            "verify_replacement_target",
                            io::ErrorKind::InvalidData.into(),
                        ));
                    }
                }
                if attempt > SHARING_RETRY_DELAYS_MS.len() && !replace {
                    // Some servers reject renaming a file with write access still open.
                    // Never fall back to an unguarded path move or overwrite an index.
                    let state = measure_write(metrics, "retry_without_writer", || {
                        reopen_for_rename(&mut file, &temporary, data)
                    })?;
                    if let Some(metrics) = metrics {
                        metrics.record(state, Duration::ZERO, state != "writer_reopened");
                    }
                }
                let mut perform = || {
                    rename_output(&file, &destination, replace).map_err(|error| {
                        confirmed_target_sharing_failure(&destination, replace, error)
                    })
                };
                let outcome = if attempt > 1
                    && let Some(metrics) = metrics
                {
                    metrics.measure("retry_rename", perform)
                } else {
                    perform()
                };
                if replace && previous_target.is_none() {
                    // Report the native cause when the old target could not be identified.
                    outcome.map_err(|error| write_error("rename_output", error))
                } else {
                    outcome
                }
            })
        })?;
        measure_write(metrics, "finish_output", || finish(&file, &destination))
    })();
    if result.is_err() {
        let _ = measure_write(metrics, "discard_temporary", || {
            retry_sharing_violation("discard_temporary", || delete_file(&file))
        });
    }
    result
}

fn same_identity(a: &SourceStamp, b: &SourceStamp) -> bool {
    a.file_id != [0; 16] && a.file_id == b.file_id && a.volume == b.volume
}

fn replacement_stamp(path: &Path) -> io::Result<SourceStamp> {
    let file = open_regular(path, SHARE_ALL, Some(FILE_READ_ATTRIBUTES))?;
    let stamp = SourceStamp::read(&file)?;
    if stamp.file_id == [0; 16] {
        return Err(io::ErrorKind::Unsupported.into());
    }
    Ok(stamp)
}

fn pin_file(file: &File, path: &Path) -> io::Result<File> {
    // SAFETY: file stays live. ReOpenFile returns a new handle to the same file object.
    let handle = unsafe {
        ReOpenFile(
            file.as_raw_handle(),
            0,
            SHARE_ALL,
            FILE_FLAG_OPEN_REPARSE_POINT,
        )
    };
    if handle == INVALID_HANDLE_VALUE {
        // Some providers do not implement handle-based reopen. The original handle
        // still prevents deleting the object while this metadata-only open runs.
        return open_regular(path, SHARE_ALL, Some(FILE_READ_ATTRIBUTES));
    }
    // SAFETY: ReOpenFile succeeded and transfers ownership of its returned handle.
    let pin = unsafe { File::from_raw_handle(handle) };
    if regular(&pin.metadata()?, false) {
        Ok(pin)
    } else {
        Err(unavailable())
    }
}

fn reopen_for_rename(writer: &mut File, temporary: &Path, data: &[u8]) -> io::Result<&'static str> {
    let expected = SourceStamp::read(writer).map_err(|e| write_error("identify_temporary", e))?;
    // Keep an identity handle live across close/open so the file ID cannot be recycled.
    // If the server has no stable IDs or disallows the pin, retry on the original handle.
    let Ok(pin) = pin_file(writer, temporary) else {
        return Ok("writer_pin_failed");
    };
    if !same_identity(
        &expected,
        &SourceStamp::read(&pin).map_err(|e| write_error("identify_temporary", e))?,
    ) {
        return Ok("writer_identity_unavailable");
    }
    *writer = pin;
    let reader = open_regular(temporary, FILE_SHARE_READ, Some(GENERIC_READ | DELETE))
        .map_err(|e| write_error("reopen_temporary", e))?;
    let actual = SourceStamp::read(&reader).map_err(|e| write_error("identify_temporary", e))?;
    if !same_identity(&expected, &actual) {
        return Err(write_error(
            "verify_temporary",
            io::ErrorKind::InvalidData.into(),
        ));
    }
    // With ownership verified, keep the DELETE handle even when the bytes fail
    // verification, so the caller can discard this exact staging file.
    *writer = reader;
    if actual.size != data.len() as u64 {
        return Err(write_error(
            "verify_temporary",
            io::ErrorKind::InvalidData.into(),
        ));
    }
    let mut buffer = [0; 16384];
    for chunk in data.chunks(buffer.len()) {
        writer
            .read_exact(&mut buffer[..chunk.len()])
            .map_err(|e| write_error("verify_temporary", e))?;
        if &buffer[..chunk.len()] != chunk {
            return Err(write_error(
                "verify_temporary",
                io::ErrorKind::InvalidData.into(),
            ));
        }
    }
    Ok("writer_reopened")
}

fn confirmed_target_sharing_failure(path: &Path, replace: bool, error: io::Error) -> io::Error {
    if replace && error.raw_os_error() == Some(ERROR_ACCESS_DENIED as i32) {
        // Windows SMB can return access denied when an existing reader denies delete
        // sharing. An explicit open identifies that case without retrying ACL errors.
        if let Err(probe_error) = open_regular(path, SHARE_ALL, Some(DELETE | FILE_READ_ATTRIBUTES))
            && is_sharing_violation(&probe_error)
        {
            return probe_error;
        }
    }
    error
}

fn is_sharing_violation(error: &io::Error) -> bool {
    matches!(
        error.raw_os_error().map(|code| code as u32),
        Some(ERROR_SHARING_VIOLATION | ERROR_LOCK_VIOLATION)
    )
}

fn retry_sharing_violation<T>(
    step: &'static str,
    mut operation: impl FnMut() -> io::Result<T>,
) -> io::Result<T> {
    let mut trace = RetryEvidence::default();
    for delay_ms in SHARING_RETRY_DELAYS_MS {
        trace.attempts += 1;
        match operation() {
            Err(error) if is_sharing_violation(&error) => {
                let waiting = Instant::now();
                std::thread::sleep(Duration::from_millis(delay_ms));
                trace.wait_ms += super::metrics::milliseconds(waiting.elapsed());
            }
            result => return result.map_err(|error| retry_error(step, error, trace)),
        }
    }
    trace.attempts += 1;
    operation().map_err(|error| retry_error(step, error, trace))
}

#[derive(Clone, Copy, Debug, Default, serde::Serialize)]
pub(super) struct RetryEvidence {
    pub attempts: usize,
    pub wait_ms: u64,
}

#[derive(Debug)]
struct WriteFailure {
    operation: &'static str,
    role: Option<&'static str>,
    retry: Option<RetryEvidence>,
    cause: io::Error,
}

impl fmt::Display for WriteFailure {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(self.operation)
    }
}

impl std::error::Error for WriteFailure {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        Some(&self.cause)
    }
}

fn write_error(operation: &'static str, cause: io::Error) -> io::Error {
    tagged_error(operation, None, None, cause)
}

fn retry_error(operation: &'static str, cause: io::Error, trace: RetryEvidence) -> io::Error {
    tagged_error(operation, None, Some(trace), cause)
}

pub(super) fn for_role(role: &'static str, operation: &'static str, cause: io::Error) -> io::Error {
    tagged_error(operation, Some(role), None, cause)
}

fn tagged_error(
    operation: &'static str,
    role: Option<&'static str>,
    retry: Option<RetryEvidence>,
    cause: io::Error,
) -> io::Error {
    io::Error::new(
        cause.kind(),
        WriteFailure {
            operation,
            role,
            retry,
            cause,
        },
    )
}

fn tag(error: &io::Error) -> Option<&WriteFailure> {
    error.get_ref()?.downcast_ref::<WriteFailure>()
}

pub(super) fn write_failure(error: &io::Error) -> Option<(&'static str, &io::Error)> {
    let mut detail = tag(error)?;
    while let Some(inner) = tag(&detail.cause) {
        detail = inner;
    }
    Some((detail.operation, &detail.cause))
}

pub(super) fn write_role(error: &io::Error) -> Option<&'static str> {
    let detail = tag(error)?;
    detail.role.or_else(|| write_role(&detail.cause))
}

pub(super) fn write_retry(error: &io::Error) -> Option<RetryEvidence> {
    let detail = tag(error)?;
    detail.retry.or_else(|| write_retry(&detail.cause))
}

pub(super) fn delete_file(file: &File) -> io::Result<()> {
    let disposition = FILE_DISPOSITION_INFO { DeleteFile: true };
    // SAFETY: The live handle identifies the file validated by the caller, even if
    // another file later takes its pathname.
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

fn rename(file: &File, destination: &Path, replace: bool) -> io::Result<()> {
    let full_name: Vec<u16> = destination.as_os_str().encode_wide().collect();
    let name = match destination.components().next() {
        Some(Component::Prefix(prefix)) if matches!(prefix.kind(), Prefix::Disk(_)) => {
            OsStr::new(r"\\?\").encode_wide().chain(full_name).collect()
        }
        Some(Component::Prefix(prefix)) if matches!(prefix.kind(), Prefix::UNC(_, _)) => {
            OsStr::new(r"\\?\UNC\")
                .encode_wide()
                .chain(full_name.into_iter().skip(2))
                .collect()
        }
        _ => full_name,
    };
    let bytes = name.len() * size_of::<u16>();
    let len = (offset_of!(FILE_RENAME_INFO, FileName) + bytes + size_of::<u16>())
        .max(size_of::<FILE_RENAME_INFO>());
    let mut storage = vec![0_usize; len.div_ceil(size_of::<usize>())];
    let info = storage.as_mut_ptr().cast::<FILE_RENAME_INFO>();
    // SAFETY: The zeroed storage satisfies FILE_RENAME_INFO alignment and contains a full
    // structure plus the UTF-16 filename and terminator. A null root makes the destination
    // an absolute Windows path.
    unsafe {
        (*info).Anonymous.ReplaceIfExists = replace;
        (*info).FileNameLength = bytes as u32;
        let filename_buffer = storage
            .as_mut_ptr()
            .cast::<u8>()
            .add(offset_of!(FILE_RENAME_INFO, FileName))
            .cast::<u16>();
        std::ptr::copy_nonoverlapping(name.as_ptr(), filename_buffer, name.len());
        if SetFileInformationByHandle(
            file.as_raw_handle(),
            FileRenameInfo,
            info.cast(),
            len as u32,
        ) == 0
        {
            Err(io::Error::last_os_error())
        } else {
            Ok(())
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn new_gallery_survives_a_server_that_rejects_all_child_renames() {
        let root = tempfile::tempdir().unwrap();
        let parent = Directory::open(root.path()).unwrap();
        let stage = Directory::stage(&parent).unwrap();
        let final_dir = parent.path.join(".previews-local");
        let metrics = Metrics::default();
        let mut attempts = 0;
        for name in ["1.webp", "2.webp", "3.webp", "manifest.json"] {
            let result = publish_inner(
                &stage,
                OsStr::new(name),
                name.as_bytes(),
                WriteMode::File(false),
                |_, _| Ok(()),
                |_, _, _| {
                    attempts += 1;
                    Err(io::Error::from_raw_os_error(32))
                },
                Some(&metrics),
            );
            assert!(
                result.is_ok(),
                "{name}: {result:?}, rename attempts={attempts}"
            );
            assert!(!final_dir.exists());
        }
        assert_eq!(attempts, 0);
        assert!(publish(&stage, OsStr::new("1.webp"), b"foreign").is_err());
        assert_eq!(fs::read(stage.path.join("1.webp")).unwrap(), b"1.webp");
        assert_eq!(fs::read_dir(&stage.path).unwrap().count(), 4);
        stage
            .publish_directory(&final_dir, &AtomicBool::new(false), &Metrics::default())
            .unwrap();
        drop(stage);
        assert_eq!(
            fs::read(final_dir.join("manifest.json")).unwrap(),
            b"manifest.json"
        );
        let data = serde_json::to_value(metrics.finish(3)).unwrap();
        assert_eq!(data["phases"]["flush_staged"]["operations"], 4);
        assert!(data["phases"]["rename_output"].is_null());
    }

    #[test]
    fn staged_write_failure_removes_only_the_new_file() {
        let root = tempfile::tempdir().unwrap();
        let parent = Directory::open(root.path()).unwrap();
        let stage = Directory::stage(&parent).unwrap();
        fs::write(stage.path.join("preserve.webp"), b"keep").unwrap();
        let error = publish_with(
            &stage,
            OsStr::new("incomplete.webp"),
            b"data",
            false,
            || Err(io::Error::from_raw_os_error(112)),
        )
        .unwrap_err();
        assert_eq!(write_failure(&error).unwrap().1.raw_os_error(), Some(112));
        assert_eq!(fs::read(stage.path.join("preserve.webp")).unwrap(), b"keep");
        assert_eq!(fs::read_dir(&stage.path).unwrap().count(), 1);
        assert!(!stage.path.join("incomplete.webp").exists());
    }

    #[test]
    fn a_failed_integrity_check_can_discard_only_the_original_temporary_file() {
        let temporary = tempfile::tempdir().unwrap();
        let path = temporary.path().join("preview.part");
        let mut writer = File::options()
            .write(true)
            .access_mode(GENERIC_WRITE | DELETE)
            .create_new(true)
            .share_mode(0)
            .open(&path)
            .unwrap();
        writer.write_all(b"wrong").unwrap();
        writer.sync_all().unwrap();

        let error = reopen_for_rename(&mut writer, &path, b"right").unwrap_err();

        assert_eq!(error.kind(), io::ErrorKind::InvalidData);
        delete_file(&writer).unwrap();
        drop(writer);
        assert!(!path.exists());
    }

    #[test]
    #[ignore = "requires KADRPROOF_TEST_SMB_ROOT pointing to a writable test share"]
    fn replacing_an_existing_manifest_waits_for_a_sharing_violation_over_smb() {
        let root = std::env::var_os("KADRPROOF_TEST_SMB_ROOT").unwrap();
        let temporary = tempfile::tempdir_in(root).unwrap();
        let parent = Directory::open(temporary.path()).unwrap();
        let name = OsStr::new("manifest.json");
        let destination = parent.path.join(name);
        fs::write(&destination, b"old manifest").unwrap();
        let mut reader = Some(read_file(&destination).unwrap());
        let metrics = Metrics::default();
        let mut attempts = 0;

        publish_inner(
            &parent,
            name,
            b"new manifest",
            WriteMode::File(true),
            |_, _| Ok(()),
            |file, path, replace| {
                attempts += 1;
                if attempts == 1 {
                    let result = rename(file, path, replace);
                    assert!(matches!(
                        result.as_ref().unwrap_err().raw_os_error(),
                        Some(5 | 32)
                    ));
                    assert_eq!(fs::read(path).unwrap(), b"old manifest");
                    return result;
                }
                drop(reader.take());
                rename(file, path, replace)
            },
            Some(&metrics),
        )
        .unwrap();

        assert_eq!(fs::read(&destination).unwrap(), b"new manifest");
        assert_eq!(fs::read_dir(&parent.path).unwrap().count(), 1);
        assert_eq!(attempts, 2);
        let record = serde_json::to_value(metrics.finish(1)).unwrap();
        assert_eq!(record["phases"]["retry_rename"]["operations"], 1);
        assert_eq!(record["phases"]["retry_rename"]["failures"], 0);
    }

    #[test]
    fn a_retried_replacement_preserves_a_manifest_changed_by_someone_else() {
        let temporary = tempfile::tempdir().unwrap();
        let parent = Directory::open(temporary.path()).unwrap();
        let name = OsStr::new("manifest.json");
        let destination = parent.path.join(name);
        fs::write(&destination, b"old manifest").unwrap();
        let mut attempted = false;

        let error = publish_inner(
            &parent,
            name,
            b"new manifest",
            WriteMode::File(true),
            |_, _| Ok(()),
            |_, path, _| {
                assert!(!std::mem::replace(&mut attempted, true));
                fs::write(path, b"someone else's index").unwrap();
                Err(io::Error::from_raw_os_error(32))
            },
            None,
        )
        .unwrap_err();

        assert_eq!(
            write_failure(&error).unwrap().0,
            "verify_replacement_target"
        );
        assert_eq!(fs::read(&destination).unwrap(), b"someone else's index");
        assert_eq!(fs::read_dir(&parent.path).unwrap().count(), 1);
    }

    #[test]
    fn retries_an_incompatible_rename_without_a_writable_handle() {
        let temporary = tempfile::tempdir().unwrap();
        let parent = Directory::open(temporary.path()).unwrap();
        let mut attempts = 0;
        publish_inner(
            &parent,
            OsStr::new("safe.webp"),
            b"verified",
            WriteMode::File(false),
            |_, _| Ok(()),
            |file, path, replace| {
                attempts += 1;
                // Emulate a server refusing a rename while write access is held.
                if attempts < 4 || (&*file).write(b"x").is_ok() {
                    return Err(io::Error::from_raw_os_error(32));
                }
                rename(file, path, replace)
            },
            None,
        )
        .unwrap();
        assert_eq!(attempts, 4);
        assert_eq!(
            fs::read(parent.path.join("safe.webp")).unwrap(),
            b"verified"
        );
    }

    #[test]
    fn publishes_the_complete_file_after_a_sharing_violation_at_rename() {
        let temporary = tempfile::tempdir().unwrap();
        let parent = Directory::open(temporary.path()).unwrap();
        let source = parent.path.join("original.cr3");
        fs::write(&source, b"original RAW").unwrap();
        let name = OsStr::new("preview.webp");
        let data = b"complete WebP payload";
        let mut blocked = true;

        publish_inner(
            &parent,
            name,
            data,
            WriteMode::File(false),
            |_, _| Ok(()),
            |file, path, replace| {
                if std::mem::take(&mut blocked) {
                    return Err(io::Error::from_raw_os_error(32));
                }
                rename(file, path, replace)
            },
            None,
        )
        .unwrap();

        assert_eq!(fs::read(parent.path.join(name)).unwrap(), data);
        assert_eq!(fs::read(source).unwrap(), b"original RAW");
        assert_eq!(fs::read_dir(&parent.path).unwrap().count(), 2);
    }

    #[test]
    fn refuses_a_foreign_destination_that_appears_during_a_retry() {
        let temporary = tempfile::tempdir().unwrap();
        let parent = Directory::open(temporary.path()).unwrap();
        let name = OsStr::new("preview.webp");
        let mut blocked = true;

        let error = publish_inner(
            &parent,
            name,
            b"complete WebP payload",
            WriteMode::File(false),
            |_, _| Ok(()),
            |file, path, replace| {
                if std::mem::take(&mut blocked) {
                    fs::write(path, b"foreign content").unwrap();
                    return Err(io::Error::from_raw_os_error(32));
                }
                rename(file, path, replace)
            },
            None,
        )
        .unwrap_err();

        assert_eq!(error.kind(), io::ErrorKind::AlreadyExists);
        assert_eq!(
            fs::read(parent.path.join(name)).unwrap(),
            b"foreign content"
        );
        assert_eq!(fs::read_dir(&parent.path).unwrap().count(), 1);
    }

    #[test]
    fn reports_a_persistent_sharing_violation_and_removes_only_its_temporary_file() {
        let temporary = tempfile::tempdir().unwrap();
        let parent = Directory::open(temporary.path()).unwrap();
        let foreign = parent.path.join("foreign.part");
        fs::write(&foreign, b"foreign content").unwrap();
        let name = OsStr::new("preview.webp");
        let mut attempts = 0;

        let error = publish_inner(
            &parent,
            name,
            b"complete WebP payload",
            WriteMode::File(false),
            |_, _| -> io::Result<()> {
                panic!("a failing rename must not publish the dependent file")
            },
            |_, _, _| {
                attempts += 1;
                assert!(attempts <= 4, "sharing violation retries must be bounded");
                Err(io::Error::from_raw_os_error(32))
            },
            None,
        )
        .unwrap_err();

        let (operation, cause) = write_failure(&error).unwrap();
        assert_eq!(operation, "rename_output");
        assert_eq!(cause.raw_os_error(), Some(32));
        assert!(attempts > 1);
        let metrics = Metrics::default();
        metrics.failure(&crate::engine::output_problem(&error));
        let record = metrics.snapshot(1).unwrap();
        let failure = &record["errors"][0];
        assert_eq!(failure["operation"], "rename_output");
        assert_eq!(failure["reason"], "sharing_violation");
        assert_eq!(failure["attempts"], attempts);
        assert!(failure["wait_ms"].as_u64().unwrap() > 0);
        assert_eq!(fs::read(&foreign).unwrap(), b"foreign content");
        assert!(!parent.path.join(name).exists());
        assert_eq!(fs::read_dir(&parent.path).unwrap().count(), 1);
    }

    #[test]
    fn access_denied_is_reported_without_retrying_the_operation() {
        let temporary = tempfile::tempdir().unwrap();
        let parent = Directory::open(temporary.path()).unwrap();
        let name = OsStr::new("preview.webp");
        let mut called = false;

        let error = publish_inner(
            &parent,
            name,
            b"complete WebP payload",
            WriteMode::File(false),
            |_, _| -> io::Result<()> {
                panic!("a failing rename must not publish the dependent file")
            },
            |_, _, _| {
                assert!(!std::mem::replace(&mut called, true));
                Err(io::Error::from_raw_os_error(5))
            },
            None,
        )
        .unwrap_err();

        let (operation, cause) = write_failure(&error).unwrap();
        assert_eq!(operation, "rename_output");
        assert_eq!(cause.raw_os_error(), Some(5));
        assert_eq!(error.kind(), io::ErrorKind::PermissionDenied);
        assert_eq!(fs::read_dir(&parent.path).unwrap().count(), 0);
    }

    #[test]
    #[ignore = "requires KADRPROOF_TEST_SMB_ROOT pointing to a writable test share"]
    fn publishes_webp_in_a_guarded_staging_directory_over_smb() {
        let root = std::env::var_os("KADRPROOF_TEST_SMB_ROOT").unwrap();
        let temporary = tempfile::tempdir_in(root).unwrap();
        let parent = Directory::open(temporary.path()).unwrap();
        let staging = Directory::stage(&parent).unwrap();
        let name = OsStr::new("preview.webp");
        let data = b"complete WebP payload";

        publish(&staging, name, data).unwrap();

        let destination = parent.path.join("published");
        staging
            .publish_directory(&destination, &AtomicBool::new(false), &Metrics::default())
            .unwrap();
        drop(staging);
        assert_eq!(fs::read(destination.join(name)).unwrap(), data);
    }

    #[test]
    #[ignore = "requires KADRPROOF_TEST_SMB_ROOT pointing to a writable test share"]
    fn tracked_publication_and_owned_rollback_work_over_smb() {
        let root = std::env::var_os("KADRPROOF_TEST_SMB_ROOT").unwrap();
        let temporary = tempfile::tempdir_in(root).unwrap();
        let parent = Directory::open(temporary.path()).unwrap();
        let name = OsStr::new("preview.webp");
        let data = b"complete WebP payload";

        let recorded = publish_recorded(&parent, name, data, None).unwrap();

        assert_eq!(fs::read(parent.path.join(name)).unwrap(), data);
        recorded.remove().unwrap();
        drop(recorded);
        assert!(!parent.path.join(name).exists());
    }
}
