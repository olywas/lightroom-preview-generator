use crate::diagnostics::{CommunicationErrors, discard};
use std::fs::{self, File};
use std::io::{self, Write};
use std::os::windows::fs::{MetadataExt, OpenOptionsExt};
use std::os::windows::io::AsRawHandle;
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, RecvTimeoutError};
use std::thread;
use std::time::{Duration, Instant};
use windows_sys::Win32::Foundation::GENERIC_WRITE;
use windows_sys::Win32::Storage::FileSystem::{
    BY_HANDLE_FILE_INFORMATION, DELETE, FILE_ATTRIBUTE_DIRECTORY, FILE_ATTRIBUTE_REPARSE_POINT,
    FILE_FLAG_OPEN_REPARSE_POINT, FILE_READ_ATTRIBUTES, GetFileInformationByHandle,
};

const CANCEL_POLL: Duration = Duration::from_millis(100);
const PROGRESS_INTERVAL: Duration = Duration::from_millis(250);

pub(super) fn watch_cancel<T>(
    path: &Path,
    errors: &CommunicationErrors,
    work: impl FnOnce(&AtomicBool) -> T,
) -> io::Result<T> {
    let cancel = &AtomicBool::new(cancel_requested(path, errors));
    if cancel.load(Ordering::Relaxed) {
        errors.note_cancel();
        return Ok(work(cancel));
    }

    thread::scope(|scope| {
        let (stop, finished) = mpsc::channel::<()>();
        let watcher = thread::Builder::new()
            .name("lightroom-cancel".into())
            .spawn_scoped(scope, move || {
                while finished.recv_timeout(CANCEL_POLL) == Err(RecvTimeoutError::Timeout) {
                    if cancel_requested(path, errors) {
                        errors.note_cancel();
                        cancel.store(true, Ordering::Relaxed);
                        break;
                    }
                }
            })?;
        let result = work(cancel);
        drop(stop);
        watcher.join().expect("join Lightroom cancellation watcher");
        Ok(result)
    })
}

fn cancel_requested(path: &Path, errors: &CommunicationErrors) -> bool {
    match fs::symlink_metadata(path) {
        Ok(metadata) => {
            metadata.is_file() && metadata.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT == 0
        }
        Err(error) if error.kind() == io::ErrorKind::NotFound => false,
        Err(error) => {
            errors.record_step("LR_CANCEL_MONITOR_READ", "cancel", "validate", &error);
            false
        }
    }
}

pub(super) struct ProgressFile<'a> {
    path: &'a Path,
    errors: &'a CommunicationErrors,
    identity: Option<[u32; 3]>,
    last_attempt: Option<Instant>,
}

impl<'a> ProgressFile<'a> {
    pub(super) fn new(path: &'a Path, errors: &'a CommunicationErrors) -> Self {
        Self {
            path,
            errors,
            identity: None,
            last_attempt: None,
        }
    }

    pub(super) fn publish(&mut self, done: usize, total: usize) {
        if total == 0
            || (done < total
                && self
                    .last_attempt
                    .is_some_and(|last| last.elapsed() < PROGRESS_INTERVAL))
        {
            return;
        }
        self.last_attempt = Some(Instant::now());
        let _ = self.write(format!("{done}/{total}\n").as_bytes());
    }

    fn write_error(&self, operation: &'static str, error: &io::Error) {
        self.errors
            .record_step("LR_PROGRESS_WRITE_FAILED", "progress", operation, error);
    }

    fn write(&mut self, bytes: &[u8]) -> io::Result<()> {
        // Restrict sharing only for the duration of a sample write. Readers that
        // deny write sharing can open the file between writes.
        let mut file = if let Some(identity) = self.identity {
            self.open_owned(identity, GENERIC_WRITE)
                .map_err(|(operation, error)| {
                    self.write_error(operation, &error);
                    error
                })?
        } else {
            let file = File::options()
                .write(true)
                .create_new(true)
                .access_mode(GENERIC_WRITE | DELETE | FILE_READ_ATTRIBUTES)
                .share_mode(0)
                .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
                .open(self.path)
                .inspect_err(|error| self.write_error("create", error))?;
            match file_identity(&file) {
                Ok(identity) => self.identity = Some(identity),
                Err(error) => {
                    if let Err(cleanup) = discard(&file) {
                        self.errors.record_step(
                            "LR_PROGRESS_CLEANUP_FAILED",
                            "progress",
                            "remove",
                            &cleanup,
                        );
                    }
                    self.write_error("validate", &error);
                    return Err(error);
                }
            }
            file
        };
        file.write_all(bytes)
            .inspect_err(|error| self.write_error("write", error))?;
        file.set_len(bytes.len() as u64)
            .inspect_err(|error| self.write_error("truncate", error))
    }

    fn open_owned(
        &self,
        identity: [u32; 3],
        access: u32,
    ) -> Result<File, (&'static str, io::Error)> {
        let file = File::options()
            .access_mode(access | FILE_READ_ATTRIBUTES)
            .share_mode(0)
            .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
            .open(self.path)
            .map_err(|error| ("open", error))?;
        if file_identity(&file).map_err(|error| ("validate", error))? != identity {
            return Err(("validate", io::ErrorKind::InvalidData.into()));
        }
        Ok(file)
    }

    fn remove(&self, identity: [u32; 3]) -> Result<(), (&'static str, io::Error)> {
        let remove = || {
            self.open_owned(identity, DELETE)
                .and_then(|file| discard(&file).map_err(|error| ("remove", error)))
        };
        for _ in 0..5 {
            match remove() {
                Err((_, error)) if matches!(error.raw_os_error(), Some(32 | 33)) => {
                    thread::sleep(Duration::from_millis(10));
                }
                result => return result,
            }
        }
        remove()
    }
}

impl Drop for ProgressFile<'_> {
    fn drop(&mut self) {
        if let Some(identity) = self.identity
            && let Err((operation, error)) = self.remove(identity)
            && error.kind() != io::ErrorKind::NotFound
        {
            self.errors
                .record_step("LR_PROGRESS_CLEANUP_FAILED", "progress", operation, &error);
        }
    }
}

fn file_identity(file: &File) -> io::Result<[u32; 3]> {
    let mut information = BY_HANDLE_FILE_INFORMATION::default();
    // SAFETY: The file handle is live and the output has the required type.
    if unsafe { GetFileInformationByHandle(file.as_raw_handle(), &mut information) } == 0 {
        return Err(io::Error::last_os_error());
    }
    if information.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT) != 0
    {
        return Err(io::ErrorKind::InvalidData.into());
    }
    Ok([
        information.dwVolumeSerialNumber,
        information.nFileIndexHigh,
        information.nFileIndexLow,
    ])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn watcher_delivers_a_request_without_any_progress_callbacks() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("preview.cancel");
        let errors = CommunicationErrors::default();
        let cancelled = watch_cancel(&path, &errors, |cancel| {
            assert!(!cancel.load(Ordering::Relaxed));
            fs::write(&path, b"").unwrap();
            let deadline = Instant::now() + Duration::from_secs(3);
            while !cancel.load(Ordering::Relaxed) && Instant::now() < deadline {
                thread::sleep(Duration::from_millis(10));
            }
            cancel.load(Ordering::Relaxed)
        })
        .unwrap();
        assert!(cancelled);
        assert!(path.exists());
    }

    #[test]
    fn new_samples_replace_old_bytes_and_cleanup_only_removes_the_workers_file() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("preview.progress");
        let errors = CommunicationErrors::default();
        let mut channel = ProgressFile::new(&path, &errors);
        channel.write(b"100/200\n").unwrap();
        channel.write(b"2/8\n").unwrap();
        assert_eq!(fs::read(&path).unwrap(), b"2/8\n");

        fs::rename(&path, directory.path().join("moved.progress")).unwrap();
        fs::write(&path, b"new file").unwrap();
        assert!(channel.write(b"3/8\n").is_err());
        drop(channel);
        assert_eq!(fs::read(&path).unwrap(), b"new file");
    }
}
