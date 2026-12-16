use super::*;

const NAME: &str = "manifest-00000000000000000001.json";
const WRITE_LOCK: &str = ".lightroom-write.lock";
// Match the WordPress manifest limit when adding presentation whitespace.
const PRETTY_MANIFEST_LIMIT: usize = 8 * 1024 * 1024;

#[derive(Deserialize, Serialize)]
struct ExportManifest {
    #[serde(flatten)]
    manifest: Manifest,
    lightroom: LightroomMetadata,
    ai_source: Option<AiSource>,
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct LightroomMetadata<
    Files = BTreeMap<String, Annotation>,
    Rendered = BTreeMap<String, SourceStamp>,
> {
    version: u8,
    source_sha256: String,
    files: Files,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    rendered: Option<Rendered>,
}

#[derive(Default, Serialize)]
struct PhotoCounts {
    all: usize,
    ai: Option<usize>,
    combined: Option<usize>,
    stars: usize,
    ai_unknown: usize,
    ratings_unknown: usize,
}

impl PhotoCounts {
    fn from_annotations(files: &BTreeMap<String, Annotation>) -> Self {
        let mut counts = Self {
            all: files.len(),
            ..Self::default()
        };
        let mut ai = 0;
        let mut combined = 0;
        for photo in files.values() {
            let shortlisted = photo.ai == Some(true);
            let starred = photo.rating.is_some_and(|rating| rating > 0);
            ai += usize::from(shortlisted);
            combined += usize::from(shortlisted || starred);
            counts.stars += usize::from(starred);
            counts.ai_unknown += usize::from(photo.ai.is_none());
            counts.ratings_unknown += usize::from(photo.rating.is_none());
        }
        if counts.ai_unknown < counts.all {
            counts.ai = Some(ai);
            counts.combined = Some(combined);
        }
        counts
    }
}

pub(super) fn is_compact(output: &Directory) -> Result<bool, String> {
    Ok(load_session(output)?.is_none()
        && storage::optional(fs::symlink_metadata(output.path.join(NAME)))
            .map_err(|error| output_problem(&error).display())?
            .is_some())
}

pub(super) struct Batch<'a> {
    pub source: &'a Path,
    pub canonical: &'a Path,
    pub sources: &'a [PathBuf],
    pub names: &'a BTreeSet<&'a str>,
    pub exported: Option<&'a BTreeMap<&'a str, SourceStamp>>,
    pub ratings: &'a BTreeMap<String, (u8, bool)>,
    pub folder_selection: Option<&'a FolderSelection<'a>>,
    pub source_annotations: Option<&'a BTreeMap<String, Annotation>>,
    pub ai_source: Option<AiSource>,
    pub mode: Mode,
    pub cancel: &'a AtomicBool,
    pub metrics: &'a Metrics,
}

struct UnpublishedPreviews<'a> {
    files: Vec<storage::PublishedFile>,
    metrics: &'a Metrics,
}

impl Drop for UnpublishedPreviews<'_> {
    fn drop(&mut self) {
        for file in self.files.drain(..) {
            if let Err(cause) = file.remove() {
                self.metrics.failure(
                    &Diagnostic::new(
                        "LR_SOURCE_CANCEL_CLEANUP",
                        "publish",
                        "Nie można usunąć podglądu utworzonego przez przerwane zadanie.",
                    )
                    .io(&cause),
                );
            }
        }
    }
}

fn destination_problem(metrics: &Metrics, operation: &'static str, cause: &io::Error) -> String {
    let mut diagnostic = output_problem(cause);
    if let Some(details) = &mut diagnostic.io_details {
        details.operation.get_or_insert(operation);
    }
    metrics.failure(&diagnostic);
    diagnostic.display()
}

impl Batch<'_> {
    pub(super) fn open_or_create(
        &self,
        parent: &Path,
        summary: Summary,
        emit: &mut impl FnMut(Progress),
    ) -> Result<Summary, String> {
        let output = Directory::open_optional(&summary.output_dir)
            .map_err(|error| destination_problem(self.metrics, "open_output", &error))?;
        if let Some(output) = output {
            if !is_compact(&output)? {
                return Err(foreign_output());
            }
            self.update(&output, summary, emit)
        } else {
            let parent = Directory::open(parent)
                .map_err(|error| destination_problem(self.metrics, "open_parent", &error))?;
            self.create(&parent, summary, emit)
        }
    }

    pub(super) fn create(
        &self,
        parent: &Directory,
        summary: Summary,
        emit: &mut impl FnMut(Progress),
    ) -> Result<Summary, String> {
        let stage = self
            .metrics
            .measure("create_staging", || Stage::new(parent, self.metrics))?;
        if self.mode == Mode::Export {
            return self.export(summary, None, Some(stage), emit);
        }
        let mut summary = self.write(stage.directory(), summary, None, emit)?;
        if summary.available_output.is_some() {
            if self.cancel.load(Ordering::Relaxed) {
                summary.cancelled = true;
                summary.available_output = None;
                return Ok(summary);
            }
            self.metrics.measure("publish_set", || {
                stage.publish(&summary.output_dir, self.metrics)
            })?;
            if let Ok(output) = Directory::open(&summary.output_dir) {
                let _ = output.ensure_hidden();
            }
            summary.available_output = Some((summary.quality, summary.output_dir.clone()));
        }
        Ok(summary)
    }

    pub(super) fn update(
        &self,
        output: &Directory,
        mut summary: Summary,
        emit: &mut impl FnMut(Progress),
    ) -> Result<Summary, String> {
        let _lock = storage::transient_lock(&output.path.join(WRITE_LOCK)).map_err(|error| {
            if collision(&error) || matches!(error.raw_os_error(), Some(32 | 33)) {
                Diagnostic::new(
                    "KADR_SESSION_BUSY",
                    "session",
                    "Ten folder jest już przetwarzany. Poczekaj na zakończenie drugiego uruchomienia.",
                )
                .io(&error)
                .display()
            } else {
                destination_problem(self.metrics, "create_lock", &error)
            }
        })?;
        let bytes = self
            .metrics
            .measure("read_manifest", || read_json_bytes(&output.path.join(NAME)))
            .map_err(|error| selection_read_error(&error))?
            .ok_or_else(no_selection)?;
        let stored: ExportManifest =
            serde_json::from_slice(&bytes).map_err(|_| damaged_selection())?;
        validate(&stored)?;
        if stored.lightroom.source_sha256 != source_key(self.source, self.canonical)? {
            return Err(foreign_output());
        }
        if stored.lightroom.rendered.as_ref() != self.folder_selection.map(|scope| &scope.rendered)
            || self.folder_selection.is_some_and(|scope| {
                scope.annotations.iter().any(|(name, expected)| {
                    stored.lightroom.files.get(name).is_none_or(|saved| {
                        saved.selected != expected.selected
                            || saved.rendered_name != expected.rendered_name
                    })
                })
            })
        {
            return Err(export_conflict());
        }
        if let Some(exported) = self.exported
            && (stored.manifest.quality != summary.quality
                || exported.len() != stored.manifest.files.len()
                || stored
                    .manifest
                    .files
                    .iter()
                    .any(|(name, preview)| exported.get(name.as_str()) != Some(&preview.source))
                || (self.folder_selection.is_none()
                    && stored.lightroom.files.values().any(|entry| !entry.selected)))
        {
            return Err(export_conflict());
        }
        summary.quality = stored.manifest.quality;
        summary.output_dir = output.path.clone();
        let previous = SelectionSnapshot {
            selection: Selection {
                schema: SELECTION_SCHEMA.into(),
                version: VERSION,
                manifest: NAME.into(),
                manifest_sha256: digest(&bytes),
                files: stored.lightroom.files,
            },
            manifest: stored.manifest,
            ai_source: stored.ai_source,
        };
        if self.mode == Mode::Export {
            return self.export(summary, Some((output, &previous)), None, emit);
        }
        self.write(output, summary, Some(&previous), emit)
    }

    fn export(
        &self,
        mut summary: Summary,
        existing: Option<(&Directory, &SelectionSnapshot)>,
        stage: Option<Stage>,
        emit: &mut impl FnMut(Progress),
    ) -> Result<Summary, String> {
        let output = existing
            .map(|(directory, _)| directory)
            .or_else(|| stage.as_ref().map(Stage::directory))
            .ok_or_else(stale_output)?;
        let previous = existing.map(|(_, previous)| previous);
        let mut files = BTreeMap::new();
        let mut verified = BTreeMap::new();
        if let Some(previous) = previous {
            emit(summary.progress(None));
            for (name, preview) in &previous.manifest.files {
                if self.cancel.load(Ordering::Relaxed) {
                    summary.cancelled = true;
                    return Ok(summary);
                }
                if let Ok(stamp) = self.metrics.measure("inspect_existing_webp", || {
                    export_preview_path(output, summary.quality, name, preview)
                        .and_then(|path| verified_stamp(&path, preview))
                        .ok_or(())
                }) {
                    files.insert(name.clone(), preview.clone());
                    verified.insert(name.clone(), stamp);
                }
            }
        }
        summary.skipped = files.len();
        let to_build: Vec<_> = self
            .sources
            .iter()
            .filter(|path| {
                !path
                    .file_name()
                    .and_then(OsStr::to_str)
                    .is_some_and(|name| files.contains_key(name))
            })
            .cloned()
            .collect();
        if !to_build.is_empty() {
            let (new, failures) = collect_previews(
                &to_build,
                output,
                PreviewCache::Manifest(None),
                &mut summary,
                self.cancel,
                Some(self.metrics),
                &mut |progress| {
                    if progress.processed < progress.total {
                        emit(progress);
                    }
                },
            )?;
            if summary.cancelled || !failures.is_empty() {
                if !failures.is_empty() {
                    report_failures(&mut summary, &failures);
                }
                return Ok(summary);
            }
            files.extend(new);
        }
        let manifest = Manifest {
            schema: MANIFEST_SCHEMA.into(),
            version: MANIFEST_VERSION,
            source_format_version: 1,
            max_edge: MAX_EDGE,
            quality: summary.quality,
            files,
        };
        if !self.metrics.measure("verify_sources", || {
            self.verify_export_sources(&manifest, self.cancel)
        })? {
            summary.cancelled = true;
            return Ok(summary);
        }
        let metadata = LightroomMetadata {
            version: VERSION,
            source_sha256: source_key(self.source, self.canonical)?,
            files: self.folder_selection.map_or_else(
                || {
                    self.ratings
                        .iter()
                        .map(|(name, &(rating, selected))| {
                            (
                                name.clone(),
                                Annotation {
                                    selected,
                                    rating: Some(rating),
                                    flag: None,
                                    ai: None,
                                    rendered_name: None,
                                },
                            )
                        })
                        .collect()
                },
                |scope| {
                    let mut files = scope.annotations.clone();
                    if let Some(previous) = previous {
                        for (name, annotation) in &mut files {
                            annotation.ai = annotation.ai.or_else(|| {
                                previous
                                    .selection
                                    .files
                                    .get(name)
                                    .and_then(|saved| saved.ai)
                            });
                        }
                    }
                    files
                },
            ),
            rendered: self.folder_selection.map(|scope| scope.rendered.clone()),
        };
        let expected = ExportManifest {
            manifest,
            lightroom: metadata,
            ai_source: self.updated_ai_source(previous),
        };
        validate(&expected)?;
        if self.cancel.load(Ordering::Relaxed) {
            summary.cancelled = true;
            return Ok(summary);
        }
        let hash = self.metrics.measure("write_manifest", || {
            publish(output, &expected, previous, self.metrics)
        })?;
        let fresh = stage.is_some();
        if let Some(stage) = stage {
            if self.cancel.load(Ordering::Relaxed) {
                summary.cancelled = true;
                return Ok(summary);
            }
            self.metrics.measure("publish_set", || {
                stage.publish(&summary.output_dir, self.metrics)
            })?;
        }
        // The atomic rename exposed the new index. A late stop cannot undo it
        // and must not hide an error verifying the published files.
        let output = Directory::open(&summary.output_dir)
            .map_err(|error| output_problem(&error).display())?;
        if fresh {
            let _ = output.ensure_hidden();
        }
        let mut checking = summary.progress(None);
        checking.processed = checking.total.saturating_sub(1);
        emit(checking);
        let _manifest_file = self.metrics.measure("verify_manifest", || {
            let file = storage::read_file(&output.path.join(NAME)).map_err(|_| stale_output())?;
            let contents = read_json_file(&file).map_err(|_| stale_output())?;
            if digest(&contents) != hash {
                return Err(stale_output());
            }
            Ok(file)
        })?;
        let mut paths = BTreeSet::new();
        for (name, preview) in &expected.manifest.files {
            self.metrics.measure("verify_webp", || {
                let path = export_preview_path(&output, summary.quality, name, preview)
                    .ok_or_else(unverified_output)?;
                // Previously verified bytes are still valid if the published file has the same identity and times.
                let unchanged = verified.get(name).is_some_and(|stamp| {
                    storage::source_attributes(&path).is_ok_and(|actual| actual == *stamp)
                });
                if !paths.insert(&preview.preview)
                    || (!unchanged
                        && !matches!(
                            read_verified(&path, preview.size, &preview.sha256),
                            Ok(Some(_))
                        ))
                {
                    return Err(unverified_output());
                }
                Ok(())
            })?;
        }
        self.metrics.measure("verify_sources", || {
            self.verify_export_sources(&expected.manifest, &AtomicBool::new(false))
        })?;
        summary.available_output = Some((summary.quality, output.path.clone()));
        emit(summary.progress(None));
        Ok(summary)
    }

    fn verify_export_sources(
        &self,
        manifest: &Manifest,
        cancel: &AtomicBool,
    ) -> Result<bool, String> {
        if !verify_sources(self.source, self.names, manifest, self.exported, cancel)? {
            return Ok(false);
        }
        if let Some(scope) = self.folder_selection {
            let current = discover(self.source, cancel)?;
            if cancel.load(Ordering::Relaxed) {
                return Ok(false);
            }
            if &source_names(&current)? != self.names {
                return Err(unmatched_names());
            }
            self.metrics.measure("verify_rendered", || {
                for (name, stamp) in &scope.rendered {
                    if cancel.load(Ordering::Relaxed) {
                        return Ok(false);
                    }
                    if &exported_stamp(&scope.destination.join(name))? != stamp {
                        return Err(stale_output());
                    }
                }
                Ok(true)
            })
        } else {
            Ok(true)
        }
    }

    fn write(
        &self,
        output: &Directory,
        mut summary: Summary,
        previous: Option<&SelectionSnapshot>,
        emit: &mut impl FnMut(Progress),
    ) -> Result<Summary, String> {
        let metadata_only = self.mode == Mode::Ratings;
        let mut unpublished = UnpublishedPreviews {
            files: Vec::new(),
            metrics: self.metrics,
        };
        let manifest;
        let current = if metadata_only {
            emit(summary.progress(None));
            &previous.ok_or_else(no_selection)?.manifest
        } else {
            let cache = match previous {
                Some(snapshot) if self.source_annotations.is_some() => {
                    PreviewCache::TrackedManifest(&snapshot.manifest, &mut unpublished.files)
                }
                _ => PreviewCache::Manifest(previous.map(|snapshot| &snapshot.manifest)),
            };
            let (files, failures) = collect_previews(
                self.sources,
                output,
                cache,
                &mut summary,
                self.cancel,
                Some(self.metrics),
                emit,
            )?;
            if summary.cancelled || !failures.is_empty() {
                if !failures.is_empty() {
                    report_failures(&mut summary, &failures);
                }
                return Ok(summary);
            }
            manifest = Manifest {
                schema: MANIFEST_SCHEMA.into(),
                version: MANIFEST_VERSION,
                source_format_version: 1,
                max_edge: MAX_EDGE,
                quality: summary.quality,
                files,
            };
            &manifest
        };
        summary.cancelled = !self.metrics.measure("verify_set", || {
            verify_set(
                self.source,
                self.names,
                output,
                current,
                self.exported,
                self.cancel,
            )
        })?;
        if !summary.cancelled {
            let mut notes = updated_selection(
                NAME.into(),
                String::new(),
                &current.files,
                self.ratings,
                previous,
                self.mode,
            );
            if let Some(annotations) = self.source_annotations {
                for (name, saved) in &mut notes.files {
                    if let Some(incoming) = annotations.get(name) {
                        // Missing AI input does not replace a prior classification.
                        *saved = Annotation {
                            ai: incoming.ai.or(saved.ai),
                            ..incoming.clone()
                        };
                    }
                }
            }
            let lightroom = LightroomMetadata {
                version: VERSION,
                source_sha256: source_key(self.source, self.canonical)?,
                files: notes.files,
                rendered: None,
            };
            if self.cancel.load(Ordering::Relaxed) {
                summary.cancelled = true;
                return Ok(summary);
            }
            // From this point the new manifest can reference the generated previews.
            let _files_in_commit = std::mem::take(&mut unpublished.files);
            self.metrics.measure("write_manifest", || {
                let ai_source = self.updated_ai_source(previous);
                publish_manifest(
                    output,
                    current,
                    &lightroom,
                    previous,
                    self.source_annotations.is_some() || ai_source.is_some(),
                    ai_source,
                    self.metrics,
                )
            })?;
            if metadata_only {
                summary.skipped = summary.total;
            }
            summary.available_output = Some((summary.quality, output.path.clone()));
        }
        if self.mode == Mode::Ratings {
            emit(summary.progress(None));
        }
        Ok(summary)
    }

    fn updated_ai_source(&self, previous: Option<&SelectionSnapshot>) -> Option<AiSource> {
        match self.ai_source {
            Some(AiSource::Preserved) | None => previous
                .and_then(|snapshot| snapshot.ai_source)
                .or(self.ai_source),
            source => source,
        }
    }
}

fn export_preview_path(
    output: &Directory,
    quality: u8,
    name: &str,
    preview: &Preview,
) -> Option<PathBuf> {
    let key = preview_key(name, quality, &preview.source).ok()?;
    if !valid_preview_name(&preview.preview, &key) || !is_hex(&preview.sha256, 64) {
        return None;
    }
    let suffix = preview
        .preview
        .strip_prefix(&key)?
        .strip_prefix('-')?
        .strip_prefix(&preview.sha256[..16])?;
    (suffix == ".webp" || suffix.starts_with('-')).then(|| output.path.join(&preview.preview))
}

fn verified_stamp(path: &Path, preview: &Preview) -> Option<SourceStamp> {
    let file = storage::read_file(path).ok()?;
    read_verified_file(&file, preview.size, &preview.sha256).ok()??;
    SourceStamp::read(&file).ok()
}

fn validate(stored: &ExportManifest) -> Result<(), String> {
    let manifest = &stored.manifest;
    let metadata = &stored.lightroom;
    if manifest.schema != MANIFEST_SCHEMA
        || manifest.version != MANIFEST_VERSION
        || manifest.source_format_version != 1
        || manifest.max_edge != MAX_EDGE
        || manifest.quality > 100
        || manifest.files.is_empty()
        || metadata.version != VERSION
        || !is_hex(&metadata.source_sha256, 64)
        || !metadata.files.keys().eq(manifest.files.keys())
        || metadata
            .files
            .values()
            .any(|entry| !valid_annotation(entry))
    {
        return Err(damaged_selection());
    }
    Ok(())
}

fn publish(
    output: &Directory,
    value: &ExportManifest,
    previous: Option<&SelectionSnapshot>,
    metrics: &Metrics,
) -> Result<String, String> {
    publish_manifest(
        output,
        &value.manifest,
        &value.lightroom,
        previous,
        value.lightroom.rendered.is_some(),
        value.ai_source,
        metrics,
    )
}

fn display_names(files: &BTreeMap<String, Annotation>) -> serde_json::Value {
    let names = files.iter().map(|(name, annotation)| {
        let ai = match annotation.ai {
            Some(true) => "AI",
            Some(false) => "POZA_AI",
            None => "AI_NIEZNANE",
        };
        let rejection = if annotation.flag == Some(-1) {
            "__ODRZUCONE"
        } else {
            ""
        };
        let rating = match annotation.rating {
            Some(stars) => format!("{stars}gw"),
            None => "OCENA_NIEZNANA".into(),
        };
        // Keep the extension so different originals with the same stem get distinct labels.
        let label = format!("{name}__{ai}{rejection}__{rating}.webp");
        (name.clone(), serde_json::Value::String(label))
    });
    serde_json::Value::Object(names.collect())
}

#[derive(Default)]
struct PrettyManifest(Vec<u8>);

impl io::Write for PrettyManifest {
    fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
        if bytes.len() > PRETTY_MANIFEST_LIMIT - self.0.len() {
            return Err(io::ErrorKind::FileTooLarge.into());
        }
        self.0.extend_from_slice(bytes);
        Ok(bytes.len())
    }

    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

fn manifest_bytes(value: &impl Serialize) -> io::Result<Vec<u8>> {
    let mut pretty = PrettyManifest::default();
    match serde_json::to_writer_pretty(&mut pretty, value) {
        Ok(()) => Ok(pretty.0),
        Err(error) if error.io_error_kind() == Some(io::ErrorKind::FileTooLarge) => {
            json_bytes(value)
        }
        Err(error) => Err(io::Error::other(error)),
    }
}

fn is_pretty_manifest(bytes: &[u8]) -> bool {
    bytes.starts_with(b"{\n  \"")
}

fn publish_manifest(
    output: &Directory,
    manifest: &Manifest,
    metadata: &LightroomMetadata,
    previous: Option<&SelectionSnapshot>,
    explicit_unknowns: bool,
    ai_source: Option<AiSource>,
    metrics: &Metrics,
) -> Result<String, String> {
    let actual = read_json_bytes(&output.path.join(NAME)).map_err(|_| stale_output())?;
    if actual.as_deref().map(digest).as_ref() != previous.map(|old| &old.selection.manifest_sha256)
    {
        return Err(stale_output());
    }
    #[derive(Serialize)]
    struct Published<'a, Metadata> {
        summary: &'a PhotoCounts,
        ai_source: Option<AiSource>,
        #[serde(flatten)]
        manifest: &'a Manifest,
        lightroom: Metadata,
        display_names: &'a serde_json::Value,
    }
    #[derive(Serialize)]
    struct CompleteAnnotation<'a> {
        selected: bool,
        rating: Option<u8>,
        flag: Option<i8>,
        ai: Option<bool>,
        #[serde(skip_serializing_if = "Option::is_none")]
        rendered_name: Option<&'a str>,
    }
    let display_names = display_names(&metadata.files);
    let summary = PhotoCounts::from_annotations(&metadata.files);
    let bytes = if !explicit_unknowns
        && let Some(old) = previous
        && let Some(actual) = actual
        && manifest == &old.manifest
        && metadata.files == old.selection.files
    {
        let mut stored: serde_json::Value =
            serde_json::from_slice(&actual).map_err(|_| damaged_selection())?;
        let summary = serde_json::to_value(&summary)
            .map_err(|error| selection_write_error(&io::Error::other(error)))?;
        let source = serde_json::to_value(ai_source)
            .map_err(|error| selection_write_error(&io::Error::other(error)))?;
        let unchanged = stored["display_names"] == display_names
            && stored["summary"] == summary
            && stored.get("ai_source") == Some(&source);
        let was_pretty = is_pretty_manifest(&actual);
        if unchanged && was_pretty && actual.len() <= PRETTY_MANIFEST_LIMIT {
            return Ok(old.selection.manifest_sha256.clone());
        }
        // Backfill additive fields while preserving the original per-photo objects.
        stored["summary"] = summary;
        stored["ai_source"] = source;
        stored["display_names"] = display_names;
        let bytes = manifest_bytes(&stored).map_err(|error| selection_write_error(&error))?;
        if unchanged && !was_pretty && !is_pretty_manifest(&bytes) {
            return Ok(old.selection.manifest_sha256.clone());
        }
        Ok(bytes)
    } else if explicit_unknowns {
        let files = metadata.files.iter().map(|(name, annotation)| {
            (
                name,
                CompleteAnnotation {
                    selected: annotation.selected,
                    rating: annotation.rating,
                    flag: annotation.flag,
                    ai: annotation.ai,
                    rendered_name: annotation.rendered_name.as_deref(),
                },
            )
        });
        manifest_bytes(&Published {
            summary: &summary,
            ai_source,
            manifest,
            lightroom: LightroomMetadata {
                version: metadata.version,
                source_sha256: metadata.source_sha256.clone(),
                files: files.collect::<BTreeMap<_, _>>(),
                rendered: metadata.rendered.as_ref(),
            },
            display_names: &display_names,
        })
    } else {
        manifest_bytes(&Published {
            summary: &summary,
            ai_source,
            manifest,
            lightroom: metadata,
            display_names: &display_names,
        })
    }
    .map_err(|error| selection_write_error(&error))?;
    let hash = digest(&bytes);
    if let Some(old) = previous
        && hash == old.selection.manifest_sha256
    {
        return Ok(hash);
    }
    storage::publish_measured(
        output,
        OsStr::new(NAME),
        &bytes,
        previous.is_some(),
        Some(metrics),
    )
    .map_err(|error| {
        let _ = destination_problem(metrics, "publish_manifest", &error);
        selection_write_error(&error)
    })?;
    Ok(hash)
}

fn report_failures(summary: &mut Summary, failures: &[Diagnostic]) {
    let directory = (|| {
        let temp = storage::absolute(&std::env::temp_dir())?;
        let _guards = storage::guard_ancestors(&temp)?;
        let directory = Directory::make(&temp.join("preview-generator-reports"))?;
        let path = directory.path.join(".report.lock");
        for _ in 0..10 {
            match storage::transient_lock(&path) {
                Ok(lock) => return Ok((directory, lock)),
                Err(e) if e.kind() == io::ErrorKind::AlreadyExists => {
                    thread::sleep(std::time::Duration::from_millis(10));
                }
                Err(e) => return Err(e),
            }
        }
        Err(io::Error::from(io::ErrorKind::WouldBlock))
    })();
    match directory {
        Ok((directory, _lock)) => {
            record_failures(&directory, summary, failures, ReportPolicy::Temporary)
        }
        Err(error) => {
            summary
                .errors
                .extend(failures.iter().map(Diagnostic::display));
            summary.errors.push(output_problem(&error).display());
        }
    }
}

struct Stage(Option<Directory>);

impl Stage {
    fn new(parent: &Directory, metrics: &Metrics) -> Result<Self, String> {
        Directory::stage(parent)
            .map(|directory| Self(Some(directory)))
            .map_err(|error| destination_problem(metrics, "create_staging", &error))
    }

    fn directory(&self) -> &Directory {
        self.0.as_ref().unwrap()
    }

    fn publish(mut self, destination: &Path, metrics: &Metrics) -> Result<(), String> {
        self.directory()
            .publish_directory(destination)
            .map_err(|error| {
                if collision(&error) {
                    foreign_output()
                } else {
                    destination_problem(metrics, "publish_directory", &error)
                }
            })?;
        self.0.take();
        Ok(())
    }
}

impl Drop for Stage {
    fn drop(&mut self) {
        if let Some(directory) = self.0.take() {
            let path = directory.path.clone();
            drop(directory);
            // This sibling was created exclusively for this call and never adopted from disk.
            let _ = fs::remove_dir_all(path);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn manifest_keeps_the_compact_encoding_when_only_whitespace_exceeds_the_wp_limit() {
        let near_limit =
            serde_json::json!({"files": [{"payload": "x".repeat(PRETTY_MANIFEST_LIMIT - 30)}]});
        let compact = json_bytes(&near_limit).unwrap();
        assert!(compact.len() <= PRETTY_MANIFEST_LIMIT);
        assert_eq!(manifest_bytes(&near_limit).unwrap(), compact);
    }
}
