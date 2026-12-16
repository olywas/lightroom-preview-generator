use super::*;

// Only publication of a complete set or its index gets the longer budget.
// Applying this to each image would multiply a transient delay by the batch size.
const BACKOFF_MS: [u64; 7] = [40, 100, 200, 400, 700, 1100, 1500];

fn probe(result: io::Result<File>) -> i32 {
    match result {
        Ok(_) => 0,
        Err(error) => error.raw_os_error().unwrap_or(-1),
    }
}

fn probe_index(path: &Path, evidence: &mut Publication) -> bool {
    // No writes, deletes or lingering handles. Some SMB servers report 5 even
    // with an open reader that permits delete sharing. Preserve the native 5.
    let delete = probe(open_regular(
        path,
        SHARE_ALL,
        Some(DELETE | FILE_READ_ATTRIBUTES),
    ));
    evidence.delete_probe = Some(delete);
    evidence.exclusive_probe = None;
    if matches!(delete, 32 | 33) {
        return true;
    }
    if delete == 0 {
        let exclusive = probe(open_regular(path, 0, None));
        evidence.exclusive_probe = Some(exclusive);
        return matches!(exclusive, 32 | 33);
    }
    false
}

fn verify_index(
    destination: &Path,
    expected: &str,
    first: &mut Option<SourceStamp>,
) -> io::Result<()> {
    let file = read_file(destination)?;
    let stamp = SourceStamp::read(&file)?;
    // Keep the original file-ID guard, with a content check on providers that
    // do not supply a stable ID. A different file is never a valid retry.
    if let Some(original) = first {
        if original != &stamp {
            return Err(io::ErrorKind::InvalidData.into());
        }
    } else {
        *first = Some(stamp);
    }
    let bytes = super::super::read_json_file(&file)?;
    if super::super::digest(&bytes) != expected {
        return Err(io::ErrorKind::InvalidData.into());
    }
    Ok(())
}

pub(super) fn commit(
    parent: &Directory,
    destination: &Path,
    expected: Option<&str>,
    cancel: &AtomicBool,
    metrics: &Metrics,
    mut rename_once: impl FnMut() -> io::Result<()>,
) -> io::Result<()> {
    let index = expected.is_some();
    let mut trace = parent.publication(if index { "index" } else { "gallery" }, destination);
    let operation = if index {
        "replace_index"
    } else {
        "rename_output_directory"
    };
    let started = Instant::now();
    let mut first = None;
    let result = loop {
        if cancel.load(Ordering::Relaxed) {
            trace.outcome = "cancelled";
            break Err(write_error(
                "cancel_publication",
                io::ErrorKind::Interrupted.into(),
            ));
        }
        if let Some(expected) = expected {
            // Validate bytes again after the wait, including on providers without stable IDs.
            if let Err(cause) = metrics.measure("verify_replacement_target", || {
                verify_index(destination, expected, &mut first)
            }) {
                if cause.kind() == io::ErrorKind::InvalidData {
                    trace.outcome = "changed";
                    break Err(write_error("index_changed", cause));
                }
                trace.outcome = "unverified";
                break Err(write_error("verify_replacement_target", cause));
            }
        }
        if cancel.load(Ordering::Relaxed) {
            trace.outcome = "cancelled";
            break Err(write_error(
                "cancel_publication",
                io::ErrorKind::Interrupted.into(),
            ));
        }
        trace.attempts += 1;
        let attempt = if trace.attempts == 1 {
            rename_once()
        } else {
            metrics.measure("retry_rename", &mut rename_once)
        };
        let Err(cause) = attempt else {
            trace.outcome = if trace.attempts == 1 {
                "published"
            } else {
                "recovered"
            };
            break Ok(());
        };
        let code = cause.raw_os_error();
        if trace.attempts == 1 {
            trace.native_code = code;
        }
        trace.last_code = code;
        let conflict =
            index && matches!(code, Some(5 | 32 | 33)) && probe_index(destination, &mut trace);
        let retry = conflict || is_sharing_violation(&cause);
        let failure = if conflict { "index_in_use" } else { operation };
        if !retry
            || trace.attempts > BACKOFF_MS.len()
            || started.elapsed() >= Duration::from_secs(5)
        {
            trace.outcome = if conflict { "in_use" } else { "failed" };
            break Err(write_error(failure, cause));
        }
        trace.outcome = "waiting";
        metrics.publication(&trace);
        let wait = Instant::now();
        let duration = Duration::from_millis(BACKOFF_MS[trace.attempts - 1]);
        while !cancel.load(Ordering::Relaxed) && wait.elapsed() < duration {
            std::thread::sleep(
                duration
                    .saturating_sub(wait.elapsed())
                    .min(Duration::from_millis(40)),
            );
        }
        trace.wait_ms += wait.elapsed().as_millis() as u64;
    };
    metrics.publication(&trace);
    result
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cancellation_during_commit_keeps_the_old_index() {
        let root = tempfile::tempdir().unwrap();
        let parent = Directory::open(root.path()).unwrap();
        let name = OsStr::new("index.json");
        let path = root.path().join(name);
        fs::write(&path, b"old").unwrap();
        let _reader = read_file(&path).unwrap();
        let signal = AtomicBool::new(false);
        let metrics = Metrics::default();
        let result = std::thread::scope(|scope| {
            scope.spawn(|| {
                for _ in 0..200 {
                    if metrics.snapshot(1).unwrap()["publication"]["outcome"] == "waiting" {
                        break;
                    }
                    std::thread::sleep(Duration::from_millis(5));
                }
                signal.store(true, Ordering::Relaxed);
            });
            publish_index(
                &parent,
                name,
                b"new",
                &super::super::super::digest(b"old"),
                &signal,
                &metrics,
            )
        });
        assert_eq!(
            write_failure(&result.unwrap_err()).unwrap().0,
            "cancel_publication"
        );
        let record = metrics.snapshot(1).unwrap();
        assert_eq!(record["publication"]["outcome"], "cancelled");
        assert!(record["publication"]["attempts"].as_u64().unwrap() >= 1);
        assert_eq!(fs::read(&path).unwrap(), b"old");
        assert_eq!(fs::read_dir(root.path()).unwrap().count(), 1);
    }

    #[test]
    fn replacement_after_wait_must_still_match_the_expected_bytes() {
        let root = tempfile::tempdir().unwrap();
        let parent = Directory::open(root.path()).unwrap();
        let path = root.path().join("index.json");
        fs::write(&path, b"old").unwrap();
        let mut attempts = 0;
        let metrics = Metrics::default();
        let error = commit(
            &parent,
            &path,
            Some(&super::super::super::digest(b"old")),
            &AtomicBool::new(false),
            &metrics,
            || {
                attempts += 1;
                fs::write(&path, b"new").unwrap();
                Err(io::Error::from_raw_os_error(32))
            },
        )
        .unwrap_err();
        assert_eq!(attempts, 1);
        assert_eq!(write_failure(&error).unwrap().0, "index_changed");
        assert_eq!(fs::read(path).unwrap(), b"new");
    }

    #[test]
    fn denied_rename_is_not_retried_without_evidence_of_a_reader() {
        let root = tempfile::tempdir().unwrap();
        let parent = Directory::open(root.path()).unwrap();
        let path = root.path().join("index.json");
        fs::write(&path, b"old").unwrap();
        let metrics = Metrics::default();
        let error = commit(
            &parent,
            &path,
            Some(&super::super::super::digest(b"old")),
            &AtomicBool::new(false),
            &metrics,
            || Err(io::Error::from_raw_os_error(5)),
        )
        .unwrap_err();
        assert_eq!(write_failure(&error).unwrap().0, "replace_index");
        let record = metrics.snapshot(1).unwrap();
        assert_eq!(record["publication"]["attempts"], 1);
        assert_eq!(record["publication"]["native_code"], 5);
        assert_eq!(record["publication"]["exclusive_probe"], 0);
    }
}
