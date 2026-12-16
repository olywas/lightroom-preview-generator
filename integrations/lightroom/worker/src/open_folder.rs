//! Open the exact directory returned by Preview Generator. No shell command line.
use super::{CommunicationErrors, Reply, absolute, engine, error};
use std::io;
use std::os::windows::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::sync::mpsc;
use std::time::{Duration, Instant};
use windows_sys::Win32::System::Com::{
    COINIT_APARTMENTTHREADED, COINIT_DISABLE_OLE1DDE, CoInitializeEx, CoUninitialize,
};
use windows_sys::Win32::UI::Shell::{
    SEE_MASK_FLAG_NO_UI, SEE_MASK_NOASYNC, SHELLEXECUTEINFOW, ShellExecuteExW,
};
use windows_sys::Win32::UI::WindowsAndMessaging::SW_SHOWNORMAL;
use windows_sys::core::w;

const TIME_LIMIT: Duration = Duration::from_secs(15);
const UNAVAILABLE: &str = "LR_FOLDER_UNAVAILABLE";
const FAILED: &str = "LR_FOLDER_OPEN_FAILED";
const TIMEOUT: &str = "LR_FOLDER_OPEN_TIMEOUT";
type Outcome = Result<(), (&'static str, io::Error)>;

fn target(path: &Path) -> Option<PathBuf> {
    if !absolute(path) || !engine::preview_folder_name(path.file_name()?.to_str()?) {
        return None;
    }
    // Use normal drive/UNC syntax in Explorer and validate that same path on disk.
    let text = path.to_str()?;
    let normal = if let Some(unc) = text.strip_prefix(r"\\?\UNC\") {
        PathBuf::from(format!(r"\\{unc}"))
    } else {
        PathBuf::from(text.strip_prefix(r"\\?\").unwrap_or(text))
    };
    absolute(&normal).then_some(normal)
}

fn shell_open(path: &Path) -> io::Result<()> {
    let name: Vec<_> = path.as_os_str().encode_wide().chain([0]).collect();
    let mut request = SHELLEXECUTEINFOW {
        cbSize: size_of::<SHELLEXECUTEINFOW>() as u32,
        fMask: SEE_MASK_NOASYNC | SEE_MASK_FLAG_NO_UI,
        lpVerb: w!("open"),
        lpFile: name.as_ptr(),
        nShow: SW_SHOWNORMAL,
        ..Default::default()
    };
    // SAFETY: this dedicated thread owns its COM apartment. Both strings are
    // NUL-terminated and live through the synchronous handoff to Windows.
    unsafe {
        let flags = (COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE) as u32;
        let hr = CoInitializeEx(std::ptr::null(), flags);
        if hr < 0 {
            return Err(io::Error::from_raw_os_error(hr));
        }
        let result = if ShellExecuteExW(&mut request) == 0 {
            Err(io::Error::last_os_error())
        } else {
            Ok(())
        };
        CoUninitialize();
        result
    }
}

fn launch(
    path: PathBuf,
    limit: Duration,
    open: impl FnOnce(&Path) -> io::Result<()> + Send + 'static,
) -> Outcome {
    // A disconnected SMB share can block even the first metadata query. This
    // worker serves one request only and exits after returning its result.
    let (send, receive) = mpsc::sync_channel(1);
    let deadline = Instant::now() + limit;
    std::thread::Builder::new()
        .name("open-previews".into())
        .spawn(move || {
            let outcome = engine::with_readable_directory(&path, || {
                if Instant::now() >= deadline {
                    return Err((TIMEOUT, io::ErrorKind::TimedOut.into()));
                }
                open(&path).map_err(|err| (FAILED, err))
            })
            .unwrap_or_else(|err| Err((UNAVAILABLE, err)));
            let _ = send.send(outcome);
        })
        .map_err(|err| (FAILED, err))?;
    receive
        .recv_timeout(limit)
        .unwrap_or_else(|reason| match reason {
            mpsc::RecvTimeoutError::Timeout => Err((TIMEOUT, io::ErrorKind::TimedOut.into())),
            mpsc::RecvTimeoutError::Disconnected => Err((FAILED, io::ErrorKind::BrokenPipe.into())),
        })
}

pub(super) fn run(folder: Option<&Path>, en: bool, log: &CommunicationErrors) -> Reply {
    let Some(path) = folder.and_then(target) else {
        return error("LR_FOLDER_PATH_INVALID", en);
    };
    if let Err((code, cause)) = launch(path, TIME_LIMIT, shell_open) {
        log.record(code, &cause);
        return error(code, en);
    }
    Reply {
        status: "OK".into(),
        code: "LR_FOLDER_OPENED".into(),
        message: if en {
            "Folder sent to File Explorer."
        } else {
            "Przekazano folder do Eksploratora plików."
        }
        .into(),
        output: None,
        report: None,
        release: None,
        extra_line: None,
        client_event_id: None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn explorer_receives_only_the_full_preview_directory() {
        for (input, expected) in [
            (
                r"T:\Sesja & Łąka (01)\.previews-local",
                r"T:\Sesja & Łąka (01)\.previews-local",
            ),
            (
                r"\\nas\sesje\100% !\ .foto\.previews-local-a_2",
                r"\\nas\sesje\100% !\ .foto\.previews-local-a_2",
            ),
            (
                r"\\?\UNC\nas\sesje\.kadrproof-previews",
                r"\\nas\sesje\.kadrproof-previews",
            ),
            (
                r"\\?\D:\RAW\.hayfoto-previews-local",
                r"D:\RAW\.hayfoto-previews-local",
            ),
        ] {
            assert_eq!(target(Path::new(input)).unwrap(), Path::new(expected));
        }
    }

    #[test]
    #[ignore = "requires KADRPROOF_TEST_SMB_ROOT pointing to a writable test share"]
    fn hidden_preview_folder_on_smb_reaches_the_opener_with_the_original_unc_path() {
        use windows_sys::Win32::Storage::FileSystem::{FILE_ATTRIBUTE_HIDDEN, SetFileAttributesW};
        let root = std::env::var_os("KADRPROOF_TEST_SMB_ROOT").unwrap();
        let fixture = tempfile::tempdir_in(root).unwrap();
        let folder = fixture
            .path()
            .join("Sesja & Łąka (01)")
            .join(".previews-local");
        std::fs::create_dir_all(&folder).unwrap();
        let wide: Vec<_> = folder.as_os_str().encode_wide().chain([0]).collect();
        // SAFETY: this is a NUL-terminated path in a dedicated temporary test directory.
        assert_ne!(
            unsafe { SetFileAttributesW(wide.as_ptr(), FILE_ATTRIBUTE_HIDDEN) },
            0
        );
        std::fs::write(folder.join("manifest-00000000000000000001.json"), b"{}").unwrap();
        let path = target(&folder).unwrap();
        launch(path, TIME_LIMIT, move |actual| {
            assert_eq!(actual, folder);
            assert!(actual.is_dir());
            Ok(())
        })
        .unwrap();
    }

    #[test]
    fn valid_folder_is_handed_off_once_and_errors_do_not_become_success() {
        let fixture = tempfile::tempdir().unwrap();
        let path = fixture
            .path()
            .join("Sesja & 100% Żółć")
            .join(".previews-local");
        std::fs::create_dir_all(&path).unwrap();
        std::fs::write(path.join("manifest-00000000000000000001.json"), b"{}").unwrap();
        let expected = path.clone();
        launch(path.clone(), TIME_LIMIT, move |actual| {
            assert_eq!(actual, expected);
            Ok(())
        })
        .unwrap();
        let (code, err) = launch(path.clone(), TIME_LIMIT, |_| {
            Err(io::Error::from_raw_os_error(5))
        })
        .unwrap_err();
        assert_eq!((code, err.raw_os_error()), (FAILED, Some(5)));
        let (code, _) = launch(path, Duration::ZERO, |_| panic!("late open")).unwrap_err();
        assert_eq!(code, TIMEOUT);
    }
}
