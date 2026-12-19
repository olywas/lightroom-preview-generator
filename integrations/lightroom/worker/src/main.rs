#![windows_subsystem = "windows"]
// Build the same image pipeline as the standalone generator, without its UI.
#[allow(dead_code)]
#[path = "../../../kadrproof/src/codec.rs"]
mod codec;
mod diagnostics;
#[allow(dead_code)]
#[path = "../../../kadrproof/src/engine.rs"]
mod engine;
mod job_channel;
mod open_folder;
mod updater;

use diagnostics::CommunicationErrors;
use engine::metrics::Metrics;
use serde::Deserialize;
use std::collections::{BTreeMap, HashSet};
use std::fs::{self, File};
use std::io::{self, Read, Write};
use std::os::windows::fs::{MetadataExt, OpenOptionsExt};
use std::path::{Component, Path, PathBuf, Prefix};
use std::sync::atomic::Ordering;
use std::time::Instant;
use windows_sys::Win32::Storage::FileSystem::{
    FILE_ATTRIBUTE_REPARSE_POINT, FILE_FLAG_OPEN_REPARSE_POINT,
};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Photo {
    name: String,
    rating: Option<u8>,
    selected: bool,
    flag: Option<i8>,
    ai: Option<bool>,
    rendered_name: Option<String>,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Job {
    version: u8,
    lang: String,
    mode: String,
    folder: Option<PathBuf>,
    destination: Option<PathBuf>,
    preview_directory: Option<String>,
    full_snapshot: Option<bool>,
    source_guard: Option<String>,
    ai_source: Option<engine::AiSource>,
    quality: Option<u8>,
    #[serde(default)]
    photos: Vec<Photo>,
    release: Option<String>,
}

#[derive(Deserialize)]
struct Reply {
    #[serde(skip)]
    extra_line: Option<String>,
    status: String,
    code: String,
    message: String,
    #[serde(default)]
    release: Option<String>,
    #[serde(default, rename = "id")]
    client_event_id: Option<String>,
    #[serde(default)]
    output: Option<PathBuf>,
    #[serde(skip)]
    report: Option<PathBuf>,
}
fn error(code: &str, en: bool) -> Reply {
    let (pl, eng) = match code {
        "LR_JOB_FORMAT" => (
            "Nieprawidłowy format lub parametry zlecenia. Uruchom polecenie ponownie.",
            "Invalid job. Run the command again.",
        ),
        "LR_JOB_READ_FAILED" => (
            "Generator nie mógł odebrać pliku zlecenia. Sprawdź operację w raporcie i dostęp do folderu TEMP.",
            "Could not receive the job file. Check the operation in the report and access to your TEMP folder.",
        ),
        "LR_RESULT_RESERVE_FAILED" => (
            "Nie można utworzyć pliku wyniku w katalogu tymczasowym. Poczekaj na zakończenie innych eksportów i sprawdź dostęp do katalogu TEMP.",
            "Could not create the result file in the temporary folder. Wait for other exports to finish and check access to the TEMP folder.",
        ),
        "LR_RESULT_WRITE_FAILED" => (
            "Nie można zapisać wyniku dla Lightrooma. Sprawdź raport, dostęp i wolne miejsce w katalogu TEMP przed ponowieniem eksportu.",
            "Could not write the result for Lightroom. Check the report, access and free space in the TEMP folder before retrying the export.",
        ),
        "LR_JOB_CANCELLED" => ("Anulowano.", "Cancelled."),
        "LR_INDEX_IN_USE" => (
            "Podczas podmiany JSON wykryto otwarty indeks. Poczekaj na zakończenie odczytu i ponów eksport. Zachowaj folder podglądów.",
            "The JSON index was in use during replacement. Wait for the reader to finish and retry. Keep the previews folder.",
        ),
        "LR_INDEX_CHANGED" => (
            "Zawartość JSON zmieniła się podczas eksportu. Zachowano nowszy indeks. Odśwież dane i ponów eksport.",
            "The JSON changed during export. The newer index was preserved. Refresh and retry.",
        ),
        "LR_INDEX_READ_LOCKED" => (
            "Windows zablokował odczyt indeksu JSON. Po zakończeniu innych zapisów ponów eksport.",
            "Windows blocked reading the JSON index. Retry after other writes finish.",
        ),
        "LR_INDEX_RENAME_LOCKED" => (
            "Windows zablokował podmianę JSON. Zachowaj podglądy i przekaż raport z tego eksportu.",
            "Windows blocked replacing the JSON index. Keep the previews and share the job report.",
        ),
        "LR_INDEX_RENAME_DENIED" => (
            "Windows odmówił podmiany JSON. Sprawdź dostęp do zmiany nazw w tym folderze i przekaż raport.",
            "Windows denied replacing the JSON index. Check rename access in this folder and share the report.",
        ),
        "LR_GALLERY_RENAME_LOCKED" | "LR_GALLERY_RENAME_DENIED" => (
            "Nie udało się nadać końcowej nazwy folderowi z podglądami. Po zakończeniu innych operacji ponów eksport i zachowaj raport.",
            "Windows blocked the final rename of the previews folder. Retry after other operations finish and keep the report.",
        ),
        "LR_FILE_RENAME_LOCKED" => (
            "Windows zablokował zmianę nazwy pojedynczego pliku podglądów. Ponów eksport i zachowaj raport.",
            "Windows blocked renaming an individual preview file. Retry and keep the report.",
        ),
        "LR_STAGED_WRITE_LOCKED" => (
            "Blokada przy zapisie pliku w nowym folderze roboczym. Ponów eksport i zachowaj raport.",
            "A file was locked while writing the new staging folder. Retry and keep the report.",
        ),
        "LR_DESTINATION_LOCKED" => (
            "Zapis podglądów przerwany. Windows zgłasza blokadę pliku. Zamknij inne zadania zapisujące w tym folderze i ponów eksport.",
            "Preview write stopped. Windows reported a file lock. Close other jobs writing to this folder and retry.",
        ),
        "LR_DESTINATION_ACCESS_DENIED" => (
            "Windows odmówił zapisu podglądów. Zamknij programy używające indeksu i sprawdź, czy możesz tworzyć i zmieniać nazwy plików w folderze docelowym.",
            "Windows denied the preview write. Close apps using the index and check that this account can create and rename files in the preview folder.",
        ),
        "LR_DESTINATION_FULL" => (
            "Brak miejsca na podglądy. Sprawdź wolne miejsce i limit na dysku docelowym, a następnie ponów eksport.",
            "Not enough space for previews. Check free space and the destination quota, then retry.",
        ),
        "LR_DESTINATION_WRITE_FAILED" => (
            "Zapis podglądów przerwany. Sprawdź połączenie z folderem docelowym i raport błędu.",
            "Preview write stopped. Check the destination connection and the error report.",
        ),
        "LR_CANCEL_MONITOR_START" => (
            "Nie można uruchomić obsługi zatrzymania. Uruchom polecenie ponownie.",
            "Unable to start cancellation monitoring. Run the command again.",
        ),
        "LR_JOB_SELECTION" | "LR_SELECTION_RATING" | "LR_SELECTION_EMPTY" => (
            "Zaznacz oryginały obsługiwanego typu z jednego folderu. Sprawdź nazwy i oceny.",
            "Select supported originals from one folder and check their names and ratings.",
        ),
        "LR_SELECTION_NAMES" => (
            "Lista zdjęć nie zgadza się z zawartością folderu. Sprawdź nazwy plików i uruchom polecenie ponownie.",
            "The photo list does not match the folder contents. Check the filenames and run the command again.",
        ),
        "LR_SELECTION_MISSING" => (
            "Brakuje zapisanego zestawu. Najpierw wygeneruj podglądy w Lightroomie.",
            "No saved set was found. Generate previews first in Lightroom.",
        ),
        "LR_EXPORT_FILE_UNAVAILABLE" => (
            "Nie można potwierdzić jednego z wyeksportowanych plików. Sprawdź nazwy plików i dostęp do folderu eksportu.",
            "A rendered file could not be verified. Check the filenames and access to the export folder.",
        ),
        "LR_EXPORT_SET_CONFLICT" => (
            "Ten folder zawiera inny zapisany zestaw. Wybierz nowy folder w oknie eksportu Lightrooma.",
            "This folder already contains a different saved set. Choose a new folder in Lightroom's export dialog.",
        ),
        "KADR_QUALITY_RANGE" => (
            "Sprawdź jakość WebP. W eksporcie wybierz wartość od 1 do 100.",
            "Check the WebP quality. For export, choose a value from 1 to 100.",
        ),
        "LR_SELECTION_STALE" | "KADR_SOURCE_CHANGED" => (
            "Zestaw uległ zmianie. Uruchom generowanie podglądów.",
            "The set has changed. Generate previews again.",
        ),
        "LR_OUTPUT_OVERLAP" | "LR_OUTPUT_FOREIGN" | "KADR_OUTPUT_UNSAFE" => (
            "Wybierz osobny, pusty folder docelowy poza katalogiem zdjęć lub użyj zapisu domyślnego.",
            "Choose a separate empty destination outside the source folder or use the default.",
        ),
        "LR_OUTPUT_NAME" => (
            "Użyj .previews-local albo .previews-local- z przyrostkiem do 32 małych liter ASCII, cyfr, łączników i podkreśleń. Zacznij przyrostek od litery lub cyfry.",
            "Use .previews-local or .previews-local- with a suffix of at most 32 lowercase ASCII letters, digits, hyphens, and underscores. Start the suffix with a letter or digit.",
        ),
        "LR_OUTPUT_UNVERIFIED" => (
            "Nie udało się potwierdzić wszystkich podglądów WebP. Sprawdź dostęp do folderu i ponów generowanie WebP.",
            "Some WebP previews could not be verified. Check access to the folder and retry WebP generation.",
        ),
        "KADR_MANIFEST_INVALID" | "KADR_OUTPUT_VERIFY" => (
            "Nie można zweryfikować zestawu. Sprawdź dostęp i wybierz nowy cel.",
            "The set could not be verified. Check access and choose a new destination.",
        ),
        "LR_SOURCE_SET_MISMATCH" => (
            "Żaden oryginał nie pasuje do poprzedniego zestawu. Sprawdź folder sesji. Dla nowej sesji wybierz nową nazwę folderu WebP.",
            "No original matches the previous set. Check the session folder. For a new session, choose a new WebP folder name.",
        ),
        "LR_SOURCE_REVIEW_STALE" => (
            "Po sprawdzeniu zmieniły się zdjęcia lub indeks. Odśwież listę i sprawdź folder ponownie.",
            "The photos or index changed after review. Refresh the list and check the folder again.",
        ),
        "LR_PREVIEW_MAPPING_MISMATCH" => (
            "W indeksie WebP nie pasuje do oryginału. Sprawdź folder sesji i przywróć poprawny indeks albo wybierz nową nazwę folderu WebP.",
            "A WebP entry does not match its original. Check the session folder and restore the correct index or choose a new WebP folder name.",
        ),
        "LR_FOLDER_PATH_INVALID" => (
            "Ścieżka nie wskazuje folderu podglądów. Sprawdź ją w Eksploratorze plików.",
            "The path does not point to a previews folder. Check it in File Explorer.",
        ),
        "LR_FOLDER_UNAVAILABLE" => (
            "Folder podglądów jest niedostępny. Sprawdź połączenie z dyskiem i wklej ścieżkę w Eksploratorze plików.",
            "The previews folder is unavailable. Check the drive connection and paste the path into File Explorer.",
        ),
        "LR_FOLDER_OPEN_FAILED" => (
            "Windows nie otworzył folderu podglądów. Skopiuj ścieżkę do Eksploratora plików.",
            "Windows could not open the previews folder. Copy the path into File Explorer.",
        ),
        "LR_FOLDER_OPEN_TIMEOUT" => (
            "Brak odpowiedzi po 15 sekundach. Sprawdź połączenie z dyskiem i wklej ścieżkę w Eksploratorze plików.",
            "No response within 15 seconds. Check the drive connection and paste the path into File Explorer.",
        ),
        "LR_SOURCE_EMPTY" => (
            "W tym folderze nie ma obsługiwanych zdjęć. Wybierz inny folder.",
            "No supported photos found. Choose another folder.",
        ),
        "KADR_SESSION_BUSY" => (
            "Inne zadanie używa tego folderu. Poczekaj na zakończenie.",
            "The folder is busy. Wait until the other job finishes.",
        ),
        "LR_SELECTION_WRITE" | "KADR_OUTPUT_WRITE" | "KADR_REPORT_WRITE" => (
            "Nie udało się zapisać wyników. Sprawdź uprawnienia i wolne miejsce.",
            "Unable to save results. Check write permissions and free space.",
        ),
        "LR_UPDATE_RELEASE" => (
            "Sprawdź aktualizacje ponownie i zatwierdź wydanie.",
            "Check for updates again and confirm the release.",
        ),
        "LR_UPDATE_VERSION_MISMATCH" => (
            "Lightroom używa innej wersji wtyczki niż program Preview Generator. Przeładuj wtyczkę w Menedżerze wtyczek lub uruchom Lightroom ponownie, a następnie sprawdź aktualizacje.",
            "Lightroom is using a different plug-in version than the Preview Generator worker. Reload the plug-in in Plug-in Manager or restart Lightroom, then check for updates again.",
        ),
        "LR_SELECTION_DAMAGED" => (
            "Spis zestawu jest uszkodzony. Zachowaj poprzedni folder i wygeneruj podglądy w nowym, pustym miejscu.",
            "The manifest is damaged. Keep the existing folder and generate previews in a new empty destination.",
        ),
        "LR_UPDATE_CONFIG" => (
            "Brakuje ustawień aktualizacji lub są uszkodzone. Zainstaluj ponownie wtyczkę z wydania na GitHubie.",
            "Update settings are missing or damaged. Reinstall the plug-in from its GitHub release.",
        ),
        "LR_UPDATE_COMPONENT_MISSING" => (
            "Brakuje plików aktualizatora. Zamknij Lightroom i zainstaluj pełną wersję z GitHuba.",
            "Update files are missing. Close Lightroom and reinstall the full release from GitHub.",
        ),
        "LR_UPDATE_START" => (
            "Windows nie uruchomił aktualizatora. Pobierz instalator z GitHuba. Pozostaw zabezpieczenia włączone.",
            "Windows could not start the updater. Download the installer from GitHub and leave security settings enabled.",
        ),
        "LR_UPDATE_TIMEOUT" => (
            "Aktualizator nie odpowiedział na czas. Sprawdź połączenie z internetem i ponów próbę.",
            "The updater timed out. Check your internet connection and try again.",
        ),
        "LR_UPDATE_EXIT" => (
            "Moduł aktualizacji zakończył pracę z błędem. Pobierz pełny pakiet z GitHuba i ponów instalację.",
            "The updater exited with an error. Download the full package from GitHub and reinstall.",
        ),
        "LR_UPDATE_RESPONSE" => (
            "Nie można odczytać odpowiedzi aktualizatora. Sprawdź instalację i pobierz wydanie z GitHuba.",
            "The updater returned an unreadable response. Check your installation and download the release from GitHub.",
        ),
        "LR_WORKER_PANIC" => (
            "Przetwarzanie przerwane. Sprawdź spójność plików i ponów.",
            "Processing stopped. Check the files and retry.",
        ),
        _ => (
            "Sprawdź dostępność oryginałów i folderu docelowego, potem ponów.",
            "Check the source files and destination folder, then retry.",
        ),
    };
    Reply {
        status: "ERROR".into(),
        extra_line: None,
        code: code.into(),
        message: if en { eng } else { pl }.into(),
        output: None,
        report: None,
        release: None,
        client_event_id: None,
    }
}
fn absolute(path: &Path) -> bool {
    path.is_absolute()
        && matches!(path.components().next(),Some(Component::Prefix(p)) if matches!(p.kind(),Prefix::Disk(_)|Prefix::UNC(_,_)|Prefix::VerbatimDisk(_)|Prefix::VerbatimUNC(_,_)))
        && !path.components().any(|c| matches!(c, Component::ParentDir))
        && !path.to_string_lossy().contains(char::is_control)
}
fn code_from(description: &str) -> &str {
    description
        .split(|c: char| !(c.is_ascii_uppercase() || c.is_ascii_digit() || c == '_'))
        .find(|s| s.starts_with("LR_") || s.starts_with("KADR_"))
        .unwrap_or("LR_ENGINE_FAILED")
}
fn valid_hash(value: &str) -> bool {
    value.len() == 64 && value.bytes().all(|c| c.is_ascii_hexdigit())
}

fn valid_version(value: &str) -> bool {
    let mut parts = value.split('.');
    (0..3).all(|_| {
        parts.next().is_some_and(|part| {
            !part.is_empty()
                && (part.len() == 1 || !part.starts_with('0'))
                && part.bytes().all(|byte| byte.is_ascii_digit())
                && part.parse::<i32>().is_ok()
        })
    }) && parts.next().is_none()
}

// Only skip PowerShell for the offline template. Repository channels use no feed URL.
fn channel_disabled(config: &serde_json::Value) -> bool {
    config
        .get("feedUrl")
        .is_some_and(serde_json::Value::is_null)
        && config
            .get("githubRepository")
            .is_none_or(serde_json::Value::is_null)
        && config
            .get("deliveryMode")
            .is_none_or(|mode| mode == "install")
        && ["manifestSignerSha256", "installerSignerSha256"]
            .iter()
            .all(|key| {
                config
                    .get(*key)
                    .and_then(|v| v.as_array())
                    .is_some_and(Vec::is_empty)
            })
}

fn review_reply(review: engine::SourceReview, en: bool) -> Reply {
    let mut parts = Vec::new();
    for (pl, english, items) in [
        ("Dodane", "Added", review.added),
        ("Brakujące", "Missing", review.missing),
        ("Zmienione", "Changed", review.modified),
    ] {
        if items.is_empty() {
            continue;
        }
        let label = if en { english } else { pl };
        let names = items
            .iter()
            .take(3)
            .map(String::as_str)
            .collect::<Vec<_>>()
            .join(", ");
        let more = if items.len() > 3 { "…" } else { "" };
        parts.push(format!("{label} ({}) — {names}{more}", items.len()));
    }
    Reply {
        status: "REVIEW".into(),
        code: "LR_SOURCE_REVIEW".into(),
        message: parts.join("  ·  "),
        extra_line: Some(review.token),
        output: None,
        report: None,
        release: None,
        client_event_id: None,
    }
}

// An optional versioned line keeps the first five fields readable by older clients.
fn counts_line(s: &engine::Summary) -> Option<String> {
    let c = s.counts.as_ref()?;
    let number = |n: Option<usize>| n.map_or_else(|| "-".into(), |v| v.to_string());
    let stars = (c.ratings_unknown < c.all).then_some(c.stars);
    Some(format!(
        "COUNTS_V1 {} {} {} {} {} {} {} {} {} {}",
        s.total,
        s.generated,
        s.skipped,
        s.quality,
        c.all,
        number(c.ai),
        number(stars),
        number(c.picked),
        number(c.rejected),
        c.unmarked
    ))
}

fn run(j: &Job, base: &Path, metrics: &Metrics, communication: &CommunicationErrors) -> Reply {
    let en = j.lang == "en";
    if j.version != 1 || !matches!(j.lang.as_str(), "en" | "pl") {
        return error("LR_JOB_FORMAT", en);
    }
    let source_export = j.mode == "source_folder";
    let folder_export = j.mode == "folder_export";
    if let Some(value) = j.source_guard.as_deref()
        && (!matches!(
            j.mode.as_str(),
            "source_folder" | "generate" | "ratings" | "replace"
        ) || (value != "check" && (j.mode == "ratings" || !valid_hash(value))))
    {
        return error("LR_JOB_FORMAT", en);
    }
    if (source_export && (j.destination.is_some() || j.release.is_some()))
        || (!source_export && (j.preview_directory.is_some() || j.full_snapshot.is_some()))
        || (!(source_export || folder_export) && j.ai_source.is_some())
    {
        return error("LR_JOB_FORMAT", en);
    }
    match j.mode.as_str() {
        "open_folder" => {
            if j.destination.is_some()
                || j.quality.is_some()
                || j.release.is_some()
                || !j.photos.is_empty()
            {
                return error("LR_JOB_FORMAT", en);
            }
            return open_folder::run(j.folder.as_deref(), en, communication);
        }
        "check" | "install" => {
            if j.mode == "install" && !j.release.as_deref().is_some_and(valid_hash) {
                return error("LR_UPDATE_RELEASE", en);
            }
            if j.mode == "check" && j.release.is_some() {
                return error("LR_JOB_FORMAT", en);
            }
            return updater::run(j);
        }
        "generate" | "ratings" | "replace" | "export" | "folder_export" | "source_folder" => {}
        _ => return error("LR_JOB_FORMAT", en),
    }
    let Some(source) = j.folder.as_deref().filter(|p| absolute(p)) else {
        return error("LR_JOB_FORMAT", en);
    };
    let export = j.mode == "export";
    let annotated = folder_export || source_export;
    if export && (j.destination.is_some() || j.release.is_some()) {
        return error("LR_JOB_FORMAT", en);
    }
    if j.destination.as_deref().is_some_and(|p| !absolute(p)) {
        return error("LR_JOB_FORMAT", en);
    }
    if folder_export && (j.destination.is_none() || j.release.is_some()) {
        return error("LR_JOB_FORMAT", en);
    }
    if (!source_export && j.photos.is_empty()) || j.photos.len() > 50000 {
        return error("LR_JOB_SELECTION", en);
    }
    let mut seen = HashSet::new();
    let mut ratings = BTreeMap::new();
    let mut annotations = BTreeMap::new();
    for photo in &j.photos {
        if photo.rating.is_some_and(|rating| rating > 5)
            || photo.flag.is_some_and(|flag| !(-1..=1).contains(&flag))
            || (export && !photo.selected)
            || (!annotated
                && (photo.rating.is_none()
                    || (export && photo.flag.is_some())
                    || photo.ai.is_some()
                    || photo.rendered_name.is_some()))
            || (annotated && (source_export || !photo.selected) && photo.rendered_name.is_some())
            || photo.name.is_empty()
            || photo.name.contains(['\\', '/', ':'])
            || photo.name.contains(char::is_control)
            || !engine::supported_source(Path::new(&photo.name))
            || !seen.insert(photo.name.to_lowercase())
        {
            return error("LR_JOB_SELECTION", en);
        }
        if annotated {
            annotations.insert(
                photo.name.clone(),
                engine::Annotation {
                    rating: photo.rating,
                    selected: photo.selected,
                    flag: photo.flag,
                    ai: photo.ai,
                    rendered_name: photo.rendered_name.clone(),
                },
            );
        } else if let Some(rating) = photo.rating {
            ratings.insert(
                photo.name.clone(),
                engine::CatalogMark {
                    rating,
                    selected: photo.selected,
                    flag: photo.flag,
                },
            );
        }
    }
    let progress = base.with_extension("progress");
    let mut channel = job_channel::ProgressFile::new(&progress, communication);
    let observer = |p: engine::Progress| {
        metrics.progress(&p);
        channel.publish(p.processed, p.total);
    };
    if annotated {
        metrics.selection(
            j.photos.iter().filter(|photo| photo.selected).count(),
            j.photos
                .iter()
                .filter(|photo| photo.flag == Some(-1))
                .count(),
            j.photos.iter().filter(|photo| photo.ai.is_some()).count(),
        );
    }
    let result =
        job_channel::watch_cancel(&base.with_extension("cancel"), communication, |cancel| {
            let result = if source_export {
                engine::source_folder_export(
                    engine::SourceFolderRequest {
                        source_guard: Some(j.source_guard.as_deref().unwrap_or("check")),
                        folder: source,
                        preview_directory: j.preview_directory.as_deref(),
                        quality: j.quality.unwrap_or(80),
                        full_snapshot: j.full_snapshot.unwrap_or(false),
                        photos: annotations,
                        ai_source: j.ai_source,
                    },
                    cancel,
                    metrics,
                    observer,
                )
            } else if let Some(destination) = j.destination.as_deref().filter(|_| folder_export) {
                engine::folder_export(
                    engine::FolderExportRequest {
                        folder: source,
                        destination,
                        quality: j.quality.unwrap_or(80),
                        photos: annotations,
                        ai_source: j.ai_source,
                    },
                    cancel,
                    metrics,
                    observer,
                )
            } else {
                engine::lightroom_observed(
                    engine::LightroomRequest {
                        source_guard: j.source_guard.as_deref(),
                        folder: source,
                        destination: j.destination.as_deref(),
                        quality: j.quality.unwrap_or(80),
                        ratings: &ratings,
                        mode: &j.mode,
                    },
                    cancel,
                    metrics,
                    observer,
                )
            };
            (result, cancel.load(Ordering::Relaxed))
        });
    drop(channel);
    let s = match result {
        Ok((Ok(summary), _)) => summary,
        Ok((Err(message), requested)) => {
            if let Some(code) = metrics.terminal_error() {
                return error(code, en);
            }
            let code = code_from(&message);
            return error(
                if requested && code == "KADR_WORKER_UNAVAILABLE" {
                    "LR_JOB_CANCELLED"
                } else {
                    code
                },
                en,
            );
        }
        Err(cause) => {
            communication.record_step("LR_CANCEL_MONITOR_START", "cancel", "monitor", &cause);
            return error("LR_CANCEL_MONITOR_START", en);
        }
    };
    metrics.summary(&s);
    if s.cancelled && metrics.terminal_error().is_none() {
        return error("LR_JOB_CANCELLED", en);
    }
    if let Some(review) = s.review {
        return review_reply(review, en);
    }
    let failed = s.failed != 0
        || !s.errors.is_empty()
        || s.total == 0
        || s.available_output.is_none()
        || ((export || folder_export) && s.total != j.photos.len())
        || ((export || annotated) && s.generated + s.skipped != s.total);
    if !s.failed_files.is_empty() {
        let code = "LR_JOB_FAILED_LIST_WRITE_FAILED";
        match File::create_new(base.with_extension("failed")) {
            Ok(mut file) => {
                for name in &s.failed_files {
                    if let Some(leaf) = Path::new(name).file_name()
                        && let Err(error) = writeln!(file, "{}", one_line(&leaf.to_string_lossy()))
                    {
                        communication.record_step(code, "failure_list", "write", &error);
                    }
                }
            }
            Err(error) => communication.record_step(code, "failure_list", "create", &error),
        }
    }
    if failed && let Some(code) = metrics.destination_error() {
        let mut reply = error(code, en);
        if code == "LR_OUTPUT_UNVERIFIED" && s.failed > 0 {
            reply.message = if en {
                format!(
                    "Could not verify {} of {} WebP previews. Check the original file list and run the export again.",
                    s.failed, s.total
                )
            } else {
                format!(
                    "Nie udało się potwierdzić {} z {} podglądów WebP. Sprawdź listę oryginałów i ponów eksport.",
                    s.failed, s.total
                )
            };
        }
        return reply;
    }
    let message = match (failed, en, j.mode.as_str()) {
        (false, true, "ratings") => format!(
            "Ratings refreshed: {}. WebP files unchanged.",
            ratings.len()
        ),
        (false, false, "ratings") => format!(
            "Liczba odświeżonych ocen: {}. Pliki WebP bez zmian.",
            ratings.len()
        ),
        (false, true, "replace") => format!(
            "Saved selection replaced. Previews created: {}. Up to date: {}.",
            s.generated, s.skipped
        ),
        (false, false, "replace") => format!(
            "Zastąpiono selekcję. Utworzono: {}. Aktualne: {}.",
            s.generated, s.skipped
        ),
        (true, true, _) => format!(
            "{} failed. Check the report and run again. The selection was not updated.",
            s.failed
        ),
        (true, false, _) => format!(
            "Błędy: {}. Sprawdź raport i ponów generowanie. Nie zmieniono selekcji.",
            s.failed
        ),
        (false, true, "export" | "folder_export" | "source_folder") => format!(
            "Previews: {}. Created: {}. Up to date: {}. Quality: {}. Verified: {}.",
            s.total, s.generated, s.skipped, s.quality, s.total
        ),
        (false, false, "export" | "folder_export" | "source_folder") => format!(
            "Podglądy: {}. Utworzono: {}. Aktualne: {}. Jakość: {}. Sprawdzono: {}.",
            s.total, s.generated, s.skipped, s.quality, s.total
        ),
        (_, true, _) => format!(
            "Previews: {}. Created: {}. Up to date: {}. Quality: {}.",
            s.total, s.generated, s.skipped, s.quality
        ),
        _ => format!(
            "Podglądy: {}. Utworzono: {}. Aktualne: {}. Jakość: {}.",
            s.total, s.generated, s.skipped, s.quality
        ),
    };
    Reply {
        status: if failed { "ERROR" } else { "OK" }.into(),
        extra_line: if failed { None } else { counts_line(&s) },
        code: if failed {
            "LR_JOB_INCOMPLETE"
        } else {
            "LR_JOB_DONE"
        }
        .into(),
        message,
        output: (!failed).then(|| {
            if s.output_dir.ends_with(".kadrproof-previews/webp") {
                s.output_dir.parent().unwrap().to_path_buf()
            } else {
                s.output_dir
            }
        }),
        report: s.report_path,
        release: None,
        client_event_id: None,
    }
}

fn valid_id(id: &str) -> bool {
    id.len() == 36
        && id.bytes().enumerate().all(|(i, b)| {
            if matches!(i, 8 | 13 | 18 | 23) {
                b == b'-'
            } else {
                b.is_ascii_hexdigit()
            }
        })
}
fn read_job(path: &Path, communication: &CommunicationErrors) -> io::Result<Vec<u8>> {
    let record = |operation, error: &io::Error| {
        communication.record_step("LR_JOB_READ_FAILED", "job", operation, error);
    };
    let mut f = File::options()
        .read(true)
        .share_mode(0)
        .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
        .open(path)
        .inspect_err(|error| record("open", error))?;
    let m = f
        .metadata()
        .inspect_err(|error| record("validate", error))?;
    if !m.is_file()
        || m.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0
        || m.len() > 8 * 1024 * 1024
    {
        let error = io::ErrorKind::InvalidData.into();
        record("validate", &error);
        return Err(error);
    }
    let mut bytes = Vec::new();
    f.read_to_end(&mut bytes)
        .inspect_err(|error| record("read", error))?;
    drop(f);
    fs::remove_file(path).inspect_err(|error| record("remove", error))?;
    Ok(bytes)
}
fn one_line(s: &str) -> String {
    s.replace(char::is_control, " ")
}
fn bridge(id: &str, direct: Option<(Job, &str)>) -> io::Result<bool> {
    let started = Instant::now();
    let metrics = Metrics::default();
    let communication = CommunicationErrors::default();
    let base = std::env::temp_dir().join(format!("preview-{id}"));
    let result = base.with_extension("result");
    // Reserve the result before starting the update so another invocation with this ID cannot run it twice.
    let mut f = File::create_new(&result).inspect_err(|error| {
        let en = direct.as_ref().is_some_and(|(job, _)| job.lang == "en");
        diagnostics::write_transport(
            id,
            "LR_RESULT_RESERVE_FAILED",
            en,
            started.elapsed(),
            "create",
            error,
        );
    })?;
    let direct_update = direct.is_some();
    let (input, version_mismatch) = match direct {
        Some((job, version)) => (Ok(job), version != env!("CARGO_PKG_VERSION")),
        None => (
            metrics
                .measure("read_job", || {
                    read_job(&base.with_extension("json"), &communication)
                })
                .map_err(|_| "LR_JOB_READ_FAILED")
                .and_then(|b| {
                    metrics
                        .measure("parse_job", || serde_json::from_slice::<Job>(&b))
                        .inspect_err(|_| {
                            communication.record_step(
                                "LR_JOB_FORMAT",
                                "job",
                                "parse",
                                &io::ErrorKind::InvalidData.into(),
                            )
                        })
                        .map_err(|_| "LR_JOB_FORMAT")
                }),
            false,
        ),
    };
    let job = input.as_ref().ok();
    let mode = job
        .map(|j| j.mode.as_str())
        .filter(|mode| {
            matches!(
                *mode,
                "generate"
                    | "replace"
                    | "ratings"
                    | "export"
                    | "folder_export"
                    | "source_folder"
                    | "open_folder"
                    | "install"
                    | "check"
            )
        })
        .unwrap_or("parse");
    let requested = job.map_or(0, |job| job.photos.len());
    let mut running = if version_mismatch || matches!(mode, "parse" | "install" | "check") {
        None
    } else {
        diagnostics::Running::start(id)
            .map_err(|error| {
                communication.record("LR_LOG_SNAPSHOT_START", &error);
            })
            .ok()
    };
    let mut reply = match &input {
        Err(code) => error(code, false),
        Ok(j) if version_mismatch => error("LR_UPDATE_VERSION_MISMATCH", j.lang == "en"),
        Ok(j) => {
            let started = Instant::now();
            let work = || {
                std::panic::catch_unwind(|| run(j, &base, &metrics, &communication))
                    .unwrap_or_else(|_| error("LR_WORKER_PANIC", j.lang == "en"))
            };
            let reply = if let Some(live) = &mut running {
                diagnostics::observe(live, id, mode, requested, &metrics, &communication, work)
            } else {
                work()
            };
            metrics.record("run_job", started.elapsed(), reply.status == "ERROR");
            reply
        }
    };
    let failed = reply.status == "ERROR";
    // Lua logs the review under the same ID. Reserve the create-new report for the final outcome.
    let reviewing = reply.status == "REVIEW";
    let incident = if reviewing {
        None
    } else {
        match diagnostics::write_job(
            id,
            &reply,
            mode,
            started.elapsed(),
            metrics.finish(requested),
            communication,
        ) {
            Ok(path) => Some(path),
            Err(failure) => {
                // The very log we would normally write is unavailable. Use the
                // existing response channel without replacing the export error.
                if failed && !direct_update && reply.code != "LR_JOB_CANCELLED" {
                    let en = job.is_some_and(|job| job.lang == "en");
                    let hint = if en {
                        "Could not save the log. Check your Windows profile."
                    } else {
                        "Nie zapisano dziennika. Sprawdź dostęp do profilu Windows."
                    };
                    let native = failure
                        .error
                        .raw_os_error()
                        .map(|n| format!(" / Win32 {n}"))
                        .unwrap_or_default();
                    reply
                        .message
                        .push_str(&format!(" {hint} [{}{native}]", failure.code));
                }
                None
            }
        }
    };
    if let Some(live) = running
        && (reviewing || incident.is_some())
    {
        live.finish(id);
    }
    if failed {
        if reply.report.is_none() {
            reply.report = incident;
        }
        if !direct_update {
            reply
                .message
                .push_str(&format!(" [{} / {}]", reply.code, id));
        }
    }
    let path =
        |p: Option<PathBuf>| p.map_or_else(String::new, |path| one_line(&path.to_string_lossy()));
    let mut lines = vec![
        reply.status,
        reply.code,
        one_line(&reply.message),
        path(reply.output),
        path(reply.report),
    ];
    if lines[0] == "UPDATE"
        && let Some(release) = reply.release
    {
        lines.push(release);
    }
    if let Some(line) = reply.extra_line {
        lines.push(line);
    }
    writeln!(f, "{}", lines.join("\n")).inspect_err(|error| {
        let en = job.is_some_and(|job| job.lang == "en");
        diagnostics::write_transport(
            id,
            "LR_RESULT_WRITE_FAILED",
            en,
            started.elapsed(),
            "write",
            error,
        );
    })?;
    Ok(!failed)
}

fn call(args: &[&str]) -> io::Result<bool> {
    let (id, mode, lang, version, release) = match *args {
        ["--job", id] if valid_id(id) => return bridge(id, None),
        ["--diagnostics", id] if valid_id(id) => return diagnostics::report::export(id),
        ["--check", id, lang, version] => (id, "check", lang, version, None),
        ["--install", id, lang, version, release] if valid_hash(release) => {
            (id, "install", lang, version, Some(release.to_owned()))
        }
        _ => return Err(io::Error::other("LR_JOB_FORMAT")),
    };
    if !valid_id(id) || !matches!(lang, "pl" | "en") || !valid_version(version) {
        return Err(io::Error::other("LR_JOB_FORMAT"));
    }
    let job = Job {
        version: 1,
        lang: lang.into(),
        mode: mode.into(),
        folder: None,
        destination: None,
        preview_directory: None,
        full_snapshot: None,
        source_guard: None,
        ai_source: None,
        quality: None,
        photos: Vec::new(),
        release,
    };
    bridge(id, Some((job, version)))
}

fn main() {
    let args: Vec<_> = std::env::args_os().skip(1).collect();
    let args: Option<Vec<_>> = args.iter().map(|arg| arg.to_str()).collect();
    let result = match args.as_deref().map(call) {
        Some(Ok(true)) => 0,
        Some(Ok(false)) => 1,
        _ => 2,
    };
    std::process::exit(result);
}

#[cfg(test)]
mod channel_tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn only_empty_template_is_offline() {
        let template =
            json!({"feedUrl": null, "manifestSignerSha256": [], "installerSignerSha256": []});
        assert!(channel_disabled(&template));
        let mut repo = template.clone();
        repo["githubRepository"] = json!("owner/repo");
        assert!(!channel_disabled(&repo));
        let mut download = template.clone();
        download["deliveryMode"] = json!("download");
        assert!(!channel_disabled(&download));
        download["feedUrl"] = json!("https://example.invalid/latest.p7m");
        assert!(!channel_disabled(&download));
    }

    #[test]
    fn update_forwards_verified_download_location() {
        let data = json!({"status":"OK", "code":"LR_UPDATE_DOWNLOADED","message":"Saved", "output":"downloads"});
        let reply: Reply = serde_json::from_value(data).unwrap();
        assert_eq!(reply.output, Some(PathBuf::from("downloads")));
    }
}
