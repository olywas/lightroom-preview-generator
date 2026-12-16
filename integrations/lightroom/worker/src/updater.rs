use super::{Job, Reply, channel_disabled, error, valid_hash};
use std::io::Read;
use std::os::windows::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

const CONFIG: &str = "LR_UPDATE_CONFIG";
const MISSING: &str = "LR_UPDATE_COMPONENT_MISSING";
const START: &str = "LR_UPDATE_START";
const INVALID: &str = "LR_UPDATE_RESPONSE";
const EXIT: &str = "LR_UPDATE_EXIT";
const TIMEOUT: &str = "LR_UPDATE_TIMEOUT";
const OUTPUT_LIMIT: usize = 16384;

pub(super) fn run(j: &Job) -> Reply {
    invoke(j).unwrap_or_else(|code| error(code, j.lang == "en"))
}

fn native_download(config: &serde_json::Value) -> bool {
    config["deliveryMode"] == "download"
        && (config["installerSignerSha256"].is_null()
            || config["installerSignerSha256"]
                .as_array()
                .is_some_and(Vec::is_empty))
}

fn invoke(j: &Job) -> Result<Reply, &'static str> {
    let dir = std::env::current_exe()
        .map_err(|_| MISSING)?
        .parent()
        .ok_or(MISSING)?
        .join("updates");
    invoke_in(j, &dir)
}

fn invoke_in(j: &Job, dir: &Path) -> Result<Reply, &'static str> {
    let file = std::fs::File::open(dir.join("Release.json")).map_err(|_| CONFIG)?;
    let mut bytes = Vec::new();
    file.take(8193)
        .read_to_end(&mut bytes)
        .map_err(|_| CONFIG)?;
    if bytes.len() > 8192 {
        return Err(CONFIG);
    }
    let config: serde_json::Value =
        serde_json::from_slice(bytes.strip_prefix(&[0xEF, 0xBB, 0xBF]).unwrap_or(&bytes))
            .map_err(|_| CONFIG)?;
    if channel_disabled(&config) {
        return Ok(Reply {
            status:"UNCONFIGURED".into(),code:"LR_UPDATE_UNCONFIGURED".into(),
            message: if j.lang=="en"{"This build has no update channel. Use the latest installer from the publisher."}
            else{"Ta wersja nie ma podłączonego kanału aktualizacji. Użyj nowszego instalatora od wydawcy."}.into(),
            client_event_id:None,release:None,output:None,report:None,extra_line:None
        });
    }
    let installed = config["installedVersion"].as_str().ok_or(CONFIG)?;
    if installed != env!("CARGO_PKG_VERSION") {
        return Err("LR_UPDATE_VERSION_MISMATCH");
    }
    // Never fall back to another delivery mode when a verification component is missing.
    let mut cmd = if native_download(&config) {
        let client = dir.join("PreviewGeneratorUpdate.exe");
        require_file(&client)?;
        Command::new(client)
    } else {
        // Preserve Authenticode pin checks and authenticated GitHub CLI channels.
        let script = dir.join("Update.ps1");
        require_file(&script)?;
        require_file(&dir.join("UpdateCore.psm1"))?;
        let mut system = [0u16; 512];
        let len = unsafe {
            windows_sys::Win32::System::SystemInformation::GetSystemDirectoryW(
                system.as_mut_ptr(),
                512,
            )
        } as usize;
        if len == 0 || len >= system.len() {
            return Err(START);
        }
        let shell = PathBuf::from(String::from_utf16(&system[..len]).map_err(|_| START)?)
            .join("WindowsPowerShell/v1.0/powershell.exe");
        let mut ps = Command::new(shell);
        ps.args(["-NoProfile", "-NonInteractive", "-File"])
            .arg(script);
        ps
    };
    cmd.current_dir(dir)
        .args(["-Mode", &j.mode, "-Lang", &j.lang]);
    if let Some(release) = &j.release {
        cmd.args(["-Release", release]);
    }
    let timeout = Duration::from_secs(if j.mode == "install" { 165 } else { 35 });
    let stdout = read_child(cmd, timeout)?;
    let mut reply: Reply = serde_json::from_slice(&stdout).map_err(|_| INVALID)?;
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
        return Err(INVALID);
    }
    if let Some(client_event_id) = &reply.client_event_id {
        if client_event_id.len() != 32 || !client_event_id.bytes().all(|c| c.is_ascii_hexdigit()) {
            return Err(INVALID);
        }
        // The standalone clients include their ID in the message. Lightroom shows the job ID.
        let suffix = format!(" [{} / {client_event_id}]", reply.code);
        if reply.message.ends_with(&suffix) {
            reply.message.truncate(reply.message.len() - suffix.len());
        }
    }
    Ok(reply)
}

fn require_file(path: &Path) -> Result<(), &'static str> {
    if path
        .symlink_metadata()
        .is_ok_and(|m| m.is_file() && m.len() > 0)
    {
        Ok(())
    } else {
        Err(MISSING)
    }
}

// Drain the pipe while waiting. A frozen child must not keep Lightroom or setup busy forever.
fn read_child(mut cmd: Command, timeout: Duration) -> Result<Vec<u8>, &'static str> {
    let mut child = cmd
        .creation_flags(0x08000000)
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .stdout(Stdio::piped())
        .spawn()
        .map_err(|_| START)?;
    let stdout = child.stdout.take().ok_or(START)?;
    let start = Instant::now();
    let (sender, receiver) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        let mut out = Vec::new();
        let result = stdout
            .take((OUTPUT_LIMIT + 1) as u64)
            .read_to_end(&mut out)
            .map(|_| out);
        let _ = sender.send(result);
    });
    let status = loop {
        match child.try_wait() {
            Ok(Some(s)) => break s,
            Ok(None) if start.elapsed() < timeout => std::thread::sleep(Duration::from_millis(40)),
            result => {
                let _ = child.kill();
                let _ = child.wait();
                return Err(if result.is_ok() { TIMEOUT } else { EXIT });
            }
        }
    };
    if !status.success() {
        return Err(EXIT);
    }
    let out = receiver
        .recv_timeout(timeout.saturating_sub(start.elapsed()))
        .map_err(|_| TIMEOUT)?
        .map_err(|_| INVALID)?;
    if out.len() > OUTPUT_LIMIT {
        return Err(INVALID);
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn check_with_config(config: serde_json::Value) -> Result<Reply, &'static str> {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("Release.json"), config.to_string()).unwrap();
        let job = serde_json::from_value(json!({"version":1,"lang":"en","mode":"check"})).unwrap();
        invoke_in(&job, dir.path())
    }

    #[test]
    fn rejects_a_different_version_for_an_active_channel_before_selecting_the_client() {
        let config = json!({
            "installedVersion":"0.0.0",
            "deliveryMode":"download",
            "feedUrl":"https://example.test/latest.p7m"
        });
        assert_eq!(
            check_with_config(config).err(),
            Some("LR_UPDATE_VERSION_MISMATCH")
        );
    }

    #[test]
    fn detects_missing_client_for_a_matching_version() {
        let config = json!({
            "installedVersion":env!("CARGO_PKG_VERSION"),
            "deliveryMode":"download",
            "feedUrl":"https://example.test/latest.p7m"
        });
        assert_eq!(check_with_config(config).err(), Some(MISSING));
    }

    #[test]
    fn detects_invalid_active_channel_version() {
        let config = json!({
            "installedVersion":false,
            "deliveryMode":"download",
            "feedUrl":"https://example.test/latest.p7m"
        });
        assert_eq!(check_with_config(config).err(), Some(CONFIG));
    }

    #[test]
    fn leaves_the_offline_template_unconfigured() {
        let config = json!({
            "installedVersion":"0.0.0",
            "feedUrl":null,
            "manifestSignerSha256":[],
            "installerSignerSha256":[]
        });
        assert_eq!(
            check_with_config(config).ok().unwrap().status,
            "UNCONFIGURED"
        );
    }

    #[test]
    fn download_client_never_ignores_an_authenticode_pin() {
        assert!(native_download(
            &json!({"deliveryMode":"download","installerSignerSha256":[]})
        ));
        assert!(!native_download(
            &json!({"deliveryMode":"download","installerSignerSha256":["a".repeat(64)]})
        ));
        assert!(!native_download(&json!({"deliveryMode":"install"})));
        assert!(!native_download(&json!({"githubRepository":"test/owner"})));
    }
}
