//! Only consume sanitized events. A single UUID follows an export through
//! Lightroom and the native process. Never associate by time or file order.
use super::{COMPONENT, LIGHTROOM, lightroom_error, primary_detail, worker_error};
use serde_json::{Value, json};
use std::collections::BTreeMap;

pub(super) fn timestamp(row: &Value) -> u64 {
    row["unix_ms"].as_u64().unwrap_or_else(|| {
        row["unix_time"]
            .as_u64()
            .unwrap_or_default()
            .saturating_mul(1000)
    })
}

fn code(row: &Value) -> &str {
    row["code"].as_str().unwrap_or_default()
}

fn cancelled(row: &Value) -> bool {
    matches!(code(row), "LR_JOB_CANCELLED" | "LR_EXPORT_CANCELED") || row["status"] == "CANCELLED"
}

fn lua_failure(row: &Value) -> bool {
    row["component"] == LIGHTROOM
        && !cancelled(row)
        && ((row["stage"] == "export" && code(row) == "LR_SELECTION_EMPTY")
            || (matches!(row["stage"].as_str(), Some("export" | "progress"))
                && row["counts"]["exportFailed"] == 1
                && code(row) != "OK"))
}

fn native_failure(row: &Value) -> bool {
    row["component"] == COMPONENT && row["status"] == "ERROR" && !cancelled(row)
}

fn export_marker(row: &Value) -> bool {
    matches!(
        row["stage"].as_str(),
        Some("source_folder" | "folder_export" | "export")
    ) || lua_failure(row)
}

// Only join a detail code to a compatible terminal failure. A source
// verification which later recovered is not the reason a write failed.
fn lua_detail<'a>(rows: &[&'a Value], error: &Value) -> Option<&'a Value> {
    if code(error) == "LR_WORKER_UNEXPECTED" {
        return rows.iter().rev().copied().find(|r| {
            r["component"] == LIGHTROOM
                && code(r).starts_with("LR_WORKER_PROBE_")
                && code(r).ends_with("_FAILED")
                && timestamp(r) <= timestamp(error)
        });
    }
    let source = match code(error) {
        "LR_EXPORT_SOURCE_CHANGED" | "LR_EXPORT_SOURCE_UNVERIFIED" | "LR_SELECTION_CHANGED" => true,
        "LR_WORKER_JOB_OPEN_FAILED"
        | "LR_WORKER_JOB_WRITE_FAILED"
        | "LR_WORKER_JOB_CLOSE_FAILED"
        | "LR_WORKER_JOB_READBACK_FAILED"
        | "LR_WORKER_TEMP_COLLISION" => false,
        _ => return None,
    };
    rows.iter().rev().copied().find(|r| {
        r["component"] == LIGHTROOM
            && timestamp(r) <= timestamp(error)
            && code(r) != code(error)
            && if source {
                lua_failure(r) && code(r).starts_with("LR_EXPORT_SOURCE_")
            } else {
                code(r).starts_with("LR_WORKER_TEMP_FILE_")
                    && (r["counts"]["ioRole"] != 2 || code(error) == "LR_WORKER_TEMP_COLLISION")
            }
    })
}

fn copy_keys(out: &mut Value, row: &Value, keys: &[&str]) {
    for &key in keys {
        if let Some(value) = row.get(key) {
            out[key] = value.clone();
        }
    }
}

fn lua_info(out: &mut Value, detail: &Value) {
    out["cause_code"] = detail["code"].clone();
    if code(detail).starts_with("LR_WORKER_PROBE_") {
        out["explanation"] =
            "Lightroom przerwał kontrolę pliku lub folderu podczas przygotowania eksportu.".into();
        if let Some((reason, hint)) = detail["counts"]["sdkReason"]
            .as_u64()
            .and_then(super::sdk_guidance)
        {
            out["sdk_reason"] = reason.into();
            out["next_step"] = hint.into();
        }
    }
    if let Some(explanation) = source_reason(code(detail)) {
        out["explanation"] = explanation.into();
        out["next_step"] = "Sprawdź katalog i zaznaczenie w Bibliotece. W oknie Eksport kliknij „Odśwież” i poczekaj na liczniki.".into();
    }
    let counts = &detail["counts"];
    if let Some(role) = counts["ioRole"].as_u64() {
        out["role"] = [
            "",
            "job",
            "cancel",
            "diagnostic_log",
            "result",
            "progress",
            "failure_list",
        ][role as usize]
            .into();
    }
    if let Some(op) = counts["ioOperation"].as_u64() {
        let operation = [
            "",
            "open",
            "write",
            "flush",
            "close",
            "readback",
            "collision",
            "prepare",
        ][op as usize];
        out["operation"] = operation.into();
        let explanation = match operation {
            "open" => "Nie udało się otworzyć pliku tymczasowego zlecenia.",
            "write" => "Lightroom nie zapisał danych zlecenia.",
            "flush" => "Lightroom nie opróżnił bufora zapisu zlecenia.",
            "close" => "Nie udało się zamknąć pliku zlecenia.",
            "readback" => "Nie potwierdzono poprawnej zawartości zapisanego zlecenia.",
            "collision" => "Nazwa pliku zarezerwowana dla zlecenia jest już zajęta.",
            _ => "Nie udało się przygotować pliku tymczasowego.",
        };
        out["explanation"] = explanation.into();
        out["next_step"] =
            "Sprawdź dostęp i wolne miejsce w folderze TEMP użytkownika. Otwórz ponownie Eksport."
                .into();
    }
    for (key, name) in [
        ("luaErrno", "lua_errno"),
        ("ioOperationMs", "operation_ms"),
        ("ioFailureKind", "failure_kind"),
    ] {
        if let Some(n) = counts.get(key) {
            out[name] = n.clone();
        }
    }
}

fn source_reason(code: &str) -> Option<&'static str> {
    Some(match code {
        "LR_EXPORT_SOURCE_CATALOG_MISMATCH" => {
            "W trakcie eksportu aktywny był inny katalog Lightrooma."
        }
        "LR_EXPORT_SOURCE_DISK_COUNT_CHANGED" => "Zmieniła się liczba oryginałów na dysku.",
        "LR_EXPORT_SOURCE_DISK_MEMBERS_CHANGED" => "Zmieniła się lista oryginałów na dysku.",
        "LR_EXPORT_SOURCE_CATALOG_MEMBERS_CHANGED" => {
            "Zmieniło się przypisanie oryginałów do zdjęć w katalogu."
        }
        "LR_EXPORT_SOURCE_FOLDER_CHANGED" => "Zaznaczenie prowadzi do innego folderu oryginałów.",
        "LR_EXPORT_SOURCE_PREVIEW_DIRECTORY_CHANGED" => "Zmienił się folder docelowy WebP.",
        "LR_EXPORT_SOURCE_ACTIVE_PHOTO_CHANGED" => "Zmieniło się aktywne zdjęcie.",
        "LR_EXPORT_SOURCE_SELECTION_COUNT_CHANGED" => "Zmieniła się liczba zaznaczonych zdjęć.",
        "LR_EXPORT_SOURCE_SELECTION_MEMBERS_CHANGED" => "Zmienił się zestaw zaznaczonych zdjęć.",
        "LR_EXPORT_SOURCE_SELECTION_PATH_CHANGED" => "Nie zgadza się ścieżka zaznaczonego zdjęcia.",
        "LR_EXPORT_SOURCE_EMPTY_SESSION_NO_TICKET" => {
            "Lightroom przekazał pustą sesję bez potwierdzonego odczytu folderu."
        }
        "LR_EXPORT_SOURCE_REVERIFY_FAILED" => {
            "Ponowny odczyt nie pozwolił potwierdzić folderu i zaznaczenia."
        }
        "LR_EXPORT_SOURCE_TICKET_NOT_READY" => "Brak gotowego potwierdzenia folderu.",
        "LR_EXPORT_SOURCE_TICKET_PENDING" => "Eksport ruszył przed potwierdzeniem odczytu folderu.",
        "LR_EXPORT_SOURCE_TICKET_UNKNOWN" => "Nie rozpoznano potwierdzenia w tej sesji.",
        "LR_EXPORT_SOURCE_TICKET_REUSED" => "Potwierdzenie folderu zostało już wykorzystane.",
        "LR_EXPORT_SOURCE_TICKET_EXPIRED" => "Potwierdzenie folderu wygasło.",
        _ => return None,
    })
}

fn longest_gap(out: &mut Value, rows: &[&Value]) {
    // idleMs on progress messages measures time since progress, not the
    // duration of an individual filesystem check.
    if let Some((duration, check)) = rows
        .iter()
        .filter(|r| {
            r["stage"] == "worker"
                && (code(r).starts_with("LR_WORKER_PROBE_")
                    || matches!(
                        code(r),
                        "LR_WORKER_TEMP_PATH_KEY_DONE" | "LR_WORKER_SOURCE_RECHECK_DONE"
                    ))
        })
        .filter_map(|r| Some((r["counts"]["idleMs"].as_u64()?, code(r))))
        .max_by_key(|(ms, _)| *ms)
    {
        out["slowest_check"] = json!({"code":check, "duration_ms":duration});
    }
    if let Some(pair) = rows
        .windows(2)
        .max_by_key(|p| timestamp(p[1]) - timestamp(p[0]))
    {
        let ms = timestamp(pair[1]) - timestamp(pair[0]);
        if pair.iter().all(|e| e["unix_ms"].is_u64()) {
            out["max_gap_ms"] = ms.into();
        } else {
            // Old logs recorded whole seconds, so preserve their resolution.
            out["max_gap_seconds"] = (ms / 1000).into();
        }
        out["gap_from"] = pair[0]["code"].clone();
        out["gap_to"] = pair[1]["code"].clone();
    }
}

fn describe(rows: &[&Value]) -> Value {
    let last = rows.last().unwrap();
    let latest = |predicate: fn(&Value) -> bool| rows.iter().rev().copied().find(|r| predicate(r));
    let native = latest(|r| native_failure(r) && r["stage"] != "communication");
    let transport = latest(|r| native_failure(r) && r["stage"] == "communication");
    let lua = latest(lua_failure);
    let primary = native.or(transport).or(lua);
    let status = if primary.is_some() {
        "failed"
    } else if latest(cancelled).is_some() {
        "cancelled"
    } else if latest(|r| r["stage"] == "export" && code(r) == "LR_JOB_DONE").is_some()
        || (latest(|r| r["component"] == LIGHTROOM).is_none()
            && latest(|r| r["status"] == "OK").is_some())
    {
        "completed"
    } else {
        "without_result"
    };
    let mut out = json!({"status":status,"event_id":last["event_id"],"last_marker":last["code"],
        "last_unix_time":last["unix_time"]});
    if let Some(host) = latest(|r| r["lightroom_version"].is_string()) {
        out["lightroom_version"] = host["lightroom_version"].clone();
    }
    longest_gap(&mut out, rows);
    if latest(|r| code(r) == "LR_WORKER_PREFLIGHT_CANCELLED").is_some() {
        out["cancel_stage"] = "preflight".into();
    } else if latest(|r| {
        r["component"] == COMPONENT && (cancelled(r) || r["counts"]["cancelled"] == true)
    })
    .is_some()
    {
        out["cancel_stage"] = "worker".into();
    }
    if let Some(engine) = latest(|r| r["component"] == COMPONENT && r["stage"] != "communication") {
        if engine["counts"].is_object() {
            let mut photos = json!({});
            copy_keys(
                &mut photos,
                &engine["counts"],
                &["total", "generated", "skipped", "failed", "unprocessed"],
            );
            out["photos"] = photos;
        }
        if let Some(requested) = engine.get("cancel_requested") {
            out["cancel_requested"] = requested.clone();
        }
    }
    let row = primary.unwrap_or(last);
    copy_keys(
        &mut out,
        row,
        &[
            "component",
            "version",
            "stage",
            "code",
            "unix_time",
            "unix_ms",
            "elapsed_ms",
            "cancel_requested",
        ],
    );
    if let Some(transport) = transport {
        out["transport_code"] = transport["code"].clone();
    }
    if let Some(failure) = primary {
        let native_error = failure["component"] == COMPONENT;
        let guidance = if native_error {
            worker_error(failure)
        } else {
            lightroom_error(failure)
        };
        copy_keys(
            &mut out,
            &guidance,
            &["explanation", "next_step", "sdk_reason"],
        );
        if native_error {
            if let Some(detail) = primary_detail(failure) {
                copy_keys(
                    &mut out,
                    detail,
                    &[
                        "role",
                        "reason",
                        "operation",
                        "os_code",
                        "attempts",
                        "wait_ms",
                        "count",
                        "cause_code",
                    ],
                );
                if let Some(stage) = detail.get("stage") {
                    out["operation_stage"] = stage.clone();
                }
                if out["cause_code"].is_null()
                    && detail["code"] != failure["code"]
                    && detail["code"].is_string()
                {
                    out["cause_code"] = detail["code"].clone();
                }
            }
        } else if let Some(detail) = lua_detail(rows, failure) {
            lua_info(&mut out, detail);
        }
    }
    out
}

#[derive(Default, serde::Serialize)]
struct NativeIo {
    failed_operations: u64,
    retry_wait_ms: u64,
    attempts_recorded: u64,
    additional_errors: u64,
}

impl NativeIo {
    fn add(&mut self, row: &Value) {
        // A running snapshot can contain the very same failures as job-ID.
        // Only count final job records. Transport errors are independent.
        if row["component"] != COMPONENT || row["status"] == "RUNNING" {
            return;
        }
        for field in ["additional_errors", "additional_communication_errors"] {
            self.additional_errors = self
                .additional_errors
                .saturating_add(row[field].as_u64().unwrap_or(0));
        }
        for field in ["errors", "communication_details"] {
            for entry in row[field]
                .as_array()
                .into_iter()
                .flatten()
                .filter(|e| e["operation"].is_string() && e["role"].is_string())
            {
                self.failed_operations = self
                    .failed_operations
                    .saturating_add(entry["count"].as_u64().unwrap_or(1));
                self.retry_wait_ms = self
                    .retry_wait_ms
                    .saturating_add(entry["wait_ms"].as_u64().unwrap_or(0));
                self.attempts_recorded = self
                    .attempts_recorded
                    .saturating_add(entry["attempts"].as_u64().unwrap_or(0));
            }
        }
    }
}

#[derive(Default)]
struct Export<'a> {
    last_position: usize,
    rows: Vec<&'a Value>,
}

fn aggregate(events: &[Value]) -> (Value, Value, Value) {
    let mut groups = BTreeMap::<&str, Export>::new();
    let mut missed = 0u64;
    let mut truncated = 0usize;
    let mut max_log = None;
    let mut io = NativeIo::default();
    for (position, row) in events.iter().enumerate() {
        io.add(row);
        truncated += usize::from(row["truncated"] == true);
        if row["stage"] == "diagnostics" && code(row) == "LR_DIAGNOSTICS_WRITE_FAILED" {
            missed =
                missed.saturating_add(row["counts"]["diagnosticLogFailures"].as_u64().unwrap_or(1));
        }
        max_log = max_log.max(row["counts"]["previousWorkerLogMs"].as_u64());
        if let Some(id) = row["event_id"].as_str()
            && row["stage"] != "diagnostics"
        {
            let group = groups.entry(id).or_default();
            group.last_position = position;
            group.rows.push(row);
        }
    }

    let mut stats = json!({
        "exports":{"total":0,"failed":0,"completed":0,"cancelled":0,"without_result":0},
        "diagnostic_log_failures":missed, "truncated_records":truncated,
        "max_previous_worker_log_ms":max_log, "source_recoveries":0, "native_io":io
    });
    let mut failures = BTreeMap::<String, (usize, Value)>::new();
    let mut last = Value::Null;
    let mut incident = Value::Null;
    let mut last_position = None;
    let mut failure_time = None;
    for group in groups
        .values()
        .filter(|group| group.rows.iter().any(|r| export_marker(r)))
    {
        let rows = &group.rows;
        let item = describe(rows);
        let status = item["status"].as_str().unwrap();
        for key in ["total", status] {
            stats["exports"][key] = (stats["exports"][key].as_u64().unwrap() + 1).into();
        }
        if rows.iter().any(|r| {
            matches!(
                code(r),
                "LR_EXPORT_SOURCE_REVERIFIED" | "LR_EXPORT_SOURCE_RECOVERED"
            )
        }) {
            stats["source_recoveries"] = (stats["source_recoveries"].as_u64().unwrap() + 1).into();
        }
        if status == "failed" {
            let mut signature = json!({});
            copy_keys(
                &mut signature,
                &item,
                &[
                    "code",
                    "cause_code",
                    "stage",
                    "operation",
                    "role",
                    "reason",
                    "os_code",
                    "lua_errno",
                ],
            );
            failures
                .entry(signature.to_string())
                .or_insert((0, signature))
                .0 += 1;
            let time = Some((timestamp(&item), group.last_position));
            if time > failure_time {
                failure_time = time;
                incident = item.clone();
            }
        }
        if Some(group.last_position) > last_position {
            last_position = Some(group.last_position);
            last = item;
        }
    }
    let mut ranked: Vec<_> = failures.into_values().collect();
    ranked.sort_by_key(|(count, _)| std::cmp::Reverse(*count));
    stats["failure_group_count"] = ranked.len().into();
    stats["failure_groups"] = Value::Array(
        ranked
            .into_iter()
            .take(10)
            .map(|(count, mut detail)| {
                detail["exports"] = count.into();
                detail
            })
            .collect(),
    );
    (stats, last, incident)
}

// Serialize the small, human-readable headlines before up to 4 MiB of events.
#[derive(serde::Serialize)]
pub(super) struct Report<'a> {
    schema: &'static str,
    report_id: &'a str,
    version: &'static str,
    unix_time: u64,
    platform: &'static str,
    arch: &'static str,
    last_export: Value,
    last_incident: Value,
    statistics: Value,
    skipped: usize,
    last_worker_error: Option<Value>,
    last_lightroom_error: Option<Value>,
    events: &'a [Value],
}

pub(super) fn build<'a>(id: &'a str, now: u64, rows: &'a [Value], skipped: usize) -> Report<'a> {
    let worker = rows
        .iter()
        .rev()
        .find(|r| native_failure(r))
        .map(worker_error);
    let lightroom = rows
        .iter()
        .rev()
        .find(|r| lua_failure(r))
        .map(lightroom_error);
    let (stats, last, incident) = aggregate(rows);
    Report {
        schema: super::SCHEMA,
        report_id: id,
        version: env!("CARGO_PKG_VERSION"),
        unix_time: now,
        platform: std::env::consts::OS,
        arch: std::env::consts::ARCH,
        last_export: last,
        last_incident: incident,
        statistics: stats,
        skipped,
        last_worker_error: worker,
        last_lightroom_error: lightroom,
        events: rows,
    }
}
