#![windows_subsystem = "windows"]
// Build the same image pipeline as the standalone generator, without its UI.
#[allow(dead_code)]
#[path = "../../../kadrproof/src/codec.rs"]
mod codec;
#[allow(dead_code)]
#[path = "../../../kadrproof/src/engine.rs"]
mod engine;

use serde::Deserialize;
use std::collections::{BTreeMap, HashSet};
use std::fs::{self, File};
use std::io::{self, Read, Seek, Write};
use std::os::windows::fs::{MetadataExt, OpenOptionsExt};
use std::os::windows::process::CommandExt;
use std::path::{Component, Path, PathBuf, Prefix};
use std::process::Command;
use std::sync::atomic::AtomicBool;
use std::time::{SystemTime, UNIX_EPOCH};
use windows_sys::Win32::Storage::FileSystem::{
    FILE_ATTRIBUTE_REPARSE_POINT, FILE_FLAG_OPEN_REPARSE_POINT,
};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Photo {
    name: String,
    rating: u8,
    selected: bool,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Job {
    version: u8,
    lang: String,
    mode: String,
    folder: Option<PathBuf>,
    destination: Option<PathBuf>,
    quality: Option<u8>,
    #[serde(default)]
    photos: Vec<Photo>,
    release: Option<String>,
}

#[derive(Deserialize)]
struct Reply {
    status: String,
    code: String,
    message: String,
    #[serde(default)]
    release: Option<String>,
    #[serde(default)]
    id: Option<String>,
    #[serde(default)]
    output: Option<PathBuf>,
    #[serde(skip)]
    report: Option<PathBuf>,
}
fn error(code: &str, en: bool) -> Reply {
    let (pl, eng) = match code {
        "LR_JOB_FORMAT" => (
            "Nie można odczytać zlecenia. Uruchom polecenie ponownie.",
            "Invalid job. Run the command again.",
        ),
        "LR_JOB_SELECTION"
        | "LR_SELECTION_NAMES"
        | "LR_SELECTION_MISSING"
        | "LR_SELECTION_RATING"
        | "LR_SELECTION_EMPTY" => (
            "Zaznacz oryginały obsługiwanego typu z jednego folderu. Sprawdź nazwy i oceny.",
            "Select supported originals from one folder and check their names and ratings.",
        ),
        "LR_SELECTION_STALE" | "KADR_SOURCE_CHANGED" => (
            "Zestaw uległ zmianie. Uruchom generowanie podglądów.",
            "The set has changed. Generate previews again.",
        ),
        "LR_OUTPUT_OVERLAP"
        | "LR_OUTPUT_FOREIGN"
        | "LR_OUTPUT_UNVERIFIED"
        | "KADR_OUTPUT_UNSAFE" => (
            "Wybierz osobny, pusty folder docelowy poza katalogiem zdjęć lub użyj zapisu domyślnego.",
            "Choose a separate empty destination outside the source folder or use the default.",
        ),
        "KADR_MANIFEST_INVALID" | "KADR_OUTPUT_VERIFY" => (
            "Nie można zweryfikować zestawu. Sprawdź dostęp i wybierz nowy cel.",
            "The set could not be verified. Check access and choose a new destination.",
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
        "LR_SELECTION_DAMAGED" => (
            "Spis zestawu jest uszkodzony. Zachowaj poprzedni folder i wygeneruj podglądy w nowym, pustym miejscu.",
            "The manifest is damaged. Keep the existing folder and generate previews in a new empty destination.",
        ),
        "LR_UPDATE_CLIENT" => (
            "Nie można uruchomić modułu aktualizacji. Sprawdź instalację i dostępność Windows PowerShell.",
            "Cannot run the updater. Check your installation and Windows PowerShell availability.",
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
        code: code.into(),
        message: if en { eng } else { pl }.into(),
        output: None,
        report: None,
        release: None,
        id: None,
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

fn update(j: &Job) -> Option<Reply> {
    let script = std::env::current_exe()
        .ok()?
        .parent()?
        .join("updates/Update.ps1");
    let config: serde_json::Value =
        serde_json::from_slice(&fs::read(script.with_file_name("Release.json")).ok()?).ok()?;
    if channel_disabled(&config) {
        return Some(Reply{status:"UNCONFIGURED".into(),code:"LR_UPDATE_UNCONFIGURED".into(),
            message:if j.lang=="en"{"This build has no update channel. Use the latest installer from the publisher."}else{"Ta wersja nie ma podłączonego kanału aktualizacji. Użyj nowszego instalatora od wydawcy."}.into(),
            id:None,release:None,output:None,report:None});
    }
    // Use the system directory rather than the working directory or a PATH entry.
    let mut system = [0u16; 512];
    let len = unsafe {
        windows_sys::Win32::System::SystemInformation::GetSystemDirectoryW(system.as_mut_ptr(), 512)
    } as usize;
    if len == 0 || len >= system.len() {
        return None;
    }
    let shell = PathBuf::from(String::from_utf16(&system[..len]).ok()?)
        .join("WindowsPowerShell/v1.0/powershell.exe");
    let mut cmd = Command::new(shell);
    cmd.creation_flags(0x08000000)
        .args(["-NoProfile", "-NonInteractive", "-File"])
        .arg(&script)
        .args(["-Mode", &j.mode, "-Lang", &j.lang])
        .current_dir(script.parent()?);
    if let Some(release) = &j.release {
        cmd.args(["-Release", release]);
    }
    let out = cmd.output().ok()?;
    if !out.status.success() || out.stdout.len() > 16384 {
        return None;
    }
    let reply: Reply = serde_json::from_slice(&out.stdout).ok()?;
    if !reply.code.starts_with("LR_UPDATE_")
        || !reply
            .code
            .bytes()
            .all(|c| c.is_ascii_uppercase() || c == b'_' || c.is_ascii_digit())
        || !matches!(
            reply.status.as_str(),
            "OK" | "CURRENT" | "UNCONFIGURED" | "UPDATE" | "ERROR"
        )
        || (reply.status == "UPDATE" && !reply.release.as_deref().is_some_and(valid_hash))
    {
        return None;
    }
    Some(reply)
}
fn run(j: &Job, progress: &Path) -> Reply {
    let en = j.lang == "en";
    if j.version != 1 || !matches!(j.lang.as_str(), "en" | "pl") {
        return error("LR_JOB_FORMAT", en);
    }
    match j.mode.as_str() {
        "check" | "install" => {
            if j.mode == "install" && !j.release.as_deref().is_some_and(valid_hash) {
                return error("LR_UPDATE_RELEASE", en);
            }
            if j.mode == "check" && j.release.is_some() {
                return error("LR_JOB_FORMAT", en);
            }
            return update(j).unwrap_or_else(|| error("LR_UPDATE_CLIENT", en));
        }
        "generate" | "ratings" | "replace" => {}
        _ => return error("LR_JOB_FORMAT", en),
    }
    let Some(source) = j.folder.as_deref().filter(|p| absolute(p)) else {
        return error("LR_JOB_FORMAT", en);
    };
    if j.destination.as_deref().is_some_and(|p| !absolute(p)) {
        return error("LR_JOB_FORMAT", en);
    }
    if j.photos.is_empty() || j.photos.len() > 50000 {
        return error("LR_JOB_SELECTION", en);
    }
    let mut seen = HashSet::new();
    let mut ratings = BTreeMap::new();
    for photo in &j.photos {
        if photo.rating > 5
            || photo.name.is_empty()
            || photo.name.contains(['\\', '/', ':'])
            || photo.name.contains(char::is_control)
            || !engine::supported_source(Path::new(&photo.name))
            || !seen.insert(photo.name.to_lowercase())
        {
            return error("LR_JOB_SELECTION", en);
        }
        ratings.insert(photo.name.clone(), (photo.rating, photo.selected));
    }
    let mut channel = File::create_new(progress).ok();
    let mut last = None;
    let result = engine::lightroom(
        source,
        j.destination.as_deref(),
        j.quality.unwrap_or(80),
        &ratings,
        &j.mode,
        &AtomicBool::new(false),
        |p| {
            if let Some(f) = &mut channel
                && (p.processed == p.total
                    || last.is_none_or(|t: std::time::Instant| t.elapsed().as_millis() >= 250))
            {
                let _ = f
                    .rewind()
                    .and_then(|_| write!(f, "{}/{}", p.processed, p.total));
                last = Some(std::time::Instant::now());
            }
        },
    );
    if let Some(f) = channel {
        drop(f);
        let _ = fs::remove_file(progress);
    }
    let s = match result {
        Ok(s) => s,
        Err(message) => return error(code_from(&message), en),
    };
    let failed = s.cancelled
        || s.failed != 0
        || !s.errors.is_empty()
        || s.total == 0
        || s.available_output.is_none();
    if !s.failed_files.is_empty()
        && let Ok(mut f) = File::create_new(progress.with_extension("failed"))
    {
        for name in &s.failed_files {
            if let Some(leaf) = Path::new(name).file_name() {
                let _ = writeln!(f, "{}", one_line(&leaf.to_string_lossy()));
            }
        }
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
        id: None,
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
fn read_job(path: &Path) -> io::Result<Vec<u8>> {
    let mut f = File::options()
        .read(true)
        .share_mode(0)
        .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
        .open(path)?;
    let m = f.metadata()?;
    if !m.is_file()
        || m.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0
        || m.len() > 8 * 1024 * 1024
    {
        return Err(io::Error::other("LR_JOB_INVALID"));
    }
    let mut bytes = Vec::new();
    f.read_to_end(&mut bytes)?;
    drop(f);
    fs::remove_file(path)?;
    Ok(bytes)
}
fn report(id: &str, reply: &Reply, mode: &str) -> Option<PathBuf> {
    let dir = PathBuf::from(std::env::var_os("LOCALAPPDATA")?).join("PreviewGenerator/Logs");
    fs::create_dir_all(&dir).ok()?;
    if fs::symlink_metadata(&dir).ok()?.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0 {
        return None;
    }
    let path = dir.join(format!("job-{id}.json"));
    let data = serde_json::json!({"component":"PreviewGeneratorWorker","version":env!("CARGO_PKG_VERSION"),"stage":mode,"job_id":id,"code":reply.code,"event_id":reply.id,"unix_time":SystemTime::now().duration_since(UNIX_EPOCH).ok()?.as_secs()});
    let mut file = File::create_new(&path).ok()?;
    file.write_all(data.to_string().as_bytes()).ok()?;
    // Only rotate generated job records. Never touch photos, reports in a session or unknown files.
    let mut reports: Vec<_> = fs::read_dir(&dir)
        .ok()?
        .flatten()
        .filter_map(|entry| {
            let name = entry.file_name();
            let other = name.to_str()?.strip_prefix("job-")?.strip_suffix(".json")?;
            let meta = entry.metadata().ok()?;
            if valid_id(other)
                && other != id
                && meta.is_file()
                && meta.len() < 4096
                && meta.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT == 0
            {
                Some((meta.modified().ok()?, entry.path()))
            } else {
                None
            }
        })
        .collect();
    reports.sort_by_key(|r| r.0);
    for (_, old) in reports.iter().take(reports.len().saturating_sub(255)) {
        let Ok(payload) = fs::read(old) else { continue };
        if let Ok(doc) = serde_json::from_slice::<serde_json::Value>(&payload)
            && doc["component"] == "PreviewGeneratorWorker"
        {
            let _ = fs::remove_file(old);
        }
    }
    Some(path)
}
fn one_line(s: &str) -> String {
    s.replace(char::is_control, " ")
}
fn bridge(id: &str) -> io::Result<bool> {
    let base = std::env::temp_dir().join(format!("preview-{id}"));
    let input = base.with_extension("json");
    let result = base.with_extension("result");
    if result.try_exists()? {
        return Err(io::Error::other("LR_JOB_EXISTS"));
    }
    let job = read_job(&input)
        .ok()
        .and_then(|b| serde_json::from_slice::<Job>(&b).ok());
    let mut reply = if let Some(j) = &job {
        std::panic::catch_unwind(|| run(j, &base.with_extension("progress")))
            .unwrap_or_else(|_| error("LR_WORKER_PANIC", j.lang == "en"))
    } else {
        error("LR_JOB_FORMAT", false)
    };
    let failed = reply.status == "ERROR";
    if failed {
        let mode = job
            .as_ref()
            .map(|j| j.mode.as_str())
            .filter(|m| matches!(*m, "generate" | "replace" | "ratings" | "install" | "check"))
            .unwrap_or("parse");
        let incident = report(id, &reply, mode);
        if reply.report.is_none() {
            reply.report = incident;
        }
        if reply.id.is_none() {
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
    let mut f = File::create_new(&result)?;
    writeln!(f, "{}", lines.join("\n"))?;
    Ok(!failed)
}
fn main() {
    let args: Vec<_> = std::env::args_os().skip(1).collect();
    if let [option, id] = args.as_slice()
        && option == "--job"
        && let Some(id) = id.to_str()
        && valid_id(id)
    {
        std::process::exit(match bridge(id) {
            Ok(true) => 0,
            Ok(false) => 1,
            Err(_) => 2,
        });
    }
    std::process::exit(2)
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
