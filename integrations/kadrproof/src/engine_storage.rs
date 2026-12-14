use super::incident_id;
use serde::{Deserialize, Serialize};
use std::ffi::OsStr;
use std::fs::{self, File, Metadata};
use std::io::{self, Write};
use std::mem::{offset_of, size_of};
use std::os::windows::ffi::OsStrExt;
use std::os::windows::fs::{MetadataExt, OpenOptionsExt};
use std::os::windows::io::AsRawHandle;
use std::path::{Component, Path, PathBuf, Prefix};
use windows_sys::Win32::Foundation::GENERIC_WRITE;
use windows_sys::Win32::Storage::FileSystem::{
    DELETE, FILE_ATTRIBUTE_HIDDEN, FILE_ATTRIBUTE_NORMAL, FILE_ATTRIBUTE_OFFLINE,
    FILE_ATTRIBUTE_RECALL_ON_DATA_ACCESS, FILE_ATTRIBUTE_RECALL_ON_OPEN,
    FILE_ATTRIBUTE_REPARSE_POINT, FILE_BASIC_INFO, FILE_DISPOSITION_INFO,
    FILE_FLAG_BACKUP_SEMANTICS, FILE_FLAG_DELETE_ON_CLOSE, FILE_FLAG_OPEN_REPARSE_POINT,
    FILE_ID_INFO, FILE_READ_ATTRIBUTES, FILE_RENAME_INFO, FILE_SHARE_READ, FILE_SHARE_WRITE,
    FILE_WRITE_ATTRIBUTES, FileBasicInfo, FileDispositionInfo, FileIdInfo, FileRenameInfo,
    GetFileInformationByHandleEx, SetFileInformationByHandle,
};
use windows_sys::Win32::System::SystemInformation::{GlobalMemoryStatusEx, MEMORYSTATUSEX};

const DISALLOWED_ATTRIBUTES: u32 = FILE_ATTRIBUTE_REPARSE_POINT
    | FILE_ATTRIBUTE_OFFLINE
    | FILE_ATTRIBUTE_RECALL_ON_OPEN
    | FILE_ATTRIBUTE_RECALL_ON_DATA_ACCESS;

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
        })
    }

    pub fn stage(parent: &Directory) -> io::Result<Self> {
        let path = parent
            .path
            .join(format!(".kadrproof-export-{}", incident_id()));
        fs::create_dir(&path)?;
        match Self::open_with_access(&path, FILE_READ_ATTRIBUTES | DELETE) {
            Ok(directory) => Ok(directory),
            Err(error) => {
                let _ = fs::remove_dir(path);
                Err(error)
            }
        }
    }

    pub fn publish_directory(&self, destination: &Path) -> io::Result<()> {
        rename(&self.guard, destination, false)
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

pub(super) fn publish_with(
    parent: &Directory,
    name: &OsStr,
    data: &[u8],
    replace: bool,
    finish: impl FnOnce() -> io::Result<()>,
) -> io::Result<()> {
    debug_assert!(matches!(
        Path::new(name).components().collect::<Vec<_>>().as_slice(),
        [Component::Normal(_)]
    ));
    let destination = parent.path.join(name);
    let temporary = parent
        .path
        .join(format!(".kadrproof-{}.part", incident_id()));
    let mut file = File::options()
        .write(true)
        .access_mode(GENERIC_WRITE | DELETE)
        .create_new(true)
        .share_mode(0)
        .open(temporary)?;
    let result = file
        .write_all(data)
        .and_then(|_| file.sync_all())
        .and_then(|_| rename(&file, &destination, replace))
        .and_then(|_| finish());
    if result.is_err() {
        let disposition = FILE_DISPOSITION_INFO { DeleteFile: true };
        // SAFETY: This disposition refers only to the exact file this call created, never a
        // pathname that someone might have reassigned. This can also roll back a new file
        // when publishing a second dependent file failed.
        unsafe {
            SetFileInformationByHandle(
                file.as_raw_handle(),
                FileDispositionInfo,
                (&disposition as *const FILE_DISPOSITION_INFO).cast(),
                size_of::<FILE_DISPOSITION_INFO>() as u32,
            );
        }
    }
    result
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
