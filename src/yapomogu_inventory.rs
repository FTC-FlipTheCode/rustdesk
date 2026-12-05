//! [yapomogu] Software inventory and Windows updates (task 26 in yapomogu-rustdesk-platform), by the service.
//!
//! Once a day (`software_s` from the bridge's config, task 25) a PowerShell script reads the programs from
//! the registry's Uninstall keys (64- and 32-bit HKLM and every user profile in HKU) and the Windows Update
//! state (pending updates, the last install, a pending reboot). The bridge gets the list's hash first and
//! the list itself only when the hash changed. «Мало трафика»: Windows Update is searched offline only.

use crate::yapomogu_jobs as jobs;
use hbb_common::{config::Config, log, ResultType};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::{
    fs,
    io::Write,
    os::windows::process::CommandExt,
    process::{Command, Stdio},
    sync::Once,
    thread,
    time::{Duration, Instant},
};

const SCRIPT_TIMEOUT: Duration = Duration::from_secs(900);
const RETRY: Duration = Duration::from_secs(3600);
const PAUSED_WAIT: Duration = Duration::from_secs(900);

static START: Once = Once::new();

pub fn start() {
    if !crate::platform::is_root() {
        return;
    }
    START.call_once(|| {
        thread::spawn(run);
    });
}

fn run() {
    // Well after the jobs and checks threads; the fleet spread over 15 min.
    thread::sleep(Duration::from_secs(300) + jobs::jitter(900));
    loop {
        let cfg = jobs::server_config();
        let wait = if cfg.paused {
            PAUSED_WAIT
        } else {
            match once(cfg.limit_data) {
                Ok(()) => Duration::from_secs(cfg.software_s) + jobs::jitter(cfg.software_s / 10),
                Err(e) => {
                    log::warn!("yp inventory: {}", e);
                    RETRY + jobs::jitter(600)
                }
            }
        };
        thread::sleep(wait);
    }
}

fn endpoint() -> Option<(String, String)> {
    let base = jobs::api_base();
    let id = Config::get_id();
    let secret = jobs::load_secret()?;
    if !base.starts_with("https://") || id.is_empty() {
        return None;
    }
    Some((format!("{}/api/device/{}/software", base, id), secret))
}

fn once(limit_data: bool) -> ResultType<()> {
    let Some((url, secret)) = endpoint() else { return Ok(()) }; // not enrolled yet
    let args: &[&str] = if limit_data { &["-Offline"] } else { &[] };
    let text = run_ps_to_file(INVENTORY_PS, args)
        .map_err(|e| hbb_common::anyhow::anyhow!("script: {}", e))?;
    let v: Value = serde_json::from_str(text.trim_start_matches('\u{feff}').trim())?;
    let items = match &v["items"] {
        Value::Array(a) => Value::Array(a.clone()),
        Value::Object(_) => Value::Array(vec![v["items"].clone()]), // PowerShell unwraps a single item
        _ => Value::Array(vec![]),
    };
    let updates = v["updates"].clone();
    let hash = hex(&Sha256::digest(serde_json::to_vec(&items)?));
    let post = |body: &Value| -> ResultType<Value> {
        let resp = jobs::client(&url)?
            .post(&url)
            .timeout(Duration::from_secs(120))
            .header("X-Service-Secret", &secret)
            .json(body)
            .send()?;
        if !resp.status().is_success() {
            hbb_common::anyhow::bail!("software answered {}", resp.status().as_u16());
        }
        Ok(resp.json()?)
    };
    let answer = post(&json!({ "hash": hash, "updates": updates }))?;
    if answer["need_items"].as_bool().unwrap_or(false) {
        post(&json!({ "hash": hash, "items": items, "updates": updates }))?;
        log::info!("yp inventory: list sent ({} programs)", items.as_array().map_or(0, |a| a.len()));
    }
    Ok(())
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{:02x}", b)).collect()
}

/// Runs the script with `-Out <file>` and returns that file (UTF-8 JSON): stdout would be cut and OEM-decoded.
fn run_ps_to_file(body: &str, args: &[&str]) -> Result<String, String> {
    let dir = std::env::temp_dir().join(format!("yp-inv-{:08x}", hbb_common::rand::random::<u32>()));
    fs::create_dir(&dir).map_err(|e| format!("dir: {}", e))?;
    let script = dir.join("inventory.ps1");
    let out = dir.join("out.json");
    let result = (|| {
        let mut f = fs::OpenOptions::new().write(true).create_new(true).open(&script).map_err(|e| e.to_string())?;
        f.write_all(b"\xEF\xBB\xBF").and_then(|_| f.write_all(jobs::PRELUDE.as_bytes())).and_then(|_| f.write_all(body.as_bytes()))
            .map_err(|e| e.to_string())?;
        drop(f);
        let mut child = Command::new(jobs::powershell_exe())
            .args(["-NoLogo", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File"])
            .arg(&script)
            .arg("-Out")
            .arg(&out)
            .args(args)
            .current_dir(&dir)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .creation_flags(jobs::CREATE_NO_WINDOW)
            .spawn()
            .map_err(|e| format!("powershell: {}", e))?;
        let started = Instant::now();
        loop {
            match child.try_wait() {
                Ok(Some(_)) => break,
                Ok(None) => {}
                Err(e) => return Err(e.to_string()),
            }
            if started.elapsed() > SCRIPT_TIMEOUT {
                jobs::kill_tree(child.id());
                let _ = child.wait();
                return Err(format!("дольше {} с", SCRIPT_TIMEOUT.as_secs()));
            }
            thread::sleep(Duration::from_millis(500));
        }
        fs::read_to_string(&out).map_err(|e| format!("result: {}", e))
    })();
    let _ = fs::remove_dir_all(&dir);
    result
}

const INVENTORY_PS: &str = r#"param([string]$Out, [switch]$Offline)
$ErrorActionPreference = 'SilentlyContinue'
$keys = @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
          'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*')
Get-ChildItem 'Registry::HKEY_USERS' | Where-Object { $_.PSChildName -match '^S-1-5-21-[\d-]+$' } | ForEach-Object {
  $keys += "Registry::HKEY_USERS\$($_.PSChildName)\Software\Microsoft\Windows\CurrentVersion\Uninstall\*"
}
$seen = @{}
$items = New-Object System.Collections.ArrayList
foreach ($k in $keys) {
  foreach ($p in @(Get-ItemProperty $k)) {
    if (-not $p.DisplayName -or $p.SystemComponent -eq 1 -or $p.ParentKeyName -or $p.ReleaseType -match 'Update|Hotfix') { continue }
    $name = ([string]$p.DisplayName).Trim(); $ver = ([string]$p.DisplayVersion).Trim()
    $id = "$name|$ver"
    if ($seen.ContainsKey($id)) { continue }
    $seen[$id] = 1
    $date = ''
    if ([string]$p.InstallDate -match '^(\d{4})(\d{2})(\d{2})$') { $date = "$($Matches[1])-$($Matches[2])-$($Matches[3])" }
    [void]$items.Add([ordered]@{ name = $name; version = $ver; publisher = ([string]$p.Publisher).Trim(); installed_on = $date })
  }
}
$sorted = @($items | Sort-Object { $_.name }, { $_.version })
$wu = [ordered]@{}
try {
  $searcher = (New-Object -ComObject Microsoft.Update.Session).CreateUpdateSearcher()
  if ($Offline) { $searcher.Online = $false }
  $r = $searcher.Search("IsInstalled=0 and IsHidden=0 and Type='Software'")
  $list = New-Object System.Collections.ArrayList; $sec = 0
  foreach ($u in $r.Updates) {
    $isSec = $false
    foreach ($c in $u.Categories) { if ($c.Name -eq 'Security Updates') { $isSec = $true } }
    if ($isSec) { $sec++ }
    $kb = ''; if ($u.KBArticleIDs.Count -gt 0) { $kb = 'KB' + $u.KBArticleIDs.Item(0) }
    if ($list.Count -lt 30) { [void]$list.Add([ordered]@{ kb = $kb; title = [string]$u.Title; security = $isSec }) }
  }
  $wu.pending = [int]$r.Updates.Count; $wu.pending_security = $sec; $wu.pending_list = @($list)
} catch { $wu.error = [string]$_.Exception.Message }
try {
  $last = (New-Object -ComObject Microsoft.Update.AutoUpdate).Results.LastInstallationSuccessDate
  if ($last) { $wu.last_installed = ([datetime]$last).ToString('yyyy-MM-dd') }
} catch {}
$wu.reboot_required = [bool]((Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') -or
  (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending'))
$json = [ordered]@{ items = $sorted; updates = $wu } | ConvertTo-Json -Depth 5 -Compress
[System.IO.File]::WriteAllText($Out, $json, (New-Object System.Text.UTF8Encoding($false)))
"#;
