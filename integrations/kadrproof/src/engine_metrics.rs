use super::{Diagnostic, Progress, Summary};
use serde::Serialize;
use std::collections::BTreeMap;
use std::io;
use std::sync::Mutex;
use std::time::{Duration, Instant};

const MAX_ERROR_KINDS: usize = 8;
const SLOW_OPERATION_MS: u64 = 2_000;

#[derive(Default)]
pub struct Metrics(Mutex<MetricsData>);

#[derive(Default, Serialize)]
pub struct MetricsData {
    pub counts: Counts,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub publication: Option<Publication>,
    pub phases: BTreeMap<&'static str, Phase>,
    pub errors: Vec<Failure>,
    pub additional_errors: usize,
    #[serde(skip)]
    active: BTreeMap<&'static str, Vec<Instant>>,
    #[serde(skip)]
    last_progress: Option<Instant>,
    #[serde(skip)]
    destination_error: Option<&'static str>,
    #[serde(skip)]
    terminal_error: Option<&'static str>,
}

// Never store a user's paths, file names, server names or file contents here.
#[derive(Clone, Default, Serialize)]
pub struct Publication {
    pub target: &'static str,
    pub protocol: Option<u32>,
    pub protocol_major: Option<u16>,
    pub protocol_minor: Option<u16>,
    pub protocol_error: Option<i32>,
    pub path_units: usize,
    pub attempts: usize,
    pub wait_ms: u64,
    pub native_code: Option<i32>,
    pub last_code: Option<i32>,
    pub delete_probe: Option<i32>,
    pub exclusive_probe: Option<i32>,
    pub outcome: &'static str,
}

#[derive(Default, Serialize)]
pub struct Counts {
    pub requested: usize,
    total: usize,
    generated: usize,
    skipped: usize,
    failed: usize,
    unprocessed: usize,
    quality: Option<u8>,
    cancelled: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    selected: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    rejected: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    ai_known: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    decode_workers: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    verify_workers: Option<usize>,
}

#[derive(Default, Serialize)]
pub struct Phase {
    operations: usize,
    failures: usize,
    elapsed_ms: u64,
    #[serde(skip)]
    elapsed: Duration,
    max_ms: u64,
    slow_operations: usize,
}

#[derive(Eq, PartialEq, Serialize)]
pub struct Cause {
    code: &'static str,
    stage: &'static str,
    #[serde(skip_serializing_if = "Option::is_none")]
    operation: Option<&'static str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    role: Option<&'static str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    reason: Option<&'static str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    worker_code: Option<&'static str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    cause_code: Option<Box<str>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    os_code: Option<i32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    libraw_status: Option<i32>,
}

#[derive(Serialize)]
pub struct Failure {
    #[serde(flatten)]
    cause: Cause,
    count: usize,
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    terminal: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    attempts: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    wait_ms: Option<u64>,
}

// Keep report values independent of localized system messages and private paths.
pub(crate) fn io_reason(error: &io::Error) -> &'static str {
    match (error.raw_os_error(), error.kind()) {
        (Some(32 | 33), _) => "sharing_violation",
        (Some(19), _) | (_, io::ErrorKind::ReadOnlyFilesystem) => "write_protected",
        (Some(39 | 112), _) | (_, io::ErrorKind::StorageFull) => "disk_full",
        (Some(1295), _) | (_, io::ErrorKind::QuotaExceeded) => "quota_exceeded",
        (Some(53 | 64 | 67 | 1231 | 1232), _) | (_, io::ErrorKind::NetworkUnreachable) => {
            "network_unavailable"
        }
        (Some(121), _) | (_, io::ErrorKind::TimedOut) => "timed_out",
        (Some(206), _) => "path_too_long",
        (Some(1117 | 1167), _) => "device_error",
        (Some(223), _) | (_, io::ErrorKind::FileTooLarge) => "file_too_large",
        (_, io::ErrorKind::PermissionDenied) => "access_denied",
        (_, io::ErrorKind::AlreadyExists) => "already_exists",
        (_, io::ErrorKind::NotFound) => "not_found",
        (_, io::ErrorKind::InvalidData) => "invalid_data",
        (_, io::ErrorKind::InvalidInput) => "invalid_input",
        (_, io::ErrorKind::Interrupted) => "interrupted",
        (_, io::ErrorKind::Unsupported) => "unsupported",
        _ => "io_error",
    }
}

pub fn milliseconds(duration: Duration) -> u64 {
    duration.as_millis().try_into().unwrap_or(u64::MAX)
}

impl Metrics {
    pub(super) fn decode_workers(&self, n: usize) {
        if let Ok(mut data) = self.0.lock() {
            data.counts.decode_workers = Some(n);
        }
    }

    pub(super) fn verify_workers(&self, n: usize) {
        if let Ok(mut data) = self.0.lock() {
            data.counts.verify_workers = Some(n);
        }
    }

    pub(super) fn publication(&self, evidence: &Publication) {
        if let Ok(mut data) = self.0.lock() {
            data.publication = Some(evidence.clone());
        }
    }

    pub fn selection(&self, selected: usize, rejected: usize, ai_known: usize) {
        if let Ok(mut data) = self.0.lock() {
            data.counts.selected = Some(selected);
            data.counts.rejected = Some(rejected);
            data.counts.ai_known = Some(ai_known);
        }
    }
    pub fn measure<T, E>(
        &self,
        phase: &'static str,
        operation: impl FnOnce() -> Result<T, E>,
    ) -> Result<T, E> {
        let started = Instant::now();
        if let Ok(mut data) = self.0.lock() {
            data.active.entry(phase).or_default().push(started);
        }
        let result = operation();
        if let Ok(mut data) = self.0.lock()
            && let Some(times) = data.active.get_mut(phase)
            && let Some(index) = times.iter().position(|time| *time == started)
        {
            times.swap_remove(index);
        }
        self.record(phase, started.elapsed(), result.is_err());
        result
    }

    pub fn snapshot(&self, requested: usize) -> Option<serde_json::Value> {
        let data = self.0.lock().ok()?;
        let active_ms: BTreeMap<_, _> = data
            .active
            .iter()
            .filter_map(|(phase, times)| {
                times
                    .iter()
                    .min()
                    .map(|start| (*phase, milliseconds(start.elapsed())))
            })
            .collect();
        let mut record = serde_json::to_value(&*data).ok()?;
        record["counts"]["requested"] = requested.into();
        record["active_ms"] = serde_json::json!(active_ms);
        record["last_progress_ms_ago"] =
            serde_json::json!(data.last_progress.map(|at| milliseconds(at.elapsed())));
        Some(record)
    }

    pub fn destination_error(&self) -> Option<&'static str> {
        let data = self.0.lock().ok()?;
        data.terminal_error.or(data.destination_error)
    }

    pub fn terminal_error(&self) -> Option<&'static str> {
        self.0.lock().ok()?.terminal_error
    }

    pub fn record(&self, phase: &'static str, duration: Duration, failed: bool) {
        if let Ok(mut data) = self.0.lock() {
            let phase = data.phases.entry(phase).or_default();
            let elapsed_ms = milliseconds(duration);
            phase.operations += 1;
            phase.failures += usize::from(failed);
            phase.elapsed = phase.elapsed.saturating_add(duration);
            phase.elapsed_ms = milliseconds(phase.elapsed);
            phase.max_ms = phase.max_ms.max(elapsed_ms);
            phase.slow_operations += usize::from(elapsed_ms >= SLOW_OPERATION_MS);
        }
    }

    pub(super) fn failure(&self, diagnostic: &Diagnostic) {
        self.record_failure(diagnostic, false);
    }

    pub(super) fn terminal_failure(&self, diagnostic: &Diagnostic) {
        self.record_failure(diagnostic, true);
    }

    fn record_failure(&self, diagnostic: &Diagnostic, terminal: bool) {
        let details = diagnostic.io_details.as_deref();
        let operation = details.and_then(|d| d.operation);
        let worker_code = match diagnostic.code {
            "KADR_OUTPUT_WRITE" => Some(destination_code(operation, diagnostic.os_code)),
            "LR_OUTPUT_UNVERIFIED" => Some("LR_OUTPUT_UNVERIFIED"),
            _ => None,
        };
        let cause = Cause {
            code: diagnostic.code,
            stage: diagnostic.stage,
            operation,
            role: details.and_then(|d| d.role),
            reason: details.map(|d| d.reason),
            worker_code,
            cause_code: diagnostic
                .codec_cause
                .as_ref()
                .map(|codec| codec.cause_code.clone()),
            os_code: diagnostic.os_code,
            libraw_status: diagnostic
                .codec_cause
                .as_ref()
                .and_then(|codec| codec.libraw_status),
        };
        if let Ok(mut data) = self.0.lock() {
            if cause.operation == Some("cancel_publication") {
                data.counts.cancelled = true;
                data.terminal_error.get_or_insert("LR_JOB_CANCELLED");
                return;
            }
            if let Some(code) = worker_code {
                if terminal {
                    data.terminal_error.get_or_insert(code);
                } else {
                    data.destination_error.get_or_insert(code);
                }
            }
            let retry = details.and_then(|detail| detail.retry);
            if let Some(record) = data.errors.iter_mut().find(|record| record.cause == cause) {
                record.count += 1;
                record.terminal |= terminal;
                if let Some(retry) = retry {
                    record.attempts =
                        Some(record.attempts.unwrap_or(0).saturating_add(retry.attempts));
                    record.wait_ms =
                        Some(record.wait_ms.unwrap_or(0).saturating_add(retry.wait_ms));
                }
                return;
            }
            if terminal
                && data.errors.len() == MAX_ERROR_KINDS
                && let Some(index) = data.errors.iter().rposition(|record| !record.terminal)
            {
                data.additional_errors += data.errors.remove(index).count;
            }
            if data.errors.len() < MAX_ERROR_KINDS {
                data.errors.push(Failure {
                    cause,
                    count: 1,
                    terminal,
                    attempts: retry.map(|value| value.attempts),
                    wait_ms: retry.map(|value| value.wait_ms),
                });
            } else {
                data.additional_errors += 1;
            }
        }
    }

    pub fn summary(&self, summary: &Summary) {
        if let Ok(mut data) = self.0.lock() {
            let counts = &mut data.counts;
            counts.total = summary.total;
            counts.generated = summary.generated;
            counts.skipped = summary.skipped;
            counts.failed = summary.failed;
            counts.unprocessed = counts
                .total
                .saturating_sub(counts.generated + counts.skipped + counts.failed);
            counts.quality = Some(summary.quality);
            counts.cancelled |= summary.cancelled;
        }
    }

    pub fn progress(&self, progress: &Progress) {
        if let Ok(mut data) = self.0.lock() {
            data.last_progress = Some(Instant::now());
            let counts = &mut data.counts;
            counts.total = progress.total;
            counts.generated = progress.generated;
            counts.skipped = progress.skipped;
            counts.failed = progress.failed;
            counts.unprocessed = counts
                .total
                .saturating_sub(counts.generated + counts.skipped + counts.failed);
            counts.quality = Some(progress.quality);
        }
    }

    pub fn finish(self, requested: usize) -> MetricsData {
        let mut data = self.0.into_inner().unwrap_or_default();
        data.counts.requested = requested;
        data
    }
}

fn destination_code(operation: Option<&str>, os_code: Option<i32>) -> &'static str {
    match (operation, os_code) {
        (Some("index_in_use"), _) => "LR_INDEX_IN_USE",
        (Some("index_changed"), _) => "LR_INDEX_CHANGED",
        (
            Some("read_manifest" | "read_index_before_publish" | "verify_replacement_target"),
            Some(32 | 33),
        ) => "LR_INDEX_READ_LOCKED",
        (Some("replace_index"), Some(32 | 33)) => "LR_INDEX_RENAME_LOCKED",
        (Some("replace_index"), Some(5)) => "LR_INDEX_RENAME_DENIED",
        (Some("rename_output_directory"), Some(32 | 33)) => "LR_GALLERY_RENAME_LOCKED",
        (Some("rename_output_directory"), Some(5)) => "LR_GALLERY_RENAME_DENIED",
        (Some("rename_output"), Some(32 | 33)) => "LR_FILE_RENAME_LOCKED",
        (
            Some("create_staged" | "write_staged" | "flush_staged" | "finish_staged"),
            Some(32 | 33),
        ) => "LR_STAGED_WRITE_LOCKED",
        (_, Some(32 | 33)) => "LR_DESTINATION_LOCKED",
        (_, Some(5)) => "LR_DESTINATION_ACCESS_DENIED",
        (_, Some(39 | 112 | 1295)) => "LR_DESTINATION_FULL",
        _ => "LR_DESTINATION_WRITE_FAILED",
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn terminal_index_failure_remains_visible_after_distinct_preview_failures() {
        let metrics = Metrics::default();
        for os_code in 100..108 {
            let error = super::super::storage::for_role(
                "webp",
                "write_staged",
                io::Error::from_raw_os_error(os_code),
            );
            metrics.failure(&super::super::output_problem(&error));
        }
        let error = super::super::storage::for_role(
            "index",
            "replace_index",
            io::Error::from_raw_os_error(5),
        );
        metrics.terminal_failure(&super::super::output_problem(&error));
        assert_eq!(metrics.destination_error(), Some("LR_INDEX_RENAME_DENIED"));
        let snapshot = metrics.snapshot(8).unwrap();
        let errors = snapshot["errors"].as_array().unwrap();
        assert_eq!(errors.len(), 8);
        assert_eq!(snapshot["additional_errors"], 1);
        let terminal = errors.iter().find(|row| row["terminal"] == true).unwrap();
        assert_eq!(terminal["role"], "index");
        assert_eq!(terminal["operation"], "replace_index");
        assert_eq!(terminal["reason"], "access_denied");
        assert_eq!(terminal["worker_code"], "LR_INDEX_RENAME_DENIED");
        assert_eq!(terminal["os_code"], 5);
    }

    #[test]
    fn submillisecond_work_is_counted_across_many_images() {
        let metrics = Metrics::default();
        for _ in 0..500 {
            metrics.record("generate_webp", Duration::from_micros(450), false);
        }
        assert_eq!(metrics.finish(500).phases["generate_webp"].elapsed_ms, 225);
    }

    #[test]
    fn counts_slow_operations_and_reports_aggregate_timings() {
        let metrics = Metrics::default();
        metrics.record("read_source", Duration::from_millis(12), false);
        metrics.record("read_source", Duration::from_millis(2001), true);
        let data = metrics.finish(2);
        let reading = &data.phases["read_source"];
        assert_eq!(
            (
                reading.operations,
                reading.failures,
                reading.slow_operations
            ),
            (2, 1, 1)
        );
        assert_eq!((reading.elapsed_ms, reading.max_ms), (2013, 2001));
    }
}
