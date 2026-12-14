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
    pub mode: Mode,
    pub cancel: &'a AtomicBool,
}

impl Batch<'_> {
    pub(super) fn create(
        &self,
        parent: &Directory,
        summary: Summary,
        emit: &mut impl FnMut(Progress),
    ) -> Result<Summary, String> {
        let stage = Stage::new(parent)?;
        let mut summary = self.write(stage.directory(), summary, None, emit)?;
        if summary.available_output.is_some() {
            stage.publish(&summary.output_dir)?;
            if let Ok(output) = Directory::open(&summary.output_dir) {
                let _ = output.ensure_hidden();
            }
            summary.available_output = Some((summary.quality, summary.output_dir.clone()));
            if self.mode == Mode::Export {
                emit(summary.progress(None));
            }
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
        let bytes = read_json_bytes(&output.path.join(NAME))
            .map_err(|error| selection_read_error(&error))?
            .ok_or_else(no_selection)?;
        let stored: ExportManifest =
            serde_json::from_slice(&bytes).map_err(|_| damaged_selection())?;
        validate(&stored)?;
        if stored.lightroom.source_sha256 != source_key(self.source, self.canonical)? {
            return Err(foreign_output());
        }
        if let Some(exported) = self.exported
            && (stored.manifest.quality != summary.quality
                || exported.len() != stored.manifest.files.len()
                || stored
                    .manifest
                    .files
                    .iter()
                    .any(|(name, preview)| exported.get(name.as_str()) != Some(&preview.source))
                || stored.lightroom.files.values().any(|entry| !entry.selected))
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
        let summary = self.write(output, summary, Some(&previous), emit)?;
        if self.mode == Mode::Export {
            emit(summary.progress(None));
        }
        Ok(summary)
    }

    fn write(
        &self,
        output: &Directory,
        mut summary: Summary,
        previous: Option<&SelectionSnapshot>,
        emit: &mut impl FnMut(Progress),
    ) -> Result<Summary, String> {
        let metadata_only = matches!(self.mode, Mode::Ratings | Mode::Export) && previous.is_some();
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
                &mut |progress| {
                    if self.mode != Mode::Export || progress.processed < progress.total {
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
        summary.cancelled = !verify_set(
            self.source,
            self.names,
            output,
            current,
            self.exported,
            self.cancel,
        )?;
        if !summary.cancelled {
            let notes = updated_selection(
                NAME.into(),
                String::new(),
                &current.files,
                self.ratings,
                previous,
                self.mode,
            );
            let metadata = LightroomMetadata {
                version: VERSION,
                source_sha256: source_key(self.source, self.canonical)?,
                files: notes.files,
            };
            publish(output, current, &metadata, previous)?;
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
            .any(|entry| entry.rating.is_some_and(|rating| rating > 5))
    {
        return Err(damaged_selection());
    }
    Ok(())
}

fn publish(
    output: &Directory,
    manifest: &Manifest,
    metadata: &LightroomMetadata,
    previous: Option<&SelectionSnapshot>,
) -> Result<(), String> {
    let actual = read_json_bytes(&output.path.join(NAME)).map_err(|_| stale_output())?;
    if actual.as_deref().map(digest).as_ref() != previous.map(|old| &old.selection.manifest_sha256)
    {
        return Err(stale_output());
    }
    if previous
        .is_some_and(|old| manifest == &old.manifest && metadata.files == old.selection.files)
    {
        return Ok(());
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
    .map_err(|error| selection_write_error(&error))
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
