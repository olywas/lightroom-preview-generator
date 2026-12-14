use super::*;

const NAME: &str = "manifest-00000000000000000001.json";
const WRITE_LOCK: &str = ".lightroom-write.lock";

#[derive(Deserialize, Serialize)]
struct ExportManifest {
    #[serde(flatten)]
    manifest: Manifest,
    lightroom: LightroomMetadata,
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct LightroomMetadata {
    version: u8,
    source_sha256: String,
    files: BTreeMap<String, Annotation>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    rendered: Option<BTreeMap<String, SourceStamp>>,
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
    pub mode: Mode,
    pub cancel: &'a AtomicBool,
    pub metrics: &'a Metrics,
}

impl Batch<'_> {
    pub(super) fn create(
        &self,
        parent: &Directory,
        summary: Summary,
        emit: &mut impl FnMut(Progress),
    ) -> Result<Summary, String> {
        let stage = Stage::new(parent)?;
        if self.mode == Mode::Export {
            return self.export(summary, None, Some(stage), emit);
        }
        let mut summary = self.write(stage.directory(), summary, None, emit)?;
        if summary.available_output.is_some() {
            self.metrics
                .measure("publish_set", || stage.publish(&summary.output_dir))?;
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
            if collision(&error) || matches!(error.raw_os_error(), Some(5 | 32 | 33)) {
                Diagnostic::new(
                    "KADR_SESSION_BUSY",
                    "session",
                    "Ten folder jest już przetwarzany. Poczekaj na zakończenie drugiego uruchomienia.",
                )
                .io(&error)
                .display()
            } else {
                output_problem(&error).display()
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
        if !self
            .metrics
            .measure("verify_sources", || self.verify_export_sources(&manifest))?
        {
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
                |scope| scope.annotations.clone(),
            ),
            rendered: self.folder_selection.map(|scope| scope.rendered.clone()),
        };
        let expected = ExportManifest {
            manifest,
            lightroom: metadata,
        };
        validate(&expected)?;
        let hash = self
            .metrics
            .measure("write_manifest", || publish(output, &expected, previous))?;
        let fresh = stage.is_some();
        if let Some(stage) = stage {
            self.metrics
                .measure("publish_set", || stage.publish(&summary.output_dir))?;
        }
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
            if self.cancel.load(Ordering::Relaxed) {
                summary.cancelled = true;
                return Ok(summary);
            }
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
        if !self.metrics.measure("verify_sources", || {
            self.verify_export_sources(&expected.manifest)
        })? {
            summary.cancelled = true;
            return Ok(summary);
        }
        summary.available_output = Some((summary.quality, output.path.clone()));
        emit(summary.progress(None));
        Ok(summary)
    }

    fn verify_export_sources(&self, manifest: &Manifest) -> Result<bool, String> {
        if !verify_sources(
            self.source,
            self.names,
            manifest,
            self.exported,
            self.cancel,
        )? {
            return Ok(false);
        }
        if let Some(scope) = self.folder_selection {
            let current = discover(self.source, self.cancel)?;
            if self.cancel.load(Ordering::Relaxed) {
                return Ok(false);
            }
            if &source_names(&current)? != self.names {
                return Err(unmatched_names());
            }
            self.metrics.measure("verify_rendered", || {
                for (name, stamp) in &scope.rendered {
                    if self.cancel.load(Ordering::Relaxed) {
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
        let manifest;
        let current = if metadata_only {
            emit(summary.progress(None));
            &previous.ok_or_else(no_selection)?.manifest
        } else {
            let cache = PreviewCache::Manifest(previous.map(|snapshot| &snapshot.manifest));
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
            let notes = updated_selection(
                NAME.into(),
                String::new(),
                &current.files,
                self.ratings,
                previous,
                self.mode,
            );
            let lightroom = LightroomMetadata {
                version: VERSION,
                source_sha256: source_key(self.source, self.canonical)?,
                files: notes.files,
                rendered: None,
            };
            self.metrics.measure("write_manifest", || {
                publish_manifest(output, current, &lightroom, previous)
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
) -> Result<String, String> {
    publish_manifest(output, &value.manifest, &value.lightroom, previous)
}

fn publish_manifest(
    output: &Directory,
    manifest: &Manifest,
    metadata: &LightroomMetadata,
    previous: Option<&SelectionSnapshot>,
) -> Result<String, String> {
    let actual = read_json_bytes(&output.path.join(NAME)).map_err(|_| stale_output())?;
    if actual.as_deref().map(digest).as_ref() != previous.map(|old| &old.selection.manifest_sha256)
    {
        return Err(stale_output());
    }
    if let Some(old) = previous
        && manifest == &old.manifest
        && metadata.files == old.selection.files
    {
        return Ok(old.selection.manifest_sha256.clone());
    }
    #[derive(Serialize)]
    struct Published<'a> {
        #[serde(flatten)]
        manifest: &'a Manifest,
        lightroom: &'a LightroomMetadata,
    }
    let bytes = json_bytes(&Published {
        manifest,
        lightroom: metadata,
    })
    .map_err(|error| selection_write_error(&error))?;
    storage::publish_with(output, OsStr::new(NAME), &bytes, previous.is_some(), || {
        Ok(())
    })
    .map_err(|error| selection_write_error(&error))?;
    Ok(digest(&bytes))
}

fn report_failures(summary: &mut Summary, failures: &[Diagnostic]) {
    let directory = (|| {
        let temp = storage::absolute(&std::env::temp_dir())?;
        let _guards = storage::guard_ancestors(&temp)?;
        Directory::make(&temp.join("preview-generator-reports"))
    })();
    match directory {
        Ok(directory) => record_failures(&directory, summary, failures),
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
    fn new(parent: &Directory) -> Result<Self, String> {
        Directory::stage(parent)
            .map(|directory| Self(Some(directory)))
            .map_err(|error| output_problem(&error).display())
    }

    fn directory(&self) -> &Directory {
        self.0.as_ref().unwrap()
    }

    fn publish(mut self, destination: &Path) -> Result<(), String> {
        self.directory()
            .publish_directory(destination)
            .map_err(|error| {
                if collision(&error) {
                    foreign_output()
                } else {
                    output_problem(&error).display()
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
