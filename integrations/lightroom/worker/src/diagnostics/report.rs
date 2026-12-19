//! Local, opt-in support snapshot. Neither log bodies nor arbitrary paths are
//! forwarded. A damaged or busy log must not hide the rest of the evidence.
use super::{COMPONENT, MAX_RECORD_BYTES, discard, lock, log_directory, make_directory, valid_id};
use serde_json::{Value, json};
use std::fs::{self, File};
use std::io::{self, Read, Write};
use std::os::windows::fs::{MetadataExt, OpenOptionsExt};
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};
use windows_sys::Win32::Foundation::{GENERIC_READ, GENERIC_WRITE};
use windows_sys::Win32::Storage::FileSystem::{
    DELETE, FILE_ATTRIBUTE_REPARSE_POINT, FILE_FLAG_OPEN_REPARSE_POINT, FILE_SHARE_DELETE,
    FILE_SHARE_READ, FILE_SHARE_WRITE,
};

const SCHEMA: &str = "preview-generator-diagnostics-v1";
const MAX_REPORT: usize = 4 * 1024 * 1024;
const KEEP: usize = 6;
const LIGHTROOM: &str = "PreviewGeneratorLightroom";

fn read_bounded(path: &Path, limit: u64, for_cleanup: bool) -> io::Result<(File, Vec<u8>)> {
    let (access, share) = if for_cleanup {
        (GENERIC_READ | DELETE, FILE_SHARE_READ)
    } else {
        (
            GENERIC_READ,
            FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
        )
    };
    let file = File::options()
        .read(true)
        .access_mode(access)
        .share_mode(share)
        .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
        .open(path)?;
    let metadata = file.metadata()?;
    if !metadata.is_file()
        || metadata.len() > limit
        || metadata.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0
    {
        return Err(io::ErrorKind::InvalidData.into());
    }
    let mut bytes = Vec::new();
    (&file).take(limit + 1).read_to_end(&mut bytes)?;
    if bytes.len() as u64 > limit {
        return Err(io::ErrorKind::InvalidData.into());
    }
    Ok((file, bytes))
}

fn code(value: &str) -> bool {
    value.len() <= 96
        && (value == "OK" || value.starts_with("LR_") || value.starts_with("KADR_"))
        && value
            .bytes()
            .all(|b| b.is_ascii_uppercase() || b.is_ascii_digit() || b == b'_')
}

fn phase(key: &str) -> bool {
    matches!(
        key,
        "parse"
            | "check"
            | "install"
            | "generate"
            | "ratings"
            | "replace"
            | "export"
            | "folder_export"
            | "source_folder"
            | "open_folder"
            | "catalog"
            | "progress"
            | "render"
            | "retry"
            | "statistics"
            | "updates"
            | "worker"
            | "diagnostics"
            | "unknown"
            | "session"
            | "output"
            | "scan"
            | "lightroom"
            | "read"
            | "decode"
            | "publish"
            | "create_staging"
            | "create_staged"
            | "write_staged"
            | "flush_staged"
            | "finish_staged"
            | "discard_staged"
            | "verify_staged_manifest"
            | "read_job"
            | "parse_job"
            | "run_job"
            | "inspect_sources"
            | "inspect_rendered"
            | "inspect_existing_webp"
            | "open_source_folder"
            | "read_attributes"
            | "read_source"
            | "read_manifest"
            | "generate_webp"
            | "write_webp"
            | "write_manifest"
            | "publish_set"
            | "verify_manifest"
            | "verify_rendered"
            | "verify_set"
            | "verify_folder"
            | "verify_sources"
            | "verify_webp"
            | "create_temporary"
            | "write_temporary"
            | "flush_temporary"
            | "reopen_temporary"
            | "identify_temporary"
            | "verify_temporary"
            | "retry_without_writer"
            | "rename_output"
            | "finish_output"
            | "track_output"
            | "rename_output_directory"
            | "index_changed"
            | "index_in_use"
            | "cancel_publication"
            | "read_index_before_publish"
            | "replace_index"
            | "writer_reopened"
            | "writer_pin_failed"
            | "writer_identity_unavailable"
            | "discard_stage"
            | "create_lock"
            | "open_parent"
            | "open_output"
            | "publish_manifest"
            | "publish_directory"
            | "retry_rename"
            | "discard_temporary"
            | "verify_replacement_target"
            | "retry_create"
            | "retry_flush"
            | "retry_track"
    )
}

fn sanitize_publication(input: &Value) -> Value {
    let mut result = json!({});
    for (key, value) in input.as_object().into_iter().flatten() {
        let allowed = match key.as_str() {
            "target" => matches!(value.as_str(), Some("index" | "gallery" | "preview")),
            "outcome" => matches!(
                value.as_str(),
                Some(
                    "preparing"
                        | "published"
                        | "recovered"
                        | "waiting"
                        | "in_use"
                        | "failed"
                        | "changed"
                        | "unverified"
                        | "cancelled"
                )
            ),
            "attempts" | "wait_ms" | "protocol" | "protocol_major" | "protocol_minor"
            | "path_units" => value.is_u64(),
            "native_code" | "last_code" | "delete_probe" | "exclusive_probe" | "protocol_error" => {
                value.is_i64()
            }
            _ => false,
        };
        if allowed {
            result[key] = value.clone();
        }
    }
    result
}

fn sanitize(input: &Value) -> Value {
    let mut out = json!({});
    for (key, value) in input.as_object().into_iter().flatten() {
        let text = value.as_str().unwrap_or_default();
        let allowed = match key.as_str() {
            "component" => matches!(text, COMPONENT | LIGHTROOM),
            "version" => super::super::valid_version(text),
            "event_id" | "client_event_id" | "job_id" => valid_id(text),
            "code" | "cause_code" => code(text),
            "stage" | "operation" => phase(text),
            "status" => matches!(text, "RUNNING" | "OK" | "ERROR" | "UPDATE" | "CANCELLED"),
            "cancelled" | "cancel_requested" => value.is_boolean(),
            "entryStatus" | "diskStatus" | "catalogStatus" | "membershipStatus"
            | "ratingsStatus" | "flagsStatus" | "selectionStatus" => {
                matches!(text, "complete" | "partial" | "unavailable")
            }
            "os_code"
            | "libraw_status"
            | "count"
            | "elapsed_ms"
            | "max_ms"
            | "operations"
            | "failures"
            | "slow_operations"
            | "additional_errors"
            | "last_progress_ms_ago"
            | "unix_time"
            | "requested"
            | "total"
            | "generated"
            | "skipped"
            | "failed"
            | "unprocessed"
            | "quality"
            | "selected"
            | "rejected"
            | "ai_known"
            | "decode_workers"
            | "verify_workers"
            | "exported"
            | "entryCount"
            | "fileCount"
            | "folderCount"
            | "originalCount"
            | "rawCount"
            | "jpegCount"
            | "xmpCount"
            | "otherCount"
            | "catalogCount"
            | "pickedCount"
            | "rejectedCount"
            | "ratedCount"
            | "selectedCount"
            | "selectedRatedCount"
            | "selectedVirtualCount"
            | "selectedUnknownCount"
            | "processed"
            | "idleMs"
            | "exitCode" => value.is_i64() || value.is_u64(),
            _ => false,
        };
        if allowed {
            out[key] = value.clone();
        }
    }
    out
}

fn sanitize_counts(input: &Value) -> Value {
    let mut counts = sanitize(input);
    for key in [
        "renditionCount",
        "renditionRows",
        "sessionPhotoCount",
        "skipRenderCount",
        "dialogSelectedCount",
        "activeSelectedCount",
        "sourceMode",
        "sourceDestination",
        "collisionRename",
        "useSubfolder",
        "originalFormat",
        "filterPresent",
        "snapshotMatched",
        "selectionRecovered",
        "exportFailed",
    ] {
        if let Some(value) = input[key]
            .as_u64()
            .filter(|value| *value <= i32::MAX as u64)
        {
            counts[key] = value.into();
        }
    }
    counts
}

fn lightroom_version(value: &str) -> bool {
    let parts = value.split('.');
    value == "unknown"
        || (value.len() <= 32
            && (2..=4).contains(&parts.clone().count())
            && parts
                .into_iter()
                .all(|part| !part.is_empty() && part.bytes().all(|byte| byte.is_ascii_digit())))
}

fn add_lightroom_counts(input: &Value, counts: &mut Value) {
    for (keys, max) in [
        (
            &[
                "sourcePathLength",
                "targetPathLength",
                "sourceDepth",
                "targetDepth",
                "sdkLine",
            ][..],
            i32::MAX as u64,
        ),
        (
            &[
                "sourceUnc",
                "targetUnc",
                "sourceNonAscii",
                "targetNonAscii",
                "sourceDrive",
                "targetDrive",
                "defaultPreviewFolder",
                "sdkException",
            ][..],
            1,
        ),
    ] {
        for key in keys {
            if let Some(value) = input[*key].as_u64().filter(|value| *value <= max) {
                counts[*key] = value.into();
            }
        }
    }
    if let Some(reason) = input["sdkReason"]
        .as_u64()
        .filter(|reason| (1..=7).contains(reason))
    {
        counts["sdkReason"] = reason.into();
    }
}

fn event(raw: &[u8], id: Option<&str>) -> Option<Value> {
    let source: Value = serde_json::from_slice(raw).ok()?;
    let mut row = sanitize(&source);
    row["unix_time"].as_u64()?;
    match id {
        Some(id)
            if row["component"] == COMPONENT && row["job_id"] == id && row["event_id"] == id => {}
        // The 0.1.1 update client wrote only a job ID and a null event ID.
        Some(id)
            if row["component"] == COMPONENT
                && row["job_id"] == id
                && source.get("event_id") == Some(&Value::Null)
                && row["version"] == "0.1.1"
                && row["stage"] == "check"
                && row["code"] == "LR_UPDATE_CLIENT" =>
        {
            row["status"] = "ERROR".into();
        }
        None if row["component"] == LIGHTROOM && row["code"].is_string() => {}
        _ => return None,
    }
    if source["counts"].is_object() {
        row["counts"] = sanitize_counts(&source["counts"]);
        if id.is_none() {
            add_lightroom_counts(&source["counts"], &mut row["counts"]);
            if row["stage"] == "worker"
                && let Some(duration) = source["counts"]["previousWorkerLogMs"]
                    .as_u64()
                    .filter(|value| *value <= i32::MAX as u64)
            {
                row["counts"]["previousWorkerLogMs"] = duration.into();
            }
        }
    }
    if id.is_none()
        && let Some(version) = source["lightroom_version"]
            .as_str()
            .filter(|version| lightroom_version(version))
    {
        row["lightroom_version"] = version.into();
    }
    if source["statuses"].is_object() {
        row["statuses"] = sanitize(&source["statuses"]);
    }
    if let Some(errors) = source["errors"].as_array() {
        row["errors"] = Value::Array(errors.iter().take(8).map(sanitize).collect());
    }
    if source["publication"].is_object() {
        row["publication"] = sanitize_publication(&source["publication"]);
    }
    for field in ["phases", "active_ms", "communication_errors"] {
        for (key, value) in source[field].as_object().into_iter().flatten() {
            if field == "phases" && phase(key) {
                row[field][key] = sanitize(value);
            } else if (field == "active_ms" && phase(key) && value.is_u64())
                || (field == "communication_errors"
                    && code(key)
                    && (value.is_i64() || value.is_null()))
            {
                row[field][key] = value.clone();
            }
        }
    }
    Some(row)
}

type Guidance = (&'static str, &'static str);

fn sdk_guidance(reason: u64) -> Option<Guidance> {
    Some(match reason {
        1 => (
            "Przerwanie lub anulowanie operacji.",
            "Otwórz ponownie okno Eksport i spróbuj jeszcze raz.",
        ),
        2 => (
            "Odmowa dostępu.",
            "Sprawdź uprawnienia do odczytu oryginałów i zapisu w folderze docelowym.",
        ),
        3 => (
            "Wykryto blokadę pliku lub folderu.",
            "Zamknij inne zadania korzystające z tego folderu i ponów eksport.",
        ),
        4 => (
            "Brakuje pliku lub folderu.",
            "Sprawdź, czy oryginały i folder docelowy są dostępne w Lightroomie.",
        ),
        5 => (
            "Przekroczono czas oczekiwania.",
            "Sprawdź połączenie z dyskiem i ponów eksport, gdy będzie dostępny.",
        ),
        6 => (
            "Lightroom odrzucił argument przekazany do SDK.",
            "Otwórz ponownie okno Eksport i sprawdź ustawienia eksportu.",
        ),
        7 => (
            "Inny błąd SDK.",
            "Otwórz ponownie okno Eksport. Jeśli błąd się powtórzy, przekaż raport do pomocy technicznej.",
        ),
        _ => return None,
    })
}

fn lightroom_error(row: &Value) -> Value {
    let (explanation, mut next_step) = match row["code"].as_str().unwrap_or_default() {
        "LR_SELECTION_EMPTY" => (
            "Lightroom przekazał pustą sesję eksportu.",
            "Zaznacz oryginały z jednego folderu i ponownie otwórz okno Eksport.",
        ),
        "LR_EXPORT_SOURCE_UNVERIFIED" => (
            "Nie udało się potwierdzić folderu oryginałów w bieżącym katalogu Lightrooma.",
            "Otwórz Eksport, wybierz Preview Generator i kliknij „Odśwież”. Poczekaj na liczniki przed eksportem.",
        ),
        "LR_EXPORT_SOURCE_FILTERED" => (
            "Włączony filtr eksportu uniemożliwia ponowne potwierdzenie źródła.",
            "Sprawdź filtry w oknie Eksport i ponów próbę.",
        ),
        "LR_EXPORT_SOURCE_NO_ACTIVE" => (
            "Lightroom nie wskazał aktywnego zdjęcia.",
            "Kliknij jeden oryginał w Bibliotece i otwórz ponownie okno Eksport.",
        ),
        "LR_EXPORT_SOURCE_SELECTION_INCOMPLETE" => (
            "Lightroom nie przekazał pełnego zaznaczenia zdjęć.",
            "Zaznacz ponownie oryginały z jednego folderu i ponów eksport.",
        ),
        "LR_EXPORT_SKIP_RENDER_FAILED" => (
            "Lightroom nie potwierdził pominięcia renderowania wszystkich zdjęć.",
            "Otwórz ponownie okno Eksport i spróbuj jeszcze raz.",
        ),
        "LR_EXPORT_PROGRESS_UNAVAILABLE" => (
            "Lightroom nie uruchomił paska postępu eksportu.",
            "Otwórz ponownie okno Eksport i spróbuj jeszcze raz.",
        ),
        "LR_EXPORT_PREVIEW_DIRECTORY_INVALID" => (
            "Nazwa folderu podglądów jest nieprawidłowa.",
            "Użyj domyślnej nazwy .previews-local i ponów eksport.",
        ),
        "LR_EXPORT_FOLDER_PATH_MISMATCH" => (
            "Lightroom zwrócił różne ścieżki folderu źródłowego.",
            "Sprawdź mapowanie dysku i wybierz zdjęcia z jednego folderu.",
        ),
        "LR_EXPORT_OUTPUT_MISSING"
        | "LR_EXPORT_RENDER_PARTIAL"
        | "LR_EXPORT_RENDER_INTERRUPTED"
        | "LR_EXPORT_NO_OUTPUT" => (
            "Lightroom nie zwrócił kompletu wyeksportowanych oryginałów.",
            "Sprawdź dostęp do oryginałów i ponów eksport do nowego folderu.",
        ),
        _ => (
            "Lightroom przerwał eksport.",
            "Sprawdź dostęp do oryginałów i zapisu w folderze docelowym, a następnie ponów eksport.",
        ),
    };
    let mut error = row.clone();
    if let Some((reason, hint)) = row["counts"]["sdkReason"].as_u64().and_then(sdk_guidance) {
        error["sdk_reason"] = reason.into();
        next_step = hint;
    }
    error["explanation"] = explanation.into();
    error["next_step"] = next_step.into();
    error
}

fn windows_guidance(code: i64) -> Option<Guidance> {
    Some(match code {
        2 | 3 => (
            "Windows nie znalazł pliku lub folderu.",
            "Sprawdź dostępność oryginałów i folderu docelowego.",
        ),
        5 => (
            "Windows odmówił dostępu do pliku lub folderu.",
            "Sprawdź uprawnienia do tworzenia i zmiany nazw plików w folderze docelowym.",
        ),
        32 | 33 => (
            "Windows zgłosił blokadę pliku.",
            "Zamknij inne zadania używające folderu docelowego i ponów operację.",
        ),
        39 | 112 => (
            "Windows zgłosił brak miejsca na dysku.",
            "Zwolnij miejsce lub sprawdź limit zapisu na dysku docelowym.",
        ),
        123 | 206 => (
            "Windows odrzucił nazwę pliku lub folderu.",
            "Wybierz folder docelowy z krótszą ścieżką i poprawnymi nazwami.",
        ),
        1460 => (
            "Windows przekroczył czas oczekiwania.",
            "Sprawdź połączenie z dyskiem docelowym i ponów operację.",
        ),
        _ => return None,
    })
}

fn worker_guidance(code: &str) -> Option<Guidance> {
    match code {
        "LR_DESTINATION_LOCKED" => windows_guidance(32),
        "LR_DESTINATION_ACCESS_DENIED" => windows_guidance(5),
        "LR_DESTINATION_FULL" => windows_guidance(112),
        "LR_SELECTION_EMPTY" | "LR_SOURCE_EMPTY" => Some((
            "Nie znaleziono obsługiwanych zdjęć w przekazanym zestawie.",
            "Zaznacz dostępne oryginały RAW lub JPEG z jednego folderu i ponów operację.",
        )),
        "LR_DESTINATION_WRITE_FAILED"
        | "LR_SELECTION_WRITE"
        | "KADR_OUTPUT_WRITE"
        | "KADR_REPORT_WRITE" => Some((
            "Moduł nie zapisał wyników.",
            "Sprawdź dostęp do folderu docelowego, uprawnienia do zapisu i wolne miejsce.",
        )),
        "LR_OUTPUT_UNVERIFIED" | "KADR_OUTPUT_VERIFY" | "KADR_MANIFEST_INVALID" => Some((
            "Moduł nie potwierdził kompletności wyników.",
            "Sprawdź dostęp do folderu docelowego i ponów operację w nowym, pustym folderze.",
        )),
        "KADR_SESSION_BUSY" => Some((
            "Inne zadanie używa folderu docelowego.",
            "Poczekaj na jego zakończenie, a następnie ponów operację.",
        )),
        _ => None,
    }
}

fn operation_guidance(row: &Value, error: &Value) -> Option<Guidance> {
    match error["operation"].as_str() {
        Some("index_in_use") => {
            return Some((
                "Podczas podmiany JSON dodatkowa próba dostępu wykryła otwarty indeks.",
                "Po zakończeniu odczytu indeksu ponów eksport. Zachowaj podglądy.",
            ));
        }
        Some("index_changed") => {
            return Some((
                "Indeks zmienił się podczas eksportu. Podmiana została wstrzymana.",
                "Odśwież dane sesji i ponów eksport.",
            ));
        }
        Some("replace_index") => {
            return Some((
                "Windows zablokował podmianę JSON. Nie potwierdzono konfliktu z innym czytelnikiem.",
                "Przekaż raport z tego eksportu i sprawdź możliwość zmiany nazw w folderze.",
            ));
        }
        Some("read_manifest" | "read_index_before_publish" | "verify_replacement_target") => {
            return Some((
                "Nie udało się odczytać lub sprawdzić dotychczasowego indeksu JSON.",
                "Zachowaj folder podglądów. Po zakończeniu zapisów ponów eksport.",
            ));
        }
        Some("rename_output_directory") => {
            return Some((
                "Windows zablokował zmianę nazwy całego folderu z podglądami.",
                "Nie usuwaj folderów. Po zakończeniu innych operacji na folderze ponów eksport. Jeśli problem wróci, przekaż raport.",
            ));
        }
        _ => {}
    }
    let code = error["os_code"].as_i64()?;
    if matches!(code, 32 | 33) {
        match error["operation"].as_str() {
            Some("rename_output")
                if row["phases"]["create_staging"]["operations"]
                    .as_u64()
                    .unwrap_or(0)
                    > 0 =>
            {
                return Some((
                    "Windows zablokował zmianę nazwy pliku w nowym folderze roboczym. Nie wiadomo, co go zablokowało.",
                    "Zaktualizuj wtyczkę do wersji 1.8.9 lub nowszej i ponów eksport. Zachowaj istniejące podglądy.",
                ));
            }
            Some("create_staged" | "write_staged" | "flush_staged" | "finish_staged") => {
                return Some((
                    "Windows zablokował zapis nowego pliku w folderze roboczym.",
                    "Nie usuwaj podglądów. Ponów eksport po zakończeniu innych operacji w tym folderze. Jeśli blokada wróci, przekaż raport.",
                ));
            }
            _ => {}
        }
    }
    windows_guidance(code)
}

fn worker_error(row: &Value) -> Value {
    let (explanation, next_step) = row["errors"]
        .as_array()
        .into_iter()
        .flatten()
        .find_map(|error| operation_guidance(row, error))
        .or_else(|| {
            row["communication_errors"]
                .as_object()
                .into_iter()
                .flat_map(|errors| errors.values())
                .find_map(|value| value.as_i64().and_then(windows_guidance))
        })
        .or_else(|| row["code"].as_str().and_then(worker_guidance))
        .or_else(|| {
            row["errors"].as_array().into_iter().flatten().find_map(|error| {
                error["cause_code"].as_str().and_then(worker_guidance)
                    .or_else(|| error["code"].as_str().and_then(worker_guidance))
            })
        })
        .unwrap_or((
            "Moduł nie dokończył operacji.",
            "Sprawdź dostęp do oryginałów i folderu docelowego. Jeśli błąd się powtórzy, przekaż raport do pomocy technicznej.",
        ));
    json!({
        "job_id":row["job_id"], "unix_time":row["unix_time"], "code":row["code"],
        "errors":row["errors"], "communication_errors":row["communication_errors"],
        "publication":row["publication"],
        "explanation":explanation, "next_step":next_step
    })
}

fn snapshot(dir: &Path, id: &str) -> io::Result<Vec<u8>> {
    let mut events = Vec::new();
    let mut skipped = 0usize;
    let mut files = Vec::new();
    for item in fs::read_dir(dir)?.flatten() {
        let name = item.file_name().to_string_lossy().into_owned();
        let worker = name
            .strip_prefix("job-")
            .or_else(|| name.strip_prefix("running-"))
            .and_then(|s| s.strip_suffix(".json"))
            .filter(|s| valid_id(s));
        let segment = name
            .strip_prefix("lightroom-")
            .and_then(|s| s.strip_suffix(".jsonl"))
            .is_some_and(|s| !s.is_empty() && s.bytes().all(|b| b.is_ascii_digit() || b == b'-'));
        if worker.is_none() && !segment {
            continue;
        }
        if let Ok(meta) = item.metadata()
            && meta.is_file()
            && meta.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT == 0
        {
            files.push((
                meta.last_write_time(),
                item.path(),
                worker.map(str::to_string),
            ));
        }
    }
    files.sort_unstable_by_key(|item| std::cmp::Reverse(item.0));
    skipped += files.len().saturating_sub(300);
    let mut budget = 5 * 1024 * 1024;
    for (_, path, job) in files.into_iter().take(300) {
        let limit = if job.is_some() {
            MAX_RECORD_BYTES
        } else {
            65536
        };
        let Ok((_, bytes)) = read_bounded(&path, limit, false) else {
            skipped += 1;
            continue;
        };
        if bytes.len() > budget {
            skipped += 1;
            continue;
        }
        budget -= bytes.len();
        if let Some(job) = job {
            if let Some(row) = event(&bytes, Some(&job)) {
                events.push(row);
            } else {
                skipped += 1;
            }
        } else {
            for line in bytes.split_inclusive(|b| *b == b'\n') {
                if line.ends_with(b"\n")
                    && let Some(row) = event(line, None)
                {
                    events.push(row);
                } else {
                    skipped += 1;
                }
            }
        }
    }
    events.sort_by_key(|row| row["unix_time"].as_u64());
    let mut budget = MAX_REPORT - 4096;
    let mut kept = 0;
    for row in events.iter().rev() {
        let size = serde_json::to_vec_pretty(row)?.len();
        if size > budget {
            break;
        }
        budget -= size;
        kept += 1;
    }
    skipped += events.len() - kept;
    events.drain(..events.len() - kept);
    let last_worker_error = events
        .iter()
        .rev()
        .find(|row| {
            row["component"] == COMPONENT
                && row["status"] == "ERROR"
                && row["code"] != "LR_JOB_CANCELLED"
        })
        .map(worker_error);
    let last_lightroom_error = events
        .iter()
        .rev()
        .find(|row| {
            row["component"] == LIGHTROOM
                && ((row["stage"] == "export" && row["code"] == "LR_SELECTION_EMPTY")
                    || (matches!(row["stage"].as_str(), Some("export" | "progress"))
                        && row["counts"]["exportFailed"] == 1
                        && row["code"]
                            .as_str()
                            .is_some_and(|code| code.starts_with("LR_"))))
        })
        .map(lightroom_error);
    let mut snapshot = json!({
        "schema":SCHEMA,"report_id":id,"version":env!("CARGO_PKG_VERSION"),
        "unix_time":SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default().as_secs(),
        "platform":std::env::consts::OS,"arch":std::env::consts::ARCH,
        "events":events,"skipped":skipped,"last_worker_error":last_worker_error,
        "last_lightroom_error":last_lightroom_error
    });
    loop {
        let bytes = serde_json::to_vec_pretty(&snapshot)?;
        if bytes.len() <= MAX_REPORT {
            return Ok(bytes);
        }
        let rows = snapshot["events"].as_array_mut().unwrap();
        let cut = rows.len().div_ceil(8);
        rows.drain(..cut);
        skipped += cut;
        snapshot["skipped"] = skipped.into();
    }
}

fn rotate_reports(dir: &Path, current: &Path) -> io::Result<()> {
    let mut reports = Vec::new();
    for item in fs::read_dir(dir)?.flatten() {
        let name = item.file_name();
        let id = name
            .to_str()
            .and_then(|s| s.strip_prefix("diagnostics-"))
            .and_then(|s| s.strip_suffix(".json"))
            .filter(|s| valid_id(s));
        let Some(id) = id else { continue };
        if item.path() == current {
            continue;
        }
        let Ok((file, bytes)) = read_bounded(&item.path(), MAX_REPORT as u64, true) else {
            continue;
        };
        if let Ok(row) = serde_json::from_slice::<Value>(&bytes)
            && row["schema"] == SCHEMA
            && row["report_id"] == id
            && row["events"].is_array()
        {
            reports.push((file.metadata()?.last_write_time(), file));
        }
    }
    reports.sort_by_key(|(time, _)| *time);
    for (_, file) in reports.iter().take(reports.len().saturating_sub(KEEP - 1)) {
        discard(file)?;
    }
    Ok(())
}

fn write_report(id: &str) -> io::Result<PathBuf> {
    let (logs, _guards) = log_directory()?;
    let dir = logs.with_file_name("Reports");
    let _reports = make_directory(&dir)?;
    let _lock = lock(&dir.join(".report.lock"))?;
    let bytes = snapshot(&logs, id)?;
    let path = dir.join(format!("diagnostics-{id}.json"));
    let mut file = File::options()
        .write(true)
        .create_new(true)
        .share_mode(0)
        .access_mode(GENERIC_WRITE | DELETE)
        .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
        .open(&path)?;
    if let Err(error) = file.write_all(&bytes).and_then(|_| file.sync_all()) {
        let _ = discard(&file);
        return Err(error);
    }
    let _ = rotate_reports(&dir, &path);
    Ok(path)
}

pub(crate) fn export(id: &str) -> io::Result<bool> {
    let mut reply = File::create_new(std::env::temp_dir().join(format!("preview-{id}.result")))?;
    match write_report(id) {
        Ok(path) => {
            writeln!(
                reply,
                "OK\nLR_DIAGNOSTICS_REPORT_READY\nZapisano raport diagnostyczny.\n\n{}",
                super::super::one_line(&path.to_string_lossy())
            )?;
            Ok(true)
        }
        Err(error) => {
            let communication = super::CommunicationErrors::default();
            communication.record("LR_DIAGNOSTICS_REPORT_WRITE_FAILED", &error);
            let _ = super::write_job(
                id,
                &super::super::error("LR_DIAGNOSTICS_REPORT_WRITE_FAILED", false),
                "diagnostics",
                std::time::Duration::ZERO,
                Default::default(),
                communication,
            );
            writeln!(
                reply,
                "ERROR\nLR_DIAGNOSTICS_REPORT_WRITE_FAILED\nNie można zapisać raportu. Sprawdź miejsce i dostęp do profilu użytkownika. [{id}]\n\n"
            )?;
            Ok(false)
        }
    }
}
