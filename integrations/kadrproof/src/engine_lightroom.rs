use super::*;
use std::collections::BTreeSet;

#[path = "engine_lightroom_compact.rs"]
mod compact;
pub use compact::PhotoCounts;

const SELECTION_NAME: &str = "lightroom-selection.json";
const SELECTION_SCHEMA: &str = "lightroom-preview-generator-selection";
const OWNER_NAME: &str = ".lightroom-source.json";
const OWNER_SCHEMA: &str = "lightroom-preview-generator-source";
const VERSION: u8 = 1;

#[derive(Clone, Copy, Eq, PartialEq)]
enum Mode {
    Generate,
    Ratings,
    Replace,
    Export,
}

#[derive(Deserialize, Serialize)]
struct Owner {
    schema: String,
    version: u8,
    source_sha256: String,
}

#[derive(Deserialize, Eq, PartialEq, Serialize)]
#[serde(deny_unknown_fields)]
struct Selection {
    schema: String,
    version: u8,
    manifest: String,
    manifest_sha256: String,
    files: BTreeMap<String, Annotation>,
}

#[derive(Clone, Deserialize, Eq, PartialEq, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Annotation {
    pub selected: bool,
    #[serde(deserialize_with = "Deserialize::deserialize")]
    pub rating: Option<u8>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub flag: Option<i8>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ai: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub rendered_name: Option<String>,
}

#[derive(Clone, Copy, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum AiSource {
    PartialImport,
    CatalogImport,
    Flags,
    Preserved,
}

struct SelectionSnapshot {
    selection: Selection,
    manifest: Manifest,
    ai_source: Option<AiSource>,
}

struct FolderSelection<'a> {
    annotations: &'a BTreeMap<String, Annotation>,
    rendered: BTreeMap<String, SourceStamp>,
    destination: &'a Path,
}

pub struct FolderExportRequest<'a> {
    pub folder: &'a Path,
    pub destination: &'a Path,
    pub quality: u8,
    pub photos: BTreeMap<String, Annotation>,
    pub ai_source: Option<AiSource>,
}

pub fn folder_export(
    request: FolderExportRequest<'_>,
    cancel: &AtomicBool,
    metrics: &Metrics,
    mut emit: impl FnMut(Progress),
) -> Result<Summary, String> {
    let FolderExportRequest {
        folder,
        destination,
        quality,
        mut photos,
        ai_source,
    } = request;
    validate_export_quality(quality)?;
    let (source, _source_guards) = source_folder(folder)?;
    let (parent, _destination_guards) = source_folder(destination)?;
    let canonical = canonical_path(&source)?;
    let source_comparison = path_comparison(&canonical);
    let parent_comparison = path_comparison(&canonical_path(&parent)?);
    if source_comparison == parent_comparison
        || managed_folder(&source_comparison)
        || managed_folder(&parent_comparison)
    {
        return Err(overlapping_output());
    }
    let sources = metrics.measure("inspect_sources", || discover(&source, cancel))?;
    let mut summary = Summary {
        review: None,
        counts: None,
        total: sources.len(),
        generated: 0,
        skipped: 0,
        failed: 0,
        quality,
        cancelled: cancel.load(Ordering::Relaxed),
        output_dir: parent.join(OUTPUT_DIRECTORY),
        available_output: None,
        errors: Vec::new(),
        failed_files: Vec::new(),
        report_path: None,
    };
    let mut rendered = BTreeMap::new();
    let mut folded = BTreeSet::new();
    if summary.cancelled {
        return Ok(summary);
    }
    let names = source_names(&sources)?;
    if !names.iter().copied().eq(photos.keys().map(String::as_str)) {
        return Err(unmatched_names());
    }
    for (name, annotation) in &mut photos {
        if cancel.load(Ordering::Relaxed) {
            summary.cancelled = true;
            return Ok(summary);
        }
        if !valid_source_name(name) || !valid_annotation(annotation) {
            return Err(unmatched_names());
        }
        if annotation.selected {
            let leaf = annotation.rendered_name.get_or_insert_with(|| name.clone());
            if !valid_source_name(leaf) || !folded.insert(leaf.to_lowercase()) {
                return Err(unmatched_names());
            }
            let stamp =
                metrics.measure("inspect_rendered", || exported_stamp(&parent.join(&leaf)))?;
            rendered.insert(leaf.clone(), stamp);
        }
    }
    if rendered.is_empty() {
        return Err(no_selection());
    }
    let source_stamps = metrics.measure("inspect_sources", || {
        names
            .iter()
            .map(|&name| exported_stamp(&source.join(name)).map(|stamp| (name, stamp)))
            .collect::<Result<BTreeMap<_, _>, _>>()
    })?;
    let scope = FolderSelection {
        annotations: &photos,
        rendered,
        destination: &parent,
    };
    let batch = compact::Batch {
        source: &source,
        canonical: &canonical,
        sources: &sources,
        names: &names,
        exported: Some(&source_stamps),
        source_guard: None,
        ratings: &BTreeMap::new(),
        folder_selection: Some(&scope),
        source_annotations: None,
        ai_source,
        mode: Mode::Export,
        cancel,
        metrics,
    };
    batch.open_or_create(&parent, summary, &mut emit)
}

pub struct SourceFolderRequest<'a> {
    pub source_guard: Option<&'a str>,
    pub folder: &'a Path,
    pub preview_directory: Option<&'a str>,
    pub quality: u8,
    pub full_snapshot: bool,
    pub photos: BTreeMap<String, Annotation>,
    pub ai_source: Option<AiSource>,
}

pub fn source_folder_export(
    request: SourceFolderRequest<'_>,
    cancel: &AtomicBool,
    metrics: &Metrics,
    mut emit: impl FnMut(Progress),
) -> Result<Summary, String> {
    let SourceFolderRequest {
        source_guard,
        folder,
        preview_directory,
        quality,
        full_snapshot,
        photos,
        ai_source,
    } = request;
    validate_export_quality(quality)?;
    let preview_directory = preview_directory.unwrap_or(OUTPUT_DIRECTORY);
    if !valid_source_output_name(preview_directory) {
        return Err(lr_error(
            "LR_OUTPUT_NAME",
            "Użyj .previews-local albo .previews-local- z przyrostkiem do 32 znaków.",
        ));
    }
    let (source, _source_guards) = source_folder(folder)?;
    let canonical = canonical_path(&source)?;
    if managed_folder(&path_comparison(&canonical)) {
        return Err(overlapping_output());
    }
    let sources = metrics.measure("inspect_sources", || discover(&source, cancel))?;
    let summary = Summary {
        review: None,
        counts: None,
        total: sources.len(),
        generated: 0,
        skipped: 0,
        failed: 0,
        quality,
        cancelled: cancel.load(Ordering::Relaxed),
        output_dir: source.join(preview_directory),
        available_output: None,
        errors: Vec::new(),
        failed_files: Vec::new(),
        report_path: None,
    };
    if summary.cancelled {
        return Ok(summary);
    }

    let names = source_names(&sources)?;
    if (full_snapshot && photos.len() != names.len())
        || photos.iter().any(|(name, annotation)| {
            !names.contains(name.as_str())
                || !valid_source_name(name)
                || !valid_annotation(annotation)
                || annotation.rendered_name.is_some()
        })
    {
        return Err(unmatched_names());
    }
    let batch = compact::Batch {
        source: &source,
        canonical: &canonical,
        sources: &sources,
        names: &names,
        exported: None,
        source_guard,
        ratings: &BTreeMap::new(),
        folder_selection: None,
        source_annotations: Some(&photos),
        ai_source,
        mode: Mode::Generate,
        cancel,
        metrics,
    };
    batch.open_or_create(&source, summary, &mut emit)
}

fn validate_export_quality(quality: u8) -> Result<(), String> {
    if !(1..=100).contains(&quality) {
        return Err(lr_error(
            "KADR_QUALITY_RANGE",
            "Podaj jakość WebP w zakresie od 1 do 100.",
        ));
    }
    Ok(())
}

#[cfg(test)]
fn lightroom(
    folder: &Path,
    destination: Option<&Path>,
    quality: u8,
    ratings: &BTreeMap<String, (u8, bool)>,
    mode: &str,
    cancel: &AtomicBool,
    emit: impl FnMut(Progress),
) -> Result<Summary, String> {
    lightroom_observed(
        LightroomRequest {
            source_guard: None,
            folder,
            destination,
            quality,
            ratings: &ratings
                .iter()
                .map(|(name, &(rating, selected))| {
                    (
                        name.clone(),
                        CatalogMark {
                            rating,
                            selected,
                            flag: None,
                        },
                    )
                })
                .collect(),
            mode,
        },
        cancel,
        &Metrics::default(),
        emit,
    )
}

pub struct CatalogMark {
    pub rating: u8,
    pub selected: bool,
    pub flag: Option<i8>,
}

pub struct LightroomRequest<'a> {
    pub source_guard: Option<&'a str>,
    pub folder: &'a Path,
    pub destination: Option<&'a Path>,
    pub quality: u8,
    pub ratings: &'a BTreeMap<String, CatalogMark>,
    pub mode: &'a str,
}

pub fn lightroom_observed(
    request: LightroomRequest<'_>,
    cancel: &AtomicBool,
    metrics: &Metrics,
    mut emit: impl FnMut(Progress),
) -> Result<Summary, String> {
    let LightroomRequest {
        source_guard,
        folder,
        destination,
        quality,
        ratings,
        mode,
    } = request;
    let mode = match mode {
        "generate" => Mode::Generate,
        "ratings" => Mode::Ratings,
        "replace" => Mode::Replace,
        "export" => Mode::Export,
        _ => {
            return Err(lr_error(
                "LR_SELECTION_MODE",
                "Wybierz prawidłową operację w Lightroomie.",
            ));
        }
    };
    if mode == Mode::Export {
        validate_export_quality(quality)?;
    } else {
        validate_quality(quality)?;
    }
    if mode == Mode::Export && destination.is_some() {
        return Err(overlapping_output());
    }
    let (source, _source_guards) =
        metrics.measure("open_source_folder", || source_folder(folder))?;
    let canonical_source = canonical_path(&source)?;
    let source_comparison = path_comparison(&canonical_source);
    if managed_folder(&source_comparison) {
        return Err(overlapping_output());
    }
    let destination_guard = destination.map(source_folder).transpose()?;
    let parent = destination_guard
        .as_ref()
        .map_or(source.as_path(), |(path, _)| path);
    let canonical_parent = if destination.is_some() {
        canonical_path(parent)?
    } else {
        canonical_source.clone()
    };
    let separate = canonical_source != canonical_parent;
    let parent_comparison = path_comparison(&canonical_parent);
    if separate
        && (managed_folder(&parent_comparison)
            || parent_comparison.starts_with(&source_comparison)
            || source_comparison.starts_with(parent_comparison.join(OUTPUT_DIRECTORY))
            || source_comparison.starts_with(parent_comparison.join(COMPAT_LOCAL_DIRECTORY)))
    {
        return Err(overlapping_output());
    }

    let exported = (mode == Mode::Export)
        .then(|| {
            metrics.measure("inspect_sources", || {
                export_stamps(&source, ratings, cancel)
            })
        })
        .transpose()?;
    let sources = match &exported {
        Some(stamps) => stamps.keys().map(|name| source.join(name)).collect(),
        None => metrics.measure("inspect_sources", || discover(&source, cancel))?,
    };
    let mut summary = Summary {
        review: None,
        counts: None,
        total: sources.len(),
        generated: 0,
        skipped: 0,
        failed: 0,
        quality,
        cancelled: cancel.load(Ordering::Relaxed),
        output_dir: parent.join(OUTPUT_DIRECTORY),
        available_output: None,
        errors: Vec::new(),
        failed_files: Vec::new(),
        report_path: None,
    };
    if summary.cancelled {
        emit(summary.progress(None));
        return Ok(summary);
    }
    let names = source_names(&sources)?;
    check_ratings(ratings, &names)?;
    let batch = compact::Batch {
        source: &source,
        canonical: &canonical_source,
        sources: &sources,
        names: &names,
        exported: exported.as_ref(),
        source_guard,
        ratings,
        folder_selection: None,
        source_annotations: None,
        ai_source: None,
        mode,
        cancel,
        metrics,
    };

    let compact_output = Directory::open_optional(&summary.output_dir)
        .map_err(|error| output_problem(&error).display())?;
    if let Some(output) = &compact_output
        && compact::is_compact(output)?
    {
        return batch.update(output, summary, &mut emit);
    }
    if source_guard.is_some_and(|value| value != "check") {
        // An approval for a compact set cannot authorize a different or legacy set.
        return Err(lr_error(
            "LR_SOURCE_REVIEW_STALE",
            "Nie znaleziono zatwierdzonego zestawu.",
        ));
    }

    let existing = if mode == Mode::Export {
        compact_output
    } else if separate {
        match Directory::open_optional(&summary.output_dir)
            .map_err(|error| output_problem(&error).display())?
        {
            Some(found) => Some(found),
            None => Directory::open_optional(&parent.join(COMPAT_LOCAL_DIRECTORY))
                .map_err(|error| output_problem(&error).display())?,
        }
    } else {
        existing_session(&source)?.map(|(output, _)| output)
    };
    let output = match existing {
        Some(output) => output,
        None if mode == Mode::Ratings => return Err(no_selection()),
        None => {
            if !separate && mode != Mode::Export {
                summary.quality = load_legacy_quality(&source)?.unwrap_or(quality);
            }
            let parent =
                Directory::open(parent).map_err(|error| output_problem(&error).display())?;
            return batch.create(&parent, summary, &mut emit);
        }
    };
    if mode == Mode::Ratings && load_session(&output)?.is_none() {
        return Err(no_selection());
    }
    if output
        .path
        .join(LOCK_FILENAME)
        .symlink_metadata()
        .is_err_and(|error| error.kind() == io::ErrorKind::NotFound)
    {
        ensure_pristine(&output)?;
    }
    let _lock = session_lock(&output)?;
    let owner = read_owner(&output)?;
    let session = load_session(&output)?;
    if let Some(owner) = &owner {
        check_owner(&source, &canonical_source, owner)?;
    } else if separate || session.is_none() {
        ensure_pristine(&output)?;
    }

    let previous = read_selection(&output)?;
    let (sequence, active) = active_manifest(&output)?;
    if let Some(exported) = &exported {
        let same_set = match (&active, &previous) {
            (None, None) => {
                sequence == 0
                    && session
                        .as_ref()
                        .is_none_or(|session| session.initial_quality == quality)
            }
            (Some((active_sequence, manifest)), Some(previous)) => {
                *active_sequence == sequence
                    && previous.selection.manifest == manifest_name(sequence)
                    && previous.manifest == *manifest
                    && manifest.quality == quality
                    && exported.len() == manifest.files.len()
                    && manifest
                        .files
                        .iter()
                        .all(|(name, preview)| exported.get(name.as_str()) == Some(&preview.source))
                    && previous
                        .selection
                        .files
                        .values()
                        .all(|entry| entry.selected)
            }
            _ => false,
        };
        if !same_set {
            return Err(export_conflict());
        }
    }
    let current = active.as_ref().map(|(_, manifest)| manifest);
    if mode != Mode::Export {
        summary.quality = current
            .map(|manifest| manifest.quality)
            .or_else(|| session.as_ref().map(|session| session.initial_quality))
            .unwrap_or(quality);
    }
    summary.output_dir = images_path(&output.path);

    if mode == Mode::Ratings || (mode == Mode::Export && active.is_some()) {
        let previous = previous.as_ref().ok_or_else(no_selection)?;
        let notes = &previous.selection;
        let Some((active_sequence, manifest)) = active.as_ref() else {
            return Err(stale_output());
        };
        if *active_sequence != sequence || notes.manifest != manifest_name(sequence) {
            return Err(stale_output());
        }
        let images = Directory::open(&summary.output_dir)
            .map_err(|error| output_problem(&error).display())?;
        emit(summary.progress(None));
        let verified = metrics.measure("verify_set", || {
            verify_set(
                &source,
                &names,
                &images,
                manifest,
                exported.as_ref(),
                cancel,
                metrics,
            )
        })?;
        summary.cancelled = !verified;
        if verified {
            let (hash, on_disk) =
                load_manifest(&output, &notes.manifest).map_err(|_| stale_output())?;
            if hash != notes.manifest_sha256 || &on_disk != manifest {
                return Err(stale_output());
            }
            if cancel.load(Ordering::Relaxed) {
                summary.cancelled = true;
                emit(summary.progress(None));
                return Ok(summary);
            }
            let next = updated_selection(
                notes.manifest.clone(),
                notes.manifest_sha256.clone(),
                &manifest.files,
                ratings,
                Some(previous),
                mode,
            );
            if cancel.load(Ordering::Relaxed) {
                summary.cancelled = true;
                return Ok(summary);
            }
            metrics
                .measure("write_manifest", || {
                    publish_selection(&output, &next, Some(notes))
                })
                .map_err(|error| selection_problem(metrics, "publish_selection", &error))?;
            if mode == Mode::Export {
                check_published_selection(&output, &next)?;
            }
            summary.skipped = summary.total;
            summary.counts = Some(PhotoCounts::from_annotations(&next.files));
            summary.available_output = Some((summary.quality, images.path.clone()));
        }
        emit(summary.progress(None));
        return Ok(summary);
    }

    if owner.is_none() {
        let identity = Owner {
            schema: OWNER_SCHEMA.into(),
            version: VERSION,
            source_sha256: source_key(&source, &canonical_source)?,
        };
        publish_json(&output, OWNER_NAME, &identity).map_err(|error| {
            let diagnostic = output_problem(&error).io_at("owner", "publish_owner");
            metrics.terminal_failure(&diagnostic);
            diagnostic.display()
        })?;
    }
    if session.is_none() {
        let initial_quality = if separate || mode == Mode::Export {
            quality
        } else {
            load_legacy_quality(&source)?.unwrap_or(quality)
        };
        let session = Session {
            schema: SESSION_SCHEMA.into(),
            version: SESSION_VERSION,
            initial_quality,
        };
        publish_json(&output, SESSION_FILENAME, &session).map_err(|error| {
            let diagnostic = output_problem(&error).io_at("session", "publish_session");
            metrics.terminal_failure(&diagnostic);
            diagnostic.display()
        })?;
        summary.quality = initial_quality;
    }
    let _ = output.ensure_hidden();
    let image_directory;
    let images = if summary.output_dir == output.path {
        &output
    } else {
        image_directory = Directory::make(&summary.output_dir)
            .map_err(|error| output_problem(&error).display())?;
        &image_directory
    };

    let (files, failures) = collect_previews(
        &sources,
        images,
        PreviewCache::Checkpoints,
        &mut summary,
        cancel,
        Some(metrics),
        &mut |progress| {
            if mode != Mode::Export || progress.processed < progress.total {
                emit(progress);
            }
        },
    )?;
    if summary.cancelled {
        return Ok(summary);
    }
    if !failures.is_empty() {
        if let Some(current) = current.filter(|manifest| {
            !manifest.files.is_empty()
                && manifest
                    .files
                    .values()
                    .all(|preview| verified_manifest_preview(images, preview))
        }) {
            summary.available_output = Some((current.quality, images.path.clone()));
        }
        record_failures(&output, &mut summary, &failures, ReportPolicy::Session);
        return Ok(summary);
    }

    let manifest = Manifest {
        schema: MANIFEST_SCHEMA.into(),
        version: MANIFEST_VERSION,
        source_format_version: 1,
        max_edge: MAX_EDGE,
        quality: summary.quality,
        files,
    };
    summary.cancelled = !metrics.measure("verify_set", || {
        verify_set(
            &source,
            &names,
            images,
            &manifest,
            exported.as_ref(),
            cancel,
            metrics,
        )
    })?;
    summary.cancelled |= cancel.load(Ordering::Relaxed);
    if !summary.cancelled {
        let session = SelectionSession {
            output: &output,
            active: active.as_ref(),
            sequence,
            previous: previous.as_ref(),
        };
        let selection = metrics.measure("write_manifest", || {
            commit_selection(session, &manifest, ratings, mode, metrics)
        })?;
        if mode == Mode::Export {
            check_published_selection(&output, &selection)?;
        }
        summary.counts = Some(PhotoCounts::from_annotations(&selection.files));
        summary.available_output = Some((summary.quality, images.path.clone()));
        if mode == Mode::Export {
            emit(summary.progress(None));
        }
    }
    Ok(summary)
}

fn canonical_path(path: &Path) -> Result<PathBuf, String> {
    fs::canonicalize(path).map_err(|error| output_problem(&error).display())
}

fn path_comparison(path: &Path) -> PathBuf {
    PathBuf::from(path.to_string_lossy().to_lowercase())
}

fn valid_source_output_name(name: &str) -> bool {
    let is_ascii_lower_alphanumeric = |byte: u8| byte.is_ascii_digit() || byte.is_ascii_lowercase();
    name == OUTPUT_DIRECTORY
        || name
            .strip_prefix(OUTPUT_DIRECTORY)
            .and_then(|suffix| suffix.strip_prefix('-'))
            .is_some_and(|suffix| {
                suffix.len() <= 32
                    && suffix
                        .bytes()
                        .next()
                        .is_some_and(is_ascii_lower_alphanumeric)
                    && suffix.bytes().all(|byte| {
                        is_ascii_lower_alphanumeric(byte) || matches!(byte, b'-' | b'_')
                    })
            })
}

pub(crate) fn preview_folder_name(name: &str) -> bool {
    [
        OUTPUT_DIRECTORY,
        COMPAT_LOCAL_DIRECTORY,
        PREVIOUS_OUTPUT_DIRECTORY,
        LEGACY_DIRECTORY,
    ]
    .iter()
    .any(|entry| name.eq_ignore_ascii_case(entry))
        || valid_source_output_name(name)
}

fn managed_folder(path: &Path) -> bool {
    path.components().any(|component| {
        component
            .as_os_str()
            .to_str()
            .is_some_and(preview_folder_name)
    })
}

fn source_names(sources: &[PathBuf]) -> Result<BTreeSet<&str>, String> {
    if sources.is_empty() {
        return Err(lr_error(
            "LR_SOURCE_EMPTY",
            "Wybierz folder zawierający obsługiwane oryginały JPEG lub RAW.",
        ));
    }
    let mut names = BTreeSet::new();
    let mut folded = BTreeSet::new();
    for path in sources {
        let name = path
            .file_name()
            .and_then(OsStr::to_str)
            .ok_or_else(unmatched_names)?;
        if !names.insert(name) || !folded.insert(name.to_lowercase()) {
            return Err(unmatched_names());
        }
    }
    Ok(names)
}

fn export_stamps<'a>(
    source: &Path,
    ratings: &'a BTreeMap<String, CatalogMark>,
    cancel: &AtomicBool,
) -> Result<BTreeMap<&'a str, SourceStamp>, String> {
    let mut stamps = BTreeMap::new();
    for (name, mark) in ratings {
        if cancel.load(Ordering::Relaxed) {
            break;
        }
        if !mark.selected || !valid_source_name(name) {
            return Err(unmatched_names());
        }
        stamps.insert(name.as_str(), exported_stamp(&source.join(name))?);
    }
    Ok(stamps)
}

fn valid_source_name(name: &str) -> bool {
    Path::new(name).file_name() == Some(OsStr::new(name))
        && !name.contains([':', '*', '?', '"', '<', '>', '|'])
        && !name.contains(char::is_control)
        && supported_source(Path::new(name))
}

fn valid_annotation(annotation: &Annotation) -> bool {
    annotation.rating.is_none_or(|rating| rating <= 5)
        && annotation.flag.is_none_or(|flag| (-1..=1).contains(&flag))
        && (annotation.selected || annotation.rendered_name.is_none())
}

fn exported_stamp(path: &Path) -> Result<SourceStamp, String> {
    let unavailable = |error: io::Error| {
        Diagnostic::new(
            "LR_EXPORT_FILE_UNAVAILABLE",
            "export",
            "Nie można potwierdzić pliku z eksportu. Sprawdź jego nazwę i dostępność na dysku.",
        )
        .io(&error)
        .display()
    };
    let stamp = storage::source_attributes(path).map_err(unavailable)?;
    let actual = fs::canonicalize(path).map_err(unavailable)?;
    // Windows accepts case-insensitive spelling and may accept a short-name alias.
    if actual.file_name() != path.file_name() {
        return Err(unavailable(io::Error::other("inna nazwa pliku na dysku")));
    }
    Ok(stamp)
}

fn check_ratings(
    ratings: &BTreeMap<String, CatalogMark>,
    names: &BTreeSet<&str>,
) -> Result<(), String> {
    if !ratings.values().any(|mark| mark.selected) {
        return Err(lr_error(
            "LR_SELECTION_EMPTY",
            "Zaznacz co najmniej jedno zdjęcie w Lightroomie.",
        ));
    }
    if ratings.values().any(|mark| mark.rating > 5) {
        return Err(lr_error(
            "LR_SELECTION_RATING",
            "Lightroom zwrócił ocenę spoza zakresu 0–5. Odczytaj zaznaczenie ponownie.",
        ));
    }
    if ratings
        .values()
        .any(|mark| mark.flag.is_some_and(|flag| !(-1..=1).contains(&flag)))
    {
        return Err(lr_error(
            "LR_JOB_SELECTION",
            "Nieprawidłowa flaga Lightrooma. Odczytaj zaznaczenie ponownie.",
        ));
    }
    if ratings.keys().any(|name| !names.contains(name.as_str())) {
        return Err(unmatched_names());
    }
    Ok(())
}

fn source_key(source: &Path, canonical: &Path) -> Result<String, String> {
    let identity = Directory::open(source)
        .and_then(|directory| directory.identity())
        .map_err(|error| output_problem(&error).display())?;
    let key = json_bytes(&(canonical.to_string_lossy(), identity))
        .map_err(|error| output_problem(&error).display())?;
    Ok(digest(&key))
}

fn read_owner(output: &Directory) -> Result<Option<Owner>, String> {
    let owner = read_json::<Owner>(&output.path.join(OWNER_NAME)).map_err(|_| foreign_output())?;
    if owner.as_ref().is_some_and(|owner| {
        (owner.schema != OWNER_SCHEMA && owner.schema != "hayfoto-lightroom-source")
            || owner.version != VERSION
            || !is_hex(&owner.source_sha256, 64)
    }) {
        return Err(foreign_output());
    }
    Ok(owner)
}

fn check_owner(source: &Path, canonical: &Path, owner: &Owner) -> Result<(), String> {
    if owner.source_sha256 != source_key(source, canonical)? {
        return Err(foreign_output());
    }
    Ok(())
}

pub(super) fn validate_standalone_source(source: &Path, output: &Directory) -> Result<(), String> {
    if let Some(owner) = read_owner(output)? {
        check_owner(source, &canonical_path(source)?, &owner)?;
    }
    Ok(())
}

fn ensure_pristine(output: &Directory) -> Result<(), String> {
    let entries = fs::read_dir(&output.path).map_err(|error| output_problem(&error).display())?;
    for entry in entries {
        let name = entry
            .map_err(|error| output_problem(&error).display())?
            .file_name();
        let label = name.to_string_lossy();
        let staging = label
            .strip_prefix(".kadrproof-")
            .and_then(|label| label.strip_suffix(".part"));
        if label != LOCK_FILENAME
            && !staging.is_some_and(|id| {
                let parts: Vec<_> = id.split('-').collect();
                parts.len() == 3
                    && parts
                        .iter()
                        .all(|part| !part.is_empty() && part.bytes().all(hex))
            })
        {
            return Err(foreign_output());
        }
    }
    Ok(())
}

fn manifest_name(sequence: u64) -> String {
    format!("manifest-{sequence:020}.json")
}

fn read_selection(output: &Directory) -> Result<Option<SelectionSnapshot>, String> {
    let selection = read_json::<Selection>(&output.path.join(SELECTION_NAME))
        .map_err(|error| selection_read_error(&error))?;
    let Some(selection) = selection else {
        return Ok(None);
    };
    let sequence = selection
        .manifest
        .strip_prefix("manifest-")
        .and_then(|name| name.strip_suffix(".json"))
        .filter(|value| value.len() == 20 && value.bytes().all(|byte| byte.is_ascii_digit()))
        .and_then(|digits| digits.parse::<u64>().ok());
    if (selection.schema != SELECTION_SCHEMA && selection.schema != "hayfoto-lightroom-selection")
        || selection.version != VERSION
        || sequence.is_none()
    {
        return Err(damaged_selection());
    }
    let (hash, manifest) =
        load_manifest(output, &selection.manifest).map_err(|error| selection_read_error(&error))?;
    if selection.manifest_sha256 != hash
        || selection.files.is_empty()
        || !selection.files.keys().eq(manifest.files.keys())
        || selection
            .files
            .values()
            .any(|entry| entry.rating.is_some_and(|rating| rating > 5))
    {
        return Err(damaged_selection());
    }
    Ok(Some(SelectionSnapshot {
        selection,
        manifest,
        ai_source: None,
    }))
}

fn load_manifest(output: &Directory, name: &str) -> io::Result<(String, Manifest)> {
    let bytes = read_json_bytes(&output.path.join(name))?.ok_or(io::ErrorKind::NotFound)?;
    let manifest: Manifest = serde_json::from_slice(&bytes).map_err(io::Error::other)?;
    if manifest.schema != MANIFEST_SCHEMA
        || manifest.version != MANIFEST_VERSION
        || manifest.max_edge != MAX_EDGE
        || manifest.source_format_version != 1
        || manifest.quality > 100
    {
        return Err(io::ErrorKind::InvalidData.into());
    }
    let hash = digest(&bytes);
    Ok((hash, manifest))
}

// Keep the first error in manifest order. No writes or publication in these workers.
fn check_files(
    jobs: usize,
    width: usize,
    cancel: &AtomicBool,
    check: impl Fn(usize) -> Result<(), String> + Sync,
) -> Result<bool, String> {
    if cancel.load(Ordering::Relaxed) {
        return Ok(false);
    }
    let mut outcome = Ok(());
    ordered_workers(jobs, width, cancel, check, |_, result| {
        outcome = result;
        outcome.is_err()
    })
    .map_err(|error| error.display())?;
    outcome?;
    Ok(!cancel.load(Ordering::Relaxed))
}

fn verify_set(
    source: &Path,
    names: &BTreeSet<&str>,
    images: &Directory,
    manifest: &Manifest,
    exported: Option<&BTreeMap<&str, SourceStamp>>,
    cancel: &AtomicBool,
    metrics: &Metrics,
) -> Result<bool, String> {
    let width = verification_width(manifest.files.len());
    metrics.verify_workers(width);
    if !metrics.measure("verify_sources", || {
        verify_sources(source, names, manifest, exported, cancel, width)
    })? {
        return Ok(false);
    }
    metrics.measure("verify_webp", || {
        let previews: Vec<_> = manifest.files.values().collect();
        let mut paths = BTreeSet::new();
        for preview in &previews {
            if cancel.load(Ordering::Relaxed) {
                return Ok(false);
            }
            if !paths.insert(&preview.preview) {
                return Err(unverified_output());
            }
        }
        check_files(previews.len(), width, cancel, |i| {
            verified_manifest_preview(images, previews[i])
                .then_some(())
                .ok_or_else(unverified_output)
        })
    })
}

fn verify_sources(
    source: &Path,
    names: &BTreeSet<&str>,
    manifest: &Manifest,
    exported: Option<&BTreeMap<&str, SourceStamp>>,
    cancel: &AtomicBool,
    width: usize,
) -> Result<bool, String> {
    if cancel.load(Ordering::Relaxed) {
        return Ok(false);
    }
    if manifest.source_format_version != 1
        || !names
            .iter()
            .copied()
            .eq(manifest.files.keys().map(String::as_str))
    {
        return Err(stale_output());
    }
    if exported.is_none() {
        let current = discover(source, cancel)?;
        if cancel.load(Ordering::Relaxed) {
            return Ok(false);
        }
        if names != &source_names(&current)? {
            return Err(stale_output());
        }
    }
    let entries: Vec<_> = manifest.files.iter().collect();
    check_files(entries.len(), width, cancel, |i| {
        let (name, preview) = entries[i];
        // Request attribute access only. Refreshing ratings never opens a RAW for data access.
        let path = source.join(name);
        let stamp = if let Some(exported) = exported {
            let stamp = exported_stamp(&path)?;
            if exported.get(name.as_str()) != Some(&stamp) {
                return Err(stale_output());
            }
            stamp
        } else {
            storage::source_attributes(&path)
                .map_err(|error| source_unavailable(&error).display())?
        };
        if stamp != preview.source {
            return Err(stale_output());
        }
        Ok(())
    })
}

fn unverified_output() -> String {
    lr_error(
        "LR_OUTPUT_UNVERIFIED",
        "Nie można potwierdzić podglądów WebP. Ponownie wygeneruj komplet podglądów.",
    )
}

fn updated_selection(
    manifest: String,
    manifest_sha256: String,
    files: &BTreeMap<String, Preview>,
    ratings: &BTreeMap<String, CatalogMark>,
    previous: Option<&SelectionSnapshot>,
    mode: Mode,
) -> Selection {
    let files = files
        .iter()
        .map(|(name, preview)| {
            let existing = previous
                .filter(|previous| {
                    previous
                        .manifest
                        .files
                        .get(name)
                        .is_some_and(|previous_preview| previous_preview.source == preview.source)
                })
                .and_then(|previous| previous.selection.files.get(name));
            let mark = ratings.get(name);
            let annotation = Annotation {
                selected: if previous.is_none() || matches!(mode, Mode::Replace | Mode::Export) {
                    mark.is_some_and(|m| m.selected)
                } else {
                    existing.is_some_and(|annotation| annotation.selected)
                },
                rating: mark
                    .map(|m| m.rating)
                    .or_else(|| existing.and_then(|annotation| annotation.rating)),
                flag: mark
                    .and_then(|m| m.flag)
                    .or_else(|| existing.and_then(|annotation| annotation.flag)),
                ai: existing.and_then(|annotation| annotation.ai),
                rendered_name: None,
            };
            (name.clone(), annotation)
        })
        .collect();
    Selection {
        schema: SELECTION_SCHEMA.into(),
        version: VERSION,
        manifest,
        manifest_sha256,
        files,
    }
}

struct SelectionSession<'a> {
    output: &'a Directory,
    active: Option<&'a (u64, Manifest)>,
    sequence: u64,
    previous: Option<&'a SelectionSnapshot>,
}

fn commit_selection(
    session: SelectionSession<'_>,
    manifest: &Manifest,
    ratings: &BTreeMap<String, CatalogMark>,
    mode: Mode,
    metrics: &Metrics,
) -> Result<Selection, String> {
    let previous_notes = session.previous.map(|previous| &previous.selection);
    if let Some((sequence, _)) = session
        .active
        .filter(|(sequence, active)| *sequence == session.sequence && active == manifest)
    {
        let name = manifest_name(*sequence);
        let (hash, from_disk) = load_manifest(session.output, &name).map_err(|_| stale_output())?;
        if from_disk != *manifest {
            return Err(stale_output());
        }
        let data = updated_selection(name, hash, &manifest.files, ratings, session.previous, mode);
        return publish_selection(session.output, &data, previous_notes)
            .map(|()| data)
            .map_err(|error| selection_problem(metrics, "publish_selection", &error));
    }
    let sequence = session.sequence.checked_add(1).ok_or_else(stale_output)?;
    let name = manifest_name(sequence);
    let bytes = json_bytes(manifest)
        .map_err(|error| selection_problem(metrics, "serialize_index", &error))?;
    let data = updated_selection(
        name.clone(),
        digest(&bytes),
        &manifest.files,
        ratings,
        session.previous,
        mode,
    );
    let mut writing_selection = false;
    storage::publish_with(session.output, OsStr::new(&name), &bytes, false, || {
        writing_selection = true;
        publish_selection(session.output, &data, previous_notes)
    })
    .map(|()| data)
    .map_err(|error| {
        if writing_selection {
            selection_problem(metrics, "publish_selection", &error)
        } else {
            let diagnostic = output_problem(&error).io_at("index", "publish_manifest");
            metrics.terminal_failure(&diagnostic);
            diagnostic.display()
        }
    })
}

fn check_published_selection(output: &Directory, expected: &Selection) -> Result<(), String> {
    let published = read_selection(output)?.ok_or_else(stale_output)?;
    if published.selection != *expected {
        return Err(stale_output());
    }
    Ok(())
}

fn publish_selection(
    output: &Directory,
    selection: &Selection,
    previous: Option<&Selection>,
) -> io::Result<()> {
    let stored = read_json::<Selection>(&output.path.join(SELECTION_NAME))
        .map_err(|error| storage::for_role("index", "read_index_before_publish", error))?;
    if stored.as_ref() != previous {
        return Err(storage::for_role(
            "index",
            "index_changed",
            io::ErrorKind::InvalidData.into(),
        ));
    }
    if Some(selection) == previous {
        return Ok(());
    }
    storage::publish_with(
        output,
        OsStr::new(SELECTION_NAME),
        &json_bytes(selection)
            .map_err(|error| storage::for_role("index", "serialize_index", error))?,
        previous.is_some(),
        || Ok(()),
    )
}

fn lr_error(code: &'static str, message: &'static str) -> String {
    Diagnostic::new(code, "lightroom", message).display()
}

fn export_conflict() -> String {
    lr_error(
        "LR_EXPORT_SET_CONFLICT",
        "Folder zawiera zestaw z innymi zdjęciami, jakością lub zaznaczeniem. Wybierz inny folder w oknie eksportu Lightrooma.",
    )
}

fn no_selection() -> String {
    lr_error(
        "LR_SELECTION_MISSING",
        "Brakuje zapisanej selekcji. Najpierw wygeneruj komplet podglądów w Lightroomie.",
    )
}

fn unmatched_names() -> String {
    lr_error(
        "LR_SELECTION_NAMES",
        "Nazwy zdjęć z Lightrooma nie pasują dokładnie do jednego folderu. Sprawdź zaznaczenie i ponów.",
    )
}

fn stale_output() -> String {
    lr_error(
        "LR_SELECTION_STALE",
        "Spis oznaczeń, manifest lub lista oryginałów się nie zgadzają. Sprawdź folder i ponów generowanie podglądów.",
    )
}

fn damaged_selection() -> String {
    lr_error(
        "LR_SELECTION_DAMAGED",
        "Nie można potwierdzić zapisanych oznaczeń. Wybierz nowy, pusty katalog docelowy i wygeneruj zestaw.",
    )
}

fn selection_read_error(error: &io::Error) -> String {
    match error.kind() {
        io::ErrorKind::NotFound | io::ErrorKind::InvalidData | io::ErrorKind::Other
            if error.raw_os_error().is_none() =>
        {
            damaged_selection()
        }
        _ => output_problem(error).display(),
    }
}

fn overlapping_output() -> String {
    lr_error(
        "LR_OUTPUT_OVERLAP",
        "Folder wyniku pokrywa się z folderem źródłowym lub innym zestawem. Wybierz inny katalog docelowy.",
    )
}

fn foreign_output() -> String {
    lr_error(
        "LR_OUTPUT_FOREIGN",
        "Folder wyniku zawiera obce dane lub należy do innej sesji. Wybierz nowy katalog docelowy.",
    )
}

fn selection_write_error(error: &io::Error) -> String {
    selection_diagnostic(error).display()
}

fn selection_problem(metrics: &Metrics, operation: &'static str, error: &io::Error) -> String {
    let diagnostic = selection_diagnostic(error).io_at("index", operation);
    metrics.terminal_failure(&diagnostic);
    diagnostic.display()
}

fn selection_diagnostic(error: &io::Error) -> Diagnostic {
    Diagnostic::new(
        "LR_SELECTION_WRITE",
        "lightroom",
        "Nie udało się zapisać selekcji i ocen. Sprawdź dostęp do wyniku i ponów.",
    )
    .io(error)
}

#[cfg(test)]
#[path = "engine_lightroom_tests.rs"]
mod tests;
