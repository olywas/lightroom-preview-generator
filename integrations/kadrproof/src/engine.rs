use crate::codec;
use serde::{Deserialize, Serialize, de::DeserializeOwned};
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;
use std::ffi::OsStr;
use std::fs::{self, File};
use std::io::{self, Read};

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::mpsc;
use std::thread;
use std::time::{SystemTime, UNIX_EPOCH};

#[path = "engine_storage.rs"]
mod storage;
use storage::{Directory, SourceStamp};
#[path = "engine_metrics.rs"]
pub mod metrics;
use metrics::Metrics;

pub const OUTPUT_DIRECTORY: &str = ".previews-local";
const COMPAT_LOCAL_DIRECTORY: &str = ".hayfoto-previews-local";
const PREVIOUS_OUTPUT_DIRECTORY: &str = ".kadrproof-previews";
const LEGACY_DIRECTORY: &str = ".hayfoto-previews";
const WEBP_DIRECTORY: &str = "webp";
const SESSION_FILENAME: &str = "session.json";
const LOCK_FILENAME: &str = ".session.lock";
const MAX_EDGE: u16 = 1600;
const MAX_JSON_BYTES: u64 = 32 * 1024 * 1024;
// Match the gallery's input limit. Keep a separate allowance for decoding.
const MAX_WEBP_BYTES: u64 = 6 * 1024 * 1024;
const VERIFY_WORKER_BYTES: u64 = 64 * 1024 * 1024;
const MAX_REPORTS: usize = 32;
const MAX_REPORT_BYTES: u64 = 8 * 1024 * 1024;
const SESSION_VERSION: u8 = 1;
const MANIFEST_VERSION: u8 = 3;
const PREVIOUS_MANIFEST_VERSION: u8 = 2;
const SESSION_SCHEMA: &str = "kadrproof-session";
const MANIFEST_SCHEMA: &str = "kadrproof-manifest";

#[derive(Clone, Debug)]
pub struct Progress {
    pub total: usize,
    pub processed: usize,
    pub generated: usize,
    pub skipped: usize,
    pub failed: usize,
    pub quality: u8,
    pub current: Option<String>,
}

#[derive(Debug)]
pub struct SourceReview {
    pub token: String,
    pub added: Vec<String>,
    pub missing: Vec<String>,
    pub modified: Vec<String>,
}

#[derive(Debug)]
pub struct Summary {
    pub review: Option<SourceReview>,
    pub counts: Option<PhotoCounts>,
    pub total: usize,
    pub generated: usize,
    pub skipped: usize,
    pub failed: usize,
    pub quality: u8,
    pub cancelled: bool,
    pub output_dir: PathBuf,
    pub available_output: Option<(u8, PathBuf)>,
    pub errors: Vec<String>,
    pub failed_files: Vec<String>,
    pub report_path: Option<PathBuf>,
}

impl Summary {
    fn progress(&self, current: Option<String>) -> Progress {
        Progress {
            total: self.total,
            processed: self.generated + self.skipped + self.failed,
            generated: self.generated,
            skipped: self.skipped,
            failed: self.failed,
            quality: self.quality,
            current,
        }
    }
}

#[derive(Deserialize, Serialize)]
struct Session {
    schema: String,
    version: u8,
    initial_quality: u8,
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
struct Preview {
    preview: String,
    source: SourceStamp,
    size: u64,
    sha256: String,
}

#[derive(Deserialize, Eq, PartialEq, Serialize)]
struct Manifest {
    schema: String,
    version: u8,
    #[serde(default)]
    source_format_version: u8,
    max_edge: u16,
    quality: u8,
    files: BTreeMap<String, Preview>,
}

#[derive(Deserialize)]
struct LegacyManifest {
    schema: String,
    version: u8,
    recipe: LegacyRecipe,
}

#[derive(Deserialize)]
struct LegacyRecipe {
    max_edge: u16,
    quality: u8,
    method: u8,
    revision: u8,
}

#[derive(Debug, Serialize)]
struct Diagnostic {
    id: String,
    code: &'static str,
    stage: &'static str,
    message: &'static str,
    #[serde(skip_serializing)]
    source: Option<Box<str>>,
    os_code: Option<i32>,
    #[serde(flatten, skip_serializing_if = "Option::is_none")]
    io_details: Option<Box<IoDetails>>,
    #[serde(flatten, skip_serializing_if = "Option::is_none")]
    codec_cause: Option<Box<CodecCause>>,
}

#[derive(Debug, Serialize)]
struct IoDetails {
    kind: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    operation: Option<&'static str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    role: Option<&'static str>,
    reason: &'static str,
    #[serde(flatten, skip_serializing_if = "Option::is_none")]
    retry: Option<storage::RetryEvidence>,
}

#[derive(Debug, Serialize)]
struct CodecCause {
    cause_code: Box<str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    libraw_status: Option<i32>,
}

impl Diagnostic {
    fn new(code: &'static str, stage: &'static str, message: &'static str) -> Self {
        Self {
            id: incident_id(),
            code,
            stage,
            message,
            source: None,
            os_code: None,
            io_details: None,
            codec_cause: None,
        }
    }

    fn io(mut self, cause: &io::Error) -> Self {
        let role = storage::write_role(cause);
        let retry = storage::write_retry(cause);
        let (operation, cause) = if let Some((step, inner)) = storage::write_failure(cause) {
            (Some(step), inner)
        } else {
            (None, cause)
        };
        self.os_code = cause.raw_os_error();
        self.io_details = Some(Box::new(IoDetails {
            kind: format!("{:?}", cause.kind()),
            operation,
            role,
            reason: match operation {
                Some("index_changed") => "changed",
                Some("index_in_use") => "sharing_violation",
                _ => metrics::io_reason(cause),
            },
            retry,
        }));
        self
    }

    fn io_at(mut self, role: &'static str, operation: &'static str) -> Self {
        if let Some(details) = &mut self.io_details {
            details.role.get_or_insert(role);
            details.operation.get_or_insert(operation);
        }
        self
    }

    fn display(&self) -> String {
        let label = self
            .source
            .as_ref()
            .map(|name| format!("{name} · "))
            .unwrap_or_default();
        let mut details = format!("{} · ID {}", self.code, self.id);
        if let Some(code) = self.os_code {
            details.push_str(&format!(" · system {code}"));
        }
        if let Some(cause) = &self.codec_cause {
            details.push_str(&format!(" · {}", cause.cause_code));
            if let Some(status) = cause.libraw_status {
                details.push_str(&format!(" · LibRaw {status}"));
            }
        }
        format!("{label}{} [{details}]", self.message)
    }
}

pub use crate::codec::supported as supported_source;

pub fn sample_from_folder(
    folder: &Path,
    quality: u8,
    preferred: Option<&Path>,
    cancel: &AtomicBool,
) -> Result<(PathBuf, Vec<u8>), String> {
    let check_cancel = || {
        if cancel.load(Ordering::Relaxed) {
            return Err(Diagnostic::new(
                "KADR_SAMPLE_CANCELLED",
                "sample",
                "Przerwano przygotowywanie próbki.",
            )
            .display());
        }
        Ok(())
    };
    check_cancel()?;
    validate_quality(quality)?;
    let (folder, _guards) = source_folder(folder)?;
    let preferred =
        preferred.filter(|path| path.parent() == Some(folder.as_path()) && supported_source(path));
    if let Some(path) = preferred {
        check_cancel()?;
        let result = encode_sample(path, quality);
        check_cancel()?;
        if let Ok(bytes) = result {
            return Ok((path.to_owned(), bytes));
        }
    }

    check_cancel()?;
    for entry in fs::read_dir(folder).map_err(|error| scan_problem(&error).display())? {
        check_cancel()?;
        let entry = entry.map_err(|error| scan_problem(&error).display())?;
        let path = entry.path();
        if Some(path.as_path()) == preferred
            || !supported_source(&path)
            || entry.file_type().is_ok_and(|kind| kind.is_dir())
        {
            continue;
        }
        let result = encode_sample(&path, quality);
        check_cancel()?;
        if let Ok(bytes) = result {
            return Ok((path, bytes));
        }
    }
    Err(Diagnostic::new(
        "KADR_SAMPLE_EMPTY",
        "sample",
        "Nie udało się przygotować próbki z folderu. Wybierz dostępne, poprawne zdjęcie JPEG lub RAW.",
    )
    .display())
}

pub fn sample_selected(path: &Path, quality: u8) -> Result<Vec<u8>, String> {
    validate_quality(quality)?;
    let path = storage::absolute(path).map_err(|error| source_unavailable(&error).display())?;
    let parent = path
        .parent()
        .ok_or_else(|| source_unavailable(&io::Error::other("brak folderu zdjęcia")).display())?;
    let _guards =
        storage::guard_ancestors(parent).map_err(|error| source_unavailable(&error).display())?;
    if !supported_source(&path) {
        return Err(Diagnostic::new(
            "KADR_SAMPLE_FORMAT",
            "sample",
            "Ten format próbki jest nieobsługiwany. Wybierz JPEG lub RAW.",
        )
        .display());
    }
    encode_sample(&path, quality)
}

fn encode_sample(path: &Path, quality: u8) -> Result<Vec<u8>, String> {
    let (guard, stamp) = open_source(path).map_err(|error| error.display())?;
    let result = encode(path, &guard, quality, None).map_err(|error| error.display())?;
    ensure_unchanged(&guard, &stamp).map_err(|error| error.display())?;
    Ok(result)
}

#[cfg(test)]
pub fn session_quality(folder: &Path, defaults: u8) -> Result<u8, String> {
    session_output(folder, defaults).map(|(quality, _)| quality)
}

pub fn session_output(folder: &Path, defaults: u8) -> Result<(u8, Option<PathBuf>), String> {
    validate_quality(defaults)?;
    let (path, _guards) = source_folder(folder)?;
    let existing = existing_session(&path)?;
    inspect_session(&path, defaults, existing.as_ref())
}

fn existing_session(source: &Path) -> Result<Option<(Directory, Session)>, String> {
    for name in [
        OUTPUT_DIRECTORY,
        COMPAT_LOCAL_DIRECTORY,
        PREVIOUS_OUTPUT_DIRECTORY,
    ] {
        if let Some(output) = Directory::open_optional(&source.join(name))
            .map_err(|error| output_problem(&error).display())?
        {
            lightroom_engine::validate_standalone_source(source, &output)?;
            if let Some(session) = load_session(&output)? {
                return Ok(Some((output, session)));
            }
        }
    }
    Ok(None)
}

fn images_path(output: &Path) -> PathBuf {
    if output.ends_with(PREVIOUS_OUTPUT_DIRECTORY) {
        output.join(WEBP_DIRECTORY)
    } else {
        output.to_owned()
    }
}

fn inspect_session(
    source: &Path,
    defaults: u8,
    existing: Option<&(Directory, Session)>,
) -> Result<(u8, Option<PathBuf>), String> {
    if let Some((output, session)) = existing {
        let (_, active) = active_manifest(output)?;
        let manifest = active.as_ref().map(|(_, manifest)| manifest);
        let quality = manifest.map_or(session.initial_quality, |manifest| manifest.quality);
        return Ok((
            quality,
            published_output(output, quality, manifest).map_err(|error| error.display())?,
        ));
    }
    Ok((load_legacy_quality(source)?.unwrap_or(defaults), None))
}

pub fn run(
    folder: &Path,
    defaults: u8,
    cancel: &AtomicBool,
    progress: impl FnMut(Progress),
) -> Result<Summary, String> {
    run_batch(folder, defaults, None, cancel, progress)
}

pub fn regenerate(
    folder: &Path,
    quality: u8,
    cancel: &AtomicBool,
    progress: impl FnMut(Progress),
) -> Result<Summary, String> {
    run_batch(folder, quality, Some(quality), cancel, progress)
}

fn run_batch(
    folder: &Path,
    defaults: u8,
    override_quality: Option<u8>,
    cancel: &AtomicBool,
    mut emit: impl FnMut(Progress),
) -> Result<Summary, String> {
    validate_quality(defaults)?;
    let (source, _source_guards) = source_folder(folder)?;
    let sources = discover(&source, cancel)?;
    let existing = existing_session(&source)?;
    let output_dir = existing.as_ref().map_or_else(
        || source.join(OUTPUT_DIRECTORY),
        |(output, _)| images_path(&output.path),
    );
    let mut summary = Summary {
        review: None,
        counts: None,
        total: sources.len(),
        generated: 0,
        skipped: 0,
        failed: 0,
        quality: defaults,
        cancelled: cancel.load(Ordering::Relaxed),
        output_dir,
        available_output: None,
        errors: Vec::new(),
        failed_files: Vec::new(),
        report_path: None,
    };
    if sources.is_empty() || summary.cancelled {
        let (saved_quality, available) = inspect_session(&source, defaults, existing.as_ref())?;
        summary.quality = override_quality.unwrap_or(saved_quality);
        summary.available_output = available.map(|path| (saved_quality, path));
        if let Some((_, path)) = &summary.available_output {
            summary.output_dir = path.clone();
        }
        emit(summary.progress(None));
        return Ok(summary);
    }

    let output = match existing {
        Some((output, _)) => output,
        None => Directory::make(&summary.output_dir)
            .map_err(|error| output_problem(&error).display())?,
    };
    let _lock = session_lock(&output)?;
    lightroom_engine::validate_standalone_source(&source, &output)?;
    let session = match load_session(&output)? {
        Some(session) => session,
        None => {
            let session = Session {
                schema: SESSION_SCHEMA.into(),
                version: SESSION_VERSION,
                initial_quality: load_legacy_quality(&source)?.unwrap_or(defaults),
            };
            publish_json(&output, SESSION_FILENAME, &session)
                .map_err(|error| output_problem(&error).display())?;
            session
        }
    };
    // Only mark a directory hidden after confirming it belongs to this generator.
    // Some SMB servers expose dot-directories but do not implement DOS attributes.
    let _ = output.ensure_hidden();
    let (sequence, active) = active_manifest(&output)?;
    let saved_manifest = active.as_ref().map(|(_, manifest)| manifest);
    let saved_quality = saved_manifest.map_or(session.initial_quality, |manifest| manifest.quality);
    let quality = override_quality.unwrap_or(saved_quality);
    let image_directory;
    let images = if summary.output_dir == output.path {
        &output
    } else {
        image_directory = Directory::make(&summary.output_dir)
            .map_err(|error| output_problem(&error).display())?;
        &image_directory
    };
    summary.quality = quality;
    let (files, mut failures) = collect_previews(
        &sources,
        images,
        PreviewCache::Checkpoints,
        &mut summary,
        cancel,
        None,
        &mut emit,
    )?;
    if !summary.cancelled && failures.is_empty() {
        let manifest = Manifest {
            schema: MANIFEST_SCHEMA.into(),
            version: MANIFEST_VERSION,
            source_format_version: 1,
            max_edge: MAX_EDGE,
            quality,
            files,
        };
        let verified = manifest
            .files
            .values()
            .take_while(|_| !cancel.load(Ordering::Relaxed))
            .all(|preview| verified_manifest_preview(images, preview));
        summary.cancelled = cancel.load(Ordering::Relaxed);
        if !summary.cancelled {
            if verified {
                if active.as_ref().is_none_or(|(current_sequence, current)| {
                    *current_sequence != sequence || current != &manifest
                }) {
                    let next = sequence
                        .checked_add(1)
                        .ok_or_else(|| invalid_manifest().display())?;
                    publish_json(&output, &format!("manifest-{next:020}.json"), &manifest)
                        .map_err(|error| output_problem(&error).display())?;
                }
                summary.available_output = Some((quality, images.path.clone()));
            } else {
                failures.push(Diagnostic::new(
                    "KADR_OUTPUT_VERIFY",
                    "output",
                    "Nie można potwierdzić zapisanych podglądów. Sprawdź dostęp do dysku i ponów.",
                ));
            }
        }
    }
    if summary.available_output.is_none() {
        match published_output(&output, saved_quality, saved_manifest) {
            Ok(path) => summary.available_output = path.map(|path| (saved_quality, path)),
            Err(error) => failures.push(error),
        }
    }
    record_failures(&output, &mut summary, &failures, ReportPolicy::Session);
    Ok(summary)
}

type BatchResult = (BTreeMap<String, Preview>, Vec<Diagnostic>);

enum PreviewCache<'a> {
    Checkpoints,
    Manifest(Option<&'a Manifest>),
    TrackedManifest(&'a Manifest, &'a mut Vec<storage::PublishedFile>),
}

#[derive(Default)]
struct WriteStreak(u8);

impl WriteStreak {
    // A broken destination must not keep the decoder busy for the whole shoot.
    // Source errors remain per-photo, and stopping is not a user cancellation.
    fn stop(&mut self, failure: Option<&Diagnostic>) -> bool {
        if let Some(failure) = failure.filter(|f| f.code == "KADR_OUTPUT_WRITE") {
            self.0 = self.0.saturating_add(1);
            self.0 >= 3 || matches!(failure.os_code, Some(5 | 112))
        } else {
            self.0 = 0;
            false
        }
    }
}

fn collect_previews(
    sources: &[PathBuf],
    images: &Directory,
    cache: PreviewCache<'_>,
    summary: &mut Summary,
    cancel: &AtomicBool,
    metrics: Option<&Metrics>,
    emit: &mut impl FnMut(Progress),
) -> Result<BatchResult, String> {
    let quality = summary.quality;
    let checkpointed = matches!(cache, PreviewCache::Checkpoints);
    let (active, mut published) = match cache {
        PreviewCache::Manifest(manifest) => (manifest, None),
        PreviewCache::TrackedManifest(manifest, files) => (Some(manifest), Some(files)),
        PreviewCache::Checkpoints => (None, None),
    };
    let checkpoint_root = checkpointed
        .then(|| Directory::make(&images.path.join(".state")))
        .transpose()
        .map_err(|error| output_problem(&error).display())?;
    let state = checkpoint_root
        .as_ref()
        .map(|root| Directory::make(&root.path.join(format!("q{quality:03}"))))
        .transpose()
        .map_err(|error| output_problem(&error).display())?;
    let checkpoints = state
        .as_ref()
        .map(checkpoints)
        .transpose()
        .map_err(|error| output_problem(&error).display())?;
    emit(summary.progress(None));

    let mut failures = Vec::new();
    let mut files = BTreeMap::new();
    let mut streak = WriteStreak::default();
    let width = worker_limit().min(sources.len());
    if let Some(metrics) = metrics {
        metrics.decode_workers(width);
    }
    ordered_workers(
        sources.len(),
        width,
        cancel,
        |index| {
            prepare_preview(
                &sources[index],
                quality,
                images,
                checkpoints.as_ref(),
                active,
                metrics,
            )
        },
        |index, prepared| {
            let printable = sources[index]
                .file_name()
                .unwrap_or_default()
                .to_string_lossy()
                .into_owned();
            let stop = match prepared.and_then(|prepared| {
                let pending = matches!(prepared.payload, Payload::Pending(_));
                let finish =
                    || prepared.finish(images, state.as_ref(), published.as_deref_mut(), metrics);
                if let Some(metrics) = metrics.filter(|_| pending) {
                    metrics.measure("write_webp", finish)
                } else {
                    finish()
                }
            }) {
                Ok((preview, created)) => {
                    files.insert(printable.clone(), preview);
                    if created {
                        summary.generated += 1;
                    } else {
                        summary.skipped += 1;
                    }
                    streak.stop(None)
                }
                Err(mut failure) => {
                    let stop = streak.stop(Some(&failure));
                    if let Some(metrics) = metrics {
                        if stop {
                            metrics.terminal_failure(&failure);
                        } else {
                            metrics.failure(&failure);
                        }
                    }
                    failure.source = Some(printable.clone().into_boxed_str());
                    summary.failed_files.push(printable.clone());
                    summary.failed += 1;
                    failures.push(failure);
                    stop
                }
            };
            emit(summary.progress(Some(printable)));
            stop
        },
    )
    .map_err(|error| error.display())?;

    summary.cancelled = cancel.load(Ordering::Relaxed);
    Ok((files, failures))
}

enum ReportPolicy {
    Session,
    Temporary,
}

fn record_failures(
    output: &Directory,
    summary: &mut Summary,
    failures: &[Diagnostic],
    policy: ReportPolicy,
) {
    if !failures.is_empty() {
        summary
            .errors
            .extend(failures.iter().map(Diagnostic::display));
        match write_report(output, summary, failures, policy) {
            Ok(path) => summary.report_path = Some(path),
            Err(error) => summary.errors.push(error.display()),
        }
    }
}

fn source_folder(folder: &Path) -> Result<(PathBuf, Vec<Directory>), String> {
    let resolve = || {
        let path = storage::absolute(folder)?;
        let guards = storage::guard_ancestors(&path)?;
        Ok::<_, io::Error>((path, guards))
    };
    resolve().map_err(|error| {
        Diagnostic::new(
            "KADR_FOLDER_UNAVAILABLE",
            "scan",
            "Nie można odczytać tego folderu. Wybierz istniejący folder bez przekierowań.",
        )
        .io(&error)
        .display()
    })
}

fn worker_limit() -> usize {
    decode_limit(
        thread::available_parallelism().map_or(1, |n| n.get()),
        storage::available_memory(),
    )
}

fn decode_limit(logical_cpus: usize, available: u64) -> usize {
    // Reserve 2 GiB for Windows and the UI and 1.5 GiB for each active decode.
    let remainder = available.saturating_sub(2 * 1024 * 1024 * 1024);
    let memory = (remainder / (1536 * 1024 * 1024)) as usize;
    (logical_cpus / 2).min(memory).clamp(1, 6)
}

fn verify_limit(logical_cpus: usize, available: u64) -> usize {
    // Budget for the compressed file, decoded pixels and decoder scratch space.
    let remainder = available.saturating_sub(2 * 1024 * 1024 * 1024);
    let memory = (remainder / VERIFY_WORKER_BYTES) as usize;
    logical_cpus.min(memory).clamp(1, 4)
}

fn verification_width(jobs: usize) -> usize {
    verify_limit(
        thread::available_parallelism().map_or(1, |n| n.get()),
        storage::available_memory(),
    )
    .min(jobs)
}

fn ordered_workers<T: Send>(
    jobs: usize,
    width: usize,
    cancel: &AtomicBool,
    prepare: impl Fn(usize) -> T + Sync,
    mut collect: impl FnMut(usize, T) -> bool,
) -> Result<(), Diagnostic> {
    let interrupted = || {
        Diagnostic::new(
            "KADR_WORKER_UNAVAILABLE",
            "worker",
            "Dekoder przerwał pracę. Uruchom zadanie ponownie, aby wznowić od zapisanych podglądów.",
        )
    };
    thread::scope(|scope| {
        let width = width.min(jobs);
        let mut lanes = Vec::with_capacity(width);
        for first_job in 0..width {
            let (send_job, receive_job) = mpsc::sync_channel(1);
            let (send_result, receive_result) = mpsc::sync_channel(1);
            let prepare = &prepare;
            thread::Builder::new()
                .name(format!("kadrproof-decode-{first_job}"))
                .spawn_scoped(scope, move || {
                    while let Ok(job) = receive_job.recv() {
                        if cancel.load(Ordering::Relaxed) {
                            break;
                        }
                        let result =
                            std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| prepare(job)));
                        if send_result.send(result).is_err() {
                            break;
                        }
                    }
                })
                .map_err(|error| interrupted().io(&error))?;
            if send_job.send(first_job).is_err() {
                return if cancel.load(Ordering::Relaxed) {
                    Ok(())
                } else {
                    Err(interrupted())
                };
            }
            lanes.push((send_job, receive_result));
        }
        for job in 0..jobs {
            if cancel.load(Ordering::Relaxed) {
                break;
            }
            let (send_job, receive_result) = &lanes[job % width];
            let result = receive_result.recv();
            if cancel.load(Ordering::Relaxed) {
                break;
            }
            if collect(
                job,
                result
                    .map_err(|_| interrupted())?
                    .map_err(|_| interrupted())?,
            ) {
                break;
            }
            let next_job = job + width;
            if next_job < jobs
                && !cancel.load(Ordering::Relaxed)
                && send_job.send(next_job).is_err()
                && !cancel.load(Ordering::Relaxed)
            {
                return Err(interrupted());
            }
        }
        Ok(())
    })
}

fn discover(folder: &Path, cancel: &AtomicBool) -> Result<Vec<PathBuf>, String> {
    let list = || {
        let mut sources = Vec::new();
        for entry in fs::read_dir(folder)? {
            if cancel.load(Ordering::Relaxed) {
                break;
            }
            let entry = entry?;
            if supported_source(Path::new(&entry.file_name())) && !entry.file_type()?.is_dir() {
                sources.push(entry.path());
            }
        }
        sources.sort();
        Ok::<_, io::Error>(sources)
    };
    list().map_err(|error| scan_problem(&error).display())
}

fn scan_problem(error: &io::Error) -> Diagnostic {
    Diagnostic::new(
        "KADR_FOLDER_SCAN",
        "scan",
        "Nie udało się odczytać listy zdjęć. Sprawdź dostęp do folderu i ponów.",
    )
    .io(error)
}

fn session_lock(output: &Directory) -> Result<File, String> {
    let path = output.path.join(LOCK_FILENAME);
    if path
        .symlink_metadata()
        .is_err_and(|error| error.kind() == io::ErrorKind::NotFound)
    {
        // An existing directory without a marker may be adopted only if empty. A staging
        // file left by this application before completing the first marker can be bypassed.
        let listing =
            fs::read_dir(&output.path).map_err(|error| output_problem(&error).display())?;
        let mut foreign_entries = false;
        let mut marker_present = false;
        for entry in listing {
            let name = entry
                .map_err(|error| output_problem(&error).display())?
                .file_name();
            let label = name.to_string_lossy();
            marker_present |= label == LOCK_FILENAME;
            foreign_entries |= label != LOCK_FILENAME && !label.starts_with(".kadrproof-");
        }
        if foreign_entries && !marker_present && path.symlink_metadata().is_err() {
            return Err(output_problem(&io::Error::other("obcy folder podglądów")).display());
        }
        match storage::publish(output, OsStr::new(LOCK_FILENAME), b"") {
            Ok(()) => {}
            Err(error) if collision(&error) => {}
            Err(error) => return Err(output_problem(&error).display()),
        }
    }

    let lock = storage::lock_file(&path).map_err(|error| match error.raw_os_error() {
        Some(32 | 33) => Diagnostic::new(
            "KADR_SESSION_BUSY",
            "session",
            "Ten folder jest już przetwarzany. Poczekaj na zakończenie drugiego uruchomienia.",
        )
        .io(&error)
        .display(),
        _ => output_problem(&error).display(),
    })?;
    let metadata = lock
        .metadata()
        .map_err(|error| output_problem(&error).display())?;
    if !metadata.is_file() || metadata.len() != 0 || metadata.file_type().is_symlink() {
        return Err(output_problem(&io::Error::other("obcy plik blokady")).display());
    }
    Ok(lock)
}

fn load_session(output: &Directory) -> Result<Option<Session>, String> {
    let path = output.path.join(SESSION_FILENAME);
    let session = read_json::<Session>(&path).map_err(|_| invalid_manifest().display())?;
    if session.as_ref().is_some_and(|session| {
        session.schema != SESSION_SCHEMA
            || session.version != SESSION_VERSION
            || session.initial_quality > 100
    }) {
        return Err(invalid_manifest().display());
    }
    Ok(session)
}

fn load_legacy_quality(source: &Path) -> Result<Option<u8>, String> {
    let directory = Directory::open_optional(&source.join(LEGACY_DIRECTORY))
        .map_err(|_| invalid_manifest().display())?;
    let Some(directory) = directory else {
        return Ok(None);
    };
    let manifest = read_json::<LegacyManifest>(&directory.path.join("manifest.json"))
        .map_err(|_| invalid_manifest().display())?;
    let Some(manifest) = manifest else {
        return Ok(None);
    };
    if manifest.schema != "hayfoto-preview-manifest"
        || manifest.version != 1
        || manifest.recipe.revision != 1
        || manifest.recipe.max_edge != MAX_EDGE
        || manifest.recipe.quality > 100
        || manifest.recipe.method != 5
    {
        return Err(invalid_manifest().display());
    }
    // The old format records size and modification time, which can match a replacement
    // photo. Migrate the quality and build the preview from the current source.
    Ok(Some(manifest.recipe.quality))
}

fn active_manifest(output: &Directory) -> Result<(u64, Option<(u64, Manifest)>), String> {
    let read = || {
        let mut candidates = BTreeMap::new();
        for entry in fs::read_dir(&output.path)? {
            let entry = entry?;
            let name = entry.file_name();
            if let Some(sequence) = name
                .to_str()
                .and_then(|name| name.strip_prefix("manifest-"))
                .and_then(|name| name.strip_suffix(".json"))
                .filter(|value| {
                    value.len() == 20 && value.bytes().all(|byte| byte.is_ascii_digit())
                })
                .and_then(|value| value.parse::<u64>().ok())
            {
                candidates.insert(sequence, entry.path());
            }
        }
        let max = candidates
            .last_key_value()
            .map_or(0, |(&sequence, _)| sequence);
        let active = candidates.into_iter().rev().find_map(|(sequence, path)| {
            read_json::<Manifest>(&path)
                .ok()
                .flatten()
                .filter(|manifest| {
                    manifest.schema == MANIFEST_SCHEMA
                        && matches!(
                            manifest.version,
                            1 | PREVIOUS_MANIFEST_VERSION | MANIFEST_VERSION
                        )
                        && (manifest.source_format_version == 0
                            || (manifest.version == MANIFEST_VERSION
                                && manifest.source_format_version == 1))
                        && manifest.max_edge == MAX_EDGE
                        && manifest.quality <= 100
                })
                .map(|manifest| (sequence, manifest))
        });
        Ok::<_, io::Error>((max, active))
    };
    read().map_err(|error| output_problem(&error).display())
}

fn published_output(
    output: &Directory,
    quality: u8,
    active: Option<&Manifest>,
) -> Result<Option<PathBuf>, Diagnostic> {
    let verify = || {
        let previous_path = output
            .path
            .join(format!("q{quality:03}-v{PREVIOUS_MANIFEST_VERSION}"));
        let previous = active.filter(|manifest| manifest.version == PREVIOUS_MANIFEST_VERSION);
        if previous.is_some()
            && let Some(images) = Directory::open_optional(&previous_path)?
            && has_published_preview(&images, &[".state"], previous)?
        {
            return Ok(Some(images.path));
        }
        if let Some(images) = Directory::open_optional(&images_path(&output.path))?
            && has_published_preview(
                &images,
                &[".state", &format!("q{quality:03}")],
                active.filter(|manifest| manifest.version == MANIFEST_VERSION),
            )?
        {
            return Ok(Some(images.path));
        }
        // Before v2 committed its first manifest, only its checkpoints recorded progress.
        if active.is_none_or(|manifest| manifest.version == 1)
            && let Some(images) = Directory::open_optional(&previous_path)?
            && has_published_preview(&images, &[".state"], None)?
        {
            return Ok(Some(images.path));
        }
        Ok::<_, io::Error>(None)
    };
    verify().map_err(|error| output_problem(&error))
}

fn has_published_preview(
    images: &Directory,
    state_components: &[&str],
    active: Option<&Manifest>,
) -> io::Result<bool> {
    if active.is_some_and(|manifest| {
        manifest
            .files
            .values()
            .any(|preview| verified_manifest_preview(images, preview))
    }) {
        return Ok(true);
    }
    let mut path = images.path.clone();
    let mut directories = Vec::new();
    for component in state_components {
        path.push(component);
        let Some(directory) = Directory::open_optional(&path)? else {
            return Ok(false);
        };
        directories.push(directory);
    }
    // A checkpoint is committed after its WebP. One surviving pair is enough to open the folder.
    for entry in fs::read_dir(&path)? {
        let entry = entry?;
        let name = entry.file_name();
        if let Some(key) = checkpoint_key(&name)
            && let Ok(Some(preview)) = read_json::<Preview>(&entry.path())
            && verified_preview(images, &preview, key)
        {
            return Ok(true);
        }
    }
    Ok(false)
}

fn verified_manifest_preview(images: &Directory, preview: &Preview) -> bool {
    preview
        .preview
        .split_once('-')
        .is_some_and(|(key, _)| is_hex(key, 64) && verified_preview(images, preview, key))
}

fn checkpoint_key(name: &OsStr) -> Option<&str> {
    let (key, _) = name.to_str()?.split_once('-')?;
    (is_hex(key, 64) && Path::new(name).extension() == Some(OsStr::new("json"))).then_some(key)
}

fn checkpoints(state: &Directory) -> io::Result<BTreeMap<String, Vec<PathBuf>>> {
    let mut found = BTreeMap::<String, Vec<PathBuf>>::new();
    for entry in fs::read_dir(&state.path)? {
        let entry = entry?;
        let name = entry.file_name();
        if let Some(key) = checkpoint_key(&name) {
            found.entry(key.to_owned()).or_default().push(entry.path());
        }
    }
    Ok(found)
}

struct Prepared {
    guard: File,
    stamp: SourceStamp,
    payload: Payload,
}

enum Payload {
    Current(Preview),
    Pending(EncodedWebp),
}

// The two hash fields are verified by the gallery. Both readers also accept
// three numeric groups. Keep the searchable frame number next to ".webp".
fn frame_number(name: &str) -> Option<&str> {
    let stem = Path::new(name).file_stem()?.to_str()?;
    let numbers = || {
        stem.rsplit(|c: char| !c.is_ascii_digit())
            .filter(|s| !s.is_empty())
    };
    // An OS copy suffix such as "(1)" should not hide a four-digit camera number.
    numbers()
        .find(|s| (3..=12).contains(&s.len()))
        .or_else(|| numbers().find(|s| s.len() <= 2))
}

struct EncodedWebp {
    identity: String,
    suffix: String,
    sha256: String,
    bytes: Vec<u8>,
}

impl EncodedWebp {
    fn new(key: &str, bytes: Vec<u8>) -> Self {
        let sha256 = digest(&bytes);
        Self {
            identity: format!("{key}-{}", &sha256[..16]),
            suffix: String::new(),
            sha256,
            bytes,
        }
    }

    fn for_gallery(&mut self, name: &str, quality: u8, previous: Option<&Preview>) {
        // A lost preview may be regenerated while an existing gallery still
        // references its old path. Never take a path directly from the JSON.
        if let Some(old) = previous
            && old.sha256 == self.sha256
            && let Some(suffix) = old
                .preview
                .strip_suffix(".webp")
                .and_then(|stem| stem.strip_prefix(&self.identity))
            && (suffix.is_empty() || suffix.starts_with('-'))
            && suffix.len() <= 79
            && suffix.bytes().all(|b| hex(b) || b == b'-')
        {
            self.suffix = suffix.to_owned();
        } else if let Some(number) = frame_number(name) {
            self.suffix = format!("-{MAX_EDGE}-{quality}-{number}");
        }
    }
}

impl Prepared {
    fn finish(
        self,
        profile: &Directory,
        state: Option<&Directory>,
        published: Option<&mut Vec<storage::PublishedFile>>,
        metrics: Option<&Metrics>,
    ) -> Result<(Preview, bool), Diagnostic> {
        ensure_unchanged(&self.guard, &self.stamp)?;
        match self.payload {
            Payload::Current(preview) => Ok((preview, false)),
            Payload::Pending(webp) => {
                store_preview(profile, state, &webp, self.stamp, published, metrics)
                    .map(|preview| (preview, true))
                    .map_err(|error| output_problem(&error))
            }
        }
    }
}

fn prepare_preview(
    path: &Path,
    quality: u8,
    profile: &Directory,
    checkpoints: Option<&BTreeMap<String, Vec<PathBuf>>>,
    active: Option<&Manifest>,
    metrics: Option<&Metrics>,
) -> Result<Prepared, Diagnostic> {
    let name = path
        .file_name()
        .and_then(OsStr::to_str)
        .ok_or_else(|| source_unavailable(&io::Error::other("nazwa UTF-16")))?;
    let (guard, stamp) = match metrics {
        Some(metrics) => metrics.measure("read_attributes", || open_source(path)),
        None => open_source(path),
    }?;
    let key = preview_key(name, quality, &stamp).map_err(|error| output_problem(&error))?;
    if let Some(preview) = active.and_then(|manifest| manifest.files.get(name))
        && preview.source == stamp
        && verified_preview(profile, preview, &key)
    {
        return Ok(Prepared {
            guard,
            stamp,
            payload: Payload::Current(preview.clone()),
        });
    }
    if let Some(existing) = checkpoints.and_then(|cache| cache.get(&key)) {
        for path in existing {
            if let Ok(Some(preview)) = read_json::<Preview>(path)
                && preview.source == stamp
                && verified_preview(profile, &preview, &key)
            {
                return Ok(Prepared {
                    guard,
                    stamp,
                    payload: Payload::Current(preview),
                });
            }
        }
    }

    let mut webp = EncodedWebp::new(&key, encode(path, &guard, quality, metrics)?);
    if checkpoints.is_none() {
        webp.for_gallery(name, quality, active.and_then(|m| m.files.get(name)));
    }
    Ok(Prepared {
        guard,
        stamp,
        payload: Payload::Pending(webp),
    })
}

fn preview_key(name: &str, quality: u8, stamp: &SourceStamp) -> io::Result<String> {
    let payload =
        serde_json::to_vec(&(MANIFEST_VERSION, quality, name, stamp)).map_err(io::Error::other)?;
    Ok(digest(&payload))
}

fn open_source(path: &Path) -> Result<(File, SourceStamp), Diagnostic> {
    let guard = storage::read_file(path).map_err(|error| source_unavailable(&error))?;
    let stamp = SourceStamp::read(&guard).map_err(|error| source_unavailable(&error))?;
    Ok((guard, stamp))
}

fn ensure_unchanged(file: &File, stamp: &SourceStamp) -> Result<(), Diagnostic> {
    let current = SourceStamp::read(file).map_err(|error| source_unavailable(&error))?;
    if current != *stamp {
        return Err(Diagnostic::new(
            "KADR_SOURCE_CHANGED",
            "read",
            "Zdjęcie zmieniło się podczas odczytu. Poczekaj na zakończenie zapisu i ponów.",
        ));
    }
    Ok(())
}

fn encode(
    path: &Path,
    guard: &File,
    quality: u8,
    metrics: Option<&Metrics>,
) -> Result<Vec<u8>, Diagnostic> {
    let bytes = match metrics {
        Some(metrics) => codec::encode_observed(
            path,
            quality,
            Some(guard),
            Some(&mut |phase, duration, failed| {
                let stage = match phase {
                    codec::CodecPhase::Read => "read_source",
                    codec::CodecPhase::Generate => "generate_webp",
                };
                metrics.record(stage, duration, failed);
            }),
        ),
        None => codec::encode_observed(path, quality, Some(guard), None),
    }
    .map_err(|error| decode_problem(&error))?;
    if is_webp(&bytes) && bytes.len() as u64 <= MAX_WEBP_BYTES {
        Ok(bytes)
    } else {
        Err(decode_problem("CODEC_WEBP_OUTPUT"))
    }
}

fn decode_problem(error: &str) -> Diagnostic {
    let (code, cause) = error.split_once(": ").unwrap_or((error, ""));
    let message = match code {
        "CODEC_SOURCE_READ" | "CODEC_SOURCE_LOCAL" => {
            "Nie można odczytać zdjęcia. Sprawdź dostęp do pliku i ponów."
        }
        "CODEC_SOURCE_EMPTY" => {
            "Plik zdjęcia jest pusty. Skopiuj zdjęcie ponownie albo wskaż poprawny plik."
        }
        "CODEC_SOURCE_SIZE" | "CODEC_IMAGE_LIMIT" => {
            "Rozmiar pliku lub wymiary zdjęcia przekraczają limit. Wybierz mniejszy plik."
        }
        "CODEC_SOURCE_CHANGED" => {
            "Zdjęcie zmieniło się podczas odczytu. Poczekaj na zakończenie zapisu i ponów."
        }
        "CODEC_SOURCE_MEMORY" | "CODEC_RAW_MEMORY" => {
            "Brakuje pamięci na przetworzenie zdjęcia. Zamknij inne aplikacje i ponów."
        }
        "CODEC_RAW_LIBRARY" | "CODEC_RAW_ABI" => {
            "Nie można uruchomić dekodera RAW. Sprawdź, czy folder codec znajduje się obok pliku programu."
        }
        "CODEC_X3F_CONTAINER" => {
            "Nie udało się odczytać struktury zdjęcia Sigma X3F. Sprawdź pełną kopię pliku lub wyeksportuj JPEG z Sigma Photo Pro."
        }
        "CODEC_X3F_PREVIEW" => {
            "Nie udało się odczytać osadzonego podglądu zdjęcia Sigma X3F. Wyeksportuj JPEG z Sigma Photo Pro."
        }
        "CODEC_WEBP_CONFIG" | "CODEC_WEBP_ENCODE" | "CODEC_WEBP_OUTPUT" => {
            "Nie udało się zapisać obrazu w formacie WebP. Ponów i sprawdź kod błędu, jeśli problem powróci."
        }
        _ => "Nie udało się odczytać obrazu. Sprawdź, czy plik jest poprawny i obsługiwany.",
    };
    let mut diagnostic = Diagnostic::new("KADR_SOURCE_DECODE", "encode", message);
    // Never pass codec or OS messages through verbatim. Keep only a stable codec code and
    // numeric statuses so library, OS and source paths do not appear in reports.
    let status = |prefix| {
        cause
            .trim_end_matches(')')
            .rsplit_once(prefix)?
            .1
            .parse()
            .ok()
    };
    diagnostic.os_code = status("(os error ");
    if code.len() <= 64
        && code.starts_with("CODEC_")
        && code
            .bytes()
            .all(|byte| byte.is_ascii_uppercase() || byte.is_ascii_digit() || byte == b'_')
    {
        diagnostic.codec_cause = Some(Box::new(CodecCause {
            cause_code: code.into(),
            libraw_status: status("(LibRaw "),
        }));
    }
    diagnostic
}

fn store_preview(
    profile: &Directory,
    state: Option<&Directory>,
    webp: &EncodedWebp,
    stamp: SourceStamp,
    mut published: Option<&mut Vec<storage::PublishedFile>>,
    metrics: Option<&Metrics>,
) -> io::Result<Preview> {
    let data = &webp.bytes;
    let sha256 = &webp.sha256;
    let size = data.len() as u64;
    let identity = &webp.identity;
    for attempt in 0..8 {
        let stem = if attempt == 0 {
            format!("{identity}{}", webp.suffix)
        } else {
            // Replace the optional suffix on collision. Stacking suffixes
            // would make the filename unreadable to older gallery importers.
            format!("{identity}-{}", incident_id())
        };
        let preview = Preview {
            source: stamp.clone(),
            preview: format!("{stem}.webp"),
            size,
            sha256: sha256.clone(),
        };
        let checkpoint = format!("{stem}.json");
        let destination = profile.path.join(&preview.preview);
        if let Some(state) = state {
            match read_json::<Preview>(&state.path.join(&checkpoint)) {
                Ok(None) => {}
                Ok(Some(existing)) if existing == preview => {}
                _ => continue,
            }
        }
        if !matches!(read_verified(&destination, size, sha256), Ok(Some(_))) {
            let name = OsStr::new(&preview.preview);
            let saved = if let Some(files) = published.as_deref_mut() {
                storage::publish_recorded(profile, name, data, metrics).map(|file| files.push(file))
            } else {
                storage::publish_measured(profile, name, data, false, metrics)
            };
            match saved {
                Ok(()) => {}
                Err(error)
                    if storage::write_failure(&error).is_some_and(|(_, inner)| {
                        matches!(inner.raw_os_error(), Some(5 | 32 | 33 | 112))
                    }) =>
                {
                    return Err(storage::for_role("webp", "publish_webp", error));
                }
                Err(error) if collision(&error) || destination.symlink_metadata().is_ok() => {
                    continue;
                }
                Err(error) => return Err(storage::for_role("webp", "publish_webp", error)),
            }
        }
        let Some(state) = state else {
            return Ok(preview);
        };
        match publish_json(state, &checkpoint, &preview) {
            Ok(()) => return Ok(preview),
            Err(error) if collision(&error) => {
                if matches!(read_json::<Preview>(&state.path.join(&checkpoint)), Ok(Some(existing)) if existing == preview)
                {
                    return Ok(preview);
                }
            }
            Err(error) => return Err(storage::for_role("checkpoint", "publish_checkpoint", error)),
        }
    }
    Err(storage::for_role(
        "webp",
        "allocate_preview_name",
        io::ErrorKind::AlreadyExists.into(),
    ))
}

fn verified_preview(profile: &Directory, preview: &Preview, key: &str) -> bool {
    valid_preview_name(&preview.preview, key)
        && matches!(
            read_verified(
                &profile.path.join(&preview.preview),
                preview.size,
                &preview.sha256,
            ),
            Ok(Some(_))
        )
}

fn read_verified(path: &Path, size: u64, sha256: &str) -> io::Result<Option<Vec<u8>>> {
    let Some(file) = storage::optional(storage::read_file(path))? else {
        return Ok(None);
    };
    read_verified_file(&file, size, sha256)
}

fn read_verified_file(file: &File, size: u64, sha256: &str) -> io::Result<Option<Vec<u8>>> {
    if !(12..=MAX_WEBP_BYTES).contains(&size)
        || !is_hex(sha256, 64)
        || file.metadata()?.len() != size
    {
        return Ok(None);
    }
    let mut data = Vec::with_capacity(size as usize);
    file.take(size + 1).read_to_end(&mut data)?;
    Ok(
        (data.len() as u64 == size && digest(&data) == sha256 && check_gallery_webp(&data))
            .then_some(data),
    )
}

fn check_gallery_webp(data: &[u8]) -> bool {
    if !is_webp(data) {
        return false;
    }
    // Reject oversized dimensions before allocating a pixel buffer. A correct
    // checksum confirms file identity, but even a truncated image can have one.
    let Some(header) = webp::BitstreamFeatures::new(data) else {
        return false;
    };
    let range = 1..=u32::from(MAX_EDGE);
    range.contains(&header.width())
        && range.contains(&header.height())
        && !header.has_animation()
        && webp::Decoder::new(data).decode().is_some()
}

fn is_webp(data: &[u8]) -> bool {
    data.len() >= 12 && data.starts_with(b"RIFF") && &data[8..12] == b"WEBP"
}

fn valid_preview_name(name: &str, key: &str) -> bool {
    name.strip_prefix(key)
        .and_then(|name| name.strip_prefix('-'))
        .and_then(|name| name.strip_suffix(".webp"))
        .is_some_and(|name| {
            !name.is_empty()
                && name.len() < 96
                && name.bytes().all(|byte| byte == b'-' || hex(byte))
        })
}

fn hex(byte: u8) -> bool {
    byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte)
}

fn is_hex(value: &str, length: usize) -> bool {
    value.len() == length && value.bytes().all(hex)
}

fn digest(data: &[u8]) -> String {
    format!("{:x}", Sha256::digest(data))
}

fn read_json<T: DeserializeOwned>(path: &Path) -> io::Result<Option<T>> {
    read_json_bytes(path)?
        .map(|bytes| serde_json::from_slice(&bytes).map_err(io::Error::other))
        .transpose()
}

fn read_json_bytes(path: &Path) -> io::Result<Option<Vec<u8>>> {
    let Some(file) = storage::optional(storage::read_file(path))? else {
        return Ok(None);
    };
    read_json_file(&file).map(Some)
}

fn read_json_file(file: &File) -> io::Result<Vec<u8>> {
    let size = file.metadata()?.len();
    if size > MAX_JSON_BYTES {
        return Err(io::Error::other("plik JSON przekracza limit rozmiaru"));
    }
    let mut data = Vec::with_capacity(size as usize);
    file.take(MAX_JSON_BYTES + 1).read_to_end(&mut data)?;
    Ok(data)
}

fn publish_json(parent: &Directory, name: &str, value: &impl Serialize) -> io::Result<()> {
    storage::publish(parent, OsStr::new(name), &json_bytes(value)?)
}

fn json_bytes(value: &impl Serialize) -> io::Result<Vec<u8>> {
    let bytes = serde_json::to_vec(value).map_err(io::Error::other)?;
    if bytes.len() as u64 > MAX_JSON_BYTES {
        return Err(io::Error::other("plik JSON przekracza limit rozmiaru"));
    }
    Ok(bytes)
}

// Only the shared Lightroom TEMP directory rotates. Session reports remain immutable.
fn reserve_temporary_report(dir: &Directory, incoming: u64) -> io::Result<()> {
    let mut entries = Vec::new();
    let mut bytes = incoming;
    for item in fs::read_dir(&dir.path)? {
        let item = item?;
        if entries.len() >= MAX_REPORTS * 2 || incoming > MAX_REPORT_BYTES {
            return Ok(()); // Leave unexpected contents alone. Normal limits still apply.
        }
        let info = item.metadata()?;
        bytes = bytes.saturating_add(info.len());
        entries.push((info.modified()?, item.path(), info.len()));
    }
    let mut count = entries.len();
    entries.sort_unstable();
    let mut owned = Vec::new();
    for (_, path, size) in entries {
        if count < MAX_REPORTS && bytes <= MAX_REPORT_BYTES {
            break;
        }
        let Some(id) = path
            .file_name()
            .and_then(OsStr::to_str)
            .and_then(|n| n.strip_prefix("report-"))
            .and_then(|n| n.strip_suffix(".json"))
        else {
            continue;
        };
        if id.split('-').count() != 3
            || !id.split('-').all(|part| {
                !part.is_empty() && part.len() <= 32 && part.bytes().all(|b| b.is_ascii_hexdigit())
            })
            || size > MAX_REPORT_BYTES
        {
            continue;
        }
        let Ok(file) = storage::open_for_cleanup(&path) else {
            continue;
        };
        if file.metadata()?.len() != size {
            continue;
        }
        let Ok(row) = serde_json::from_reader::<_, serde_json::Value>(&file) else {
            continue;
        };
        if row["schema"] == "kadrproof-report"
            && row["component"] == "engine"
            && row["version"].is_string()
            && row["utc_unix_seconds"].is_u64()
            && row["failed"].is_u64()
            && row["errors"].is_array()
        {
            owned.push(file);
            count -= 1;
            bytes -= size;
        }
    }
    // Don't sacrifice old reports if unknown files alone prevent a new one.
    if count < MAX_REPORTS && bytes <= MAX_REPORT_BYTES {
        for file in owned {
            storage::delete_file(&file)?;
        }
    }
    Ok(())
}

fn write_report(
    output: &Directory,
    summary: &Summary,
    errors: &[Diagnostic],
    policy: ReportPolicy,
) -> Result<PathBuf, Diagnostic> {
    let report_write_error = |error: io::Error| {
        Diagnostic::new(
            "KADR_REPORT_WRITE",
            "report",
            "Nie udało się zapisać raportu. Sprawdź dostęp i wolne miejsce w folderze wyników.",
        )
        .io(&error)
    };
    let report_limit = || {
        Diagnostic::new(
            "KADR_REPORT_LIMIT",
            "report",
            "Wyczerpano limit raportów sesji. Zapisz bieżące podsumowanie i przenieś starsze raporty do archiwum.",
        )
    };
    let directory = Directory::make(&output.path.join(".reports")).map_err(report_write_error)?;
    let name = format!("report-{}.json", incident_id());
    let body = serde_json::json!({
        "schema": "kadrproof-report",
        "version": env!("CARGO_PKG_VERSION"),
        "component": "engine",
        "utc_unix_seconds": now().as_secs(),
        "quality": summary.quality,
        "total": summary.total,
        "generated": summary.generated,
        "skipped": summary.skipped,
        "failed": summary.failed,
        "cancelled": summary.cancelled,
        "errors": errors,
    });
    let payload = serde_json::to_vec_pretty(&body)
        .map_err(io::Error::other)
        .map_err(report_write_error)?;
    let mut bytes = payload.len() as u64;
    if matches!(policy, ReportPolicy::Temporary) {
        reserve_temporary_report(&directory, bytes).map_err(report_write_error)?;
    }
    // The session lock serializes publishers. Budget existing entries conservatively, including
    // incomplete staging files. Their names alone cannot prove that they may be overwritten.
    for (index, entry) in fs::read_dir(&directory.path)
        .map_err(report_write_error)?
        .enumerate()
    {
        if index + 1 >= MAX_REPORTS {
            return Err(report_limit());
        }
        let entry = entry.map_err(report_write_error)?;
        let metadata = fs::symlink_metadata(entry.path()).map_err(report_write_error)?;
        bytes = bytes.saturating_add(metadata.len());
        if bytes > MAX_REPORT_BYTES {
            return Err(report_limit());
        }
    }
    if bytes > MAX_REPORT_BYTES {
        return Err(report_limit());
    }
    storage::publish(&directory, OsStr::new(&name), &payload).map_err(report_write_error)?;
    Ok(directory.path.join(name))
}

fn now() -> std::time::Duration {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
}

fn incident_id() -> String {
    static NEXT: AtomicU64 = AtomicU64::new(0);
    format!(
        "{:x}-{:x}-{:x}",
        now().as_nanos(),
        std::process::id(),
        NEXT.fetch_add(1, Ordering::Relaxed)
    )
}

fn validate_quality(quality: u8) -> Result<(), String> {
    if quality <= 100 {
        Ok(())
    } else {
        Err(Diagnostic::new(
            "KADR_QUALITY_RANGE",
            "settings",
            "Podaj jakość WebP w zakresie od 0 do 100.",
        )
        .display())
    }
}

fn collision(error: &io::Error) -> bool {
    error.kind() == io::ErrorKind::AlreadyExists || matches!(error.raw_os_error(), Some(80 | 183))
}

fn invalid_manifest() -> Diagnostic {
    Diagnostic::new(
        "KADR_MANIFEST_INVALID",
        "session",
        "Nie udało się odczytać ustawień sesji. Sprawdź plik manifestu i dostęp do folderu.",
    )
}

fn source_unavailable(error: &io::Error) -> Diagnostic {
    Diagnostic::new(
        "KADR_SOURCE_UNAVAILABLE",
        "read",
        "Nie udało się odczytać zdjęcia. Sprawdź, czy plik jest lokalnie dostępny, i ponów.",
    )
    .io(error)
}

fn output_problem(error: &io::Error) -> Diagnostic {
    let (code, message) = if error.kind() == io::ErrorKind::Other
        && error.raw_os_error().is_none()
        && storage::write_failure(error).is_none()
    {
        (
            "KADR_OUTPUT_UNSAFE",
            "Miejsce na podglądy jest przekierowaniem albo zawiera obce dane. Sprawdź folder.",
        )
    } else {
        (
            "KADR_OUTPUT_WRITE",
            "Nie udało się zapisać podglądów. Sprawdź uprawnienia, połączenie i wolne miejsce.",
        )
    };
    Diagnostic::new(code, "output", message).io(error)
}

#[cfg(test)]
#[path = "engine_tests.rs"]
mod tests;

#[allow(dead_code)] // The standalone UI and the Lightroom worker share this engine.
#[path = "engine_lightroom.rs"]
mod lightroom_engine;
#[allow(unused_imports)]
pub(crate) use lightroom_engine::preview_folder_name;

pub(crate) fn with_readable_directory<T>(path: &Path, action: impl FnOnce() -> T) -> io::Result<T> {
    let _guards = storage::guard_ancestors(path)?;
    // Attribute access alone doesn't imply permission to list a network folder.
    let _listing = fs::read_dir(path)?;
    Ok(action())
}

#[allow(unused_imports)]
pub use lightroom_engine::{
    AiSource, Annotation, CatalogMark, FolderExportRequest, LightroomRequest, PhotoCounts,
    SourceFolderRequest, folder_export, lightroom_observed, source_folder_export,
};
