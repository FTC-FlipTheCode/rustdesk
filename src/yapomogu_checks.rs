//! [yapomogu] Monitoring checks (task 21 in yapomogu-rustdesk-platform), run by the installed service.
//!
//! The bridge owns the rules (what, thresholds, how often, failures in a row); this thread fetches the
//! list for this PC (`GET /api/device/{id}/checks`, ETag), runs each check on its interval and reports
//! `POST /api/device/{id}/checks/results` — only on a status change, while the failures in a row climb to
//! the rule's threshold, or every `report_every_s` as a heartbeat. Same secret and server as remote jobs.
//!
//! Checks: cpu (average over ~40 s), memory, service (`sc query`), eventlog (Get-WinEvent), ping, script
//! (a PowerShell check from the bridge's library: exit 0 ok, 1 warning, other error). Script checks obey
//! the remote-jobs kill switch.

use crate::yapomogu_jobs as jobs;
use hbb_common::{config::Config, log};
use serde_json::{json, Value};
use std::{
    collections::HashMap,
    fs,
    io::Write,
    os::windows::process::CommandExt,
    process::{Command, Stdio},
    sync::Once,
    thread,
    time::{Duration, Instant},
};

const TICK: Duration = Duration::from_secs(15);
const DEFAULT_REPORT_EVERY: u64 = 1800;
const CPU_SAMPLES: u32 = 5;
const CPU_STEP: Duration = Duration::from_secs(10);
const SCRIPT_TIMEOUT_MAX: u64 = 300;
const TEXT_MAX: usize = 300;

static START: Once = Once::new();

pub fn start() {
    if !crate::platform::is_root() {
        return;
    }
    START.call_once(|| {
        thread::spawn(run);
    });
}

#[derive(Clone)]
struct Check {
    key: String,
    kind: String,
    target: String,
    params: Value,
    warn_at: Option<f64>,
    error_at: Option<f64>,
    fails_before_alert: u32,
    interval: Duration,
    script: Option<Value>,
}

#[derive(Default)]
struct State {
    next_run: Option<Instant>,
    status: String,
    fails: u32,
    reported_status: String,
    reported_fails: u32,
    reported_at: Option<Instant>,
}

struct Outcome {
    status: &'static str,
    value: Option<f64>,
    text: String,
}

impl Outcome {
    fn unknown(text: impl Into<String>) -> Self {
        Outcome { status: "unknown", value: None, text: text.into() }
    }
}

fn run() {
    // After the jobs thread (it enrols the service), spread over the fleet.
    thread::sleep(Duration::from_secs(60) + jobs::jitter(120));
    let mut checks: Vec<Check> = Vec::new();
    let mut etag = String::new();
    let mut report_every = DEFAULT_REPORT_EVERY;
    let mut fetched_at: Option<Instant> = None;
    let mut states: HashMap<String, State> = HashMap::new();
    loop {
        // Task 25: the bridge sets how often the rules are fetched, and can pause the whole fleet.
        let server = jobs::server_config();
        if server.paused {
            thread::sleep(TICK * 4);
            continue;
        }
        let config_every = Duration::from_secs(server.checks_poll_s);
        if fetched_at.map_or(true, |t| t.elapsed() >= config_every) {
            match fetch(&etag) {
                Ok(Some((list, tag, every))) => {
                    checks = list;
                    etag = tag;
                    report_every = every;
                    states.retain(|k, _| checks.iter().any(|c| &c.key == k));
                }
                Ok(None) => {} // 304 or not enrolled yet
                Err(e) => log::warn!("yp checks: {}", e),
            }
            fetched_at = Some(Instant::now());
        }
        let mut results = Vec::new();
        for check in &checks {
            let st = states.entry(check.key.clone()).or_default();
            let now = Instant::now();
            let due = *st.next_run.get_or_insert_with(|| now + jobs::jitter(check.interval.as_secs().min(300)));
            if now < due {
                continue;
            }
            st.next_run = Some(now + check.interval);
            let out = run_check(check);
            st.fails = if out.status == "warning" || out.status == "error" { st.fails + 1 } else { 0 };
            st.status = out.status.to_owned();
            if should_report(st, check.fails_before_alert, report_every) {
                st.reported_status = st.status.clone();
                st.reported_fails = st.fails;
                st.reported_at = Some(Instant::now());
                let text: String = out.text.chars().take(TEXT_MAX).collect();
                results.push(json!({"key": check.key, "status": out.status, "value": out.value,
                                    "text": text, "fails": st.fails}));
            }
        }
        if !results.is_empty() {
            if let Err(e) = send(&results) {
                log::warn!("yp checks: results not sent: {}", e);
                // Report them again next time: forget that they went out.
                for r in &results {
                    if let Some(st) = r["key"].as_str().and_then(|k| states.get_mut(k)) {
                        st.reported_at = None;
                        st.reported_status.clear();
                    }
                }
            }
        }
        thread::sleep(TICK);
    }
}

/// On a status change, while the failures climb to the alert threshold, and as a heartbeat.
fn should_report(st: &State, fails_before_alert: u32, report_every_s: u64) -> bool {
    if st.status != st.reported_status {
        return true;
    }
    if st.fails > st.reported_fails && st.reported_fails < fails_before_alert.max(1) {
        return true;
    }
    st.reported_at.map_or(true, |t| t.elapsed() >= Duration::from_secs(report_every_s))
}

fn endpoint(path: &str) -> Option<(String, String)> {
    let base = jobs::api_base();
    let id = Config::get_id();
    let secret = jobs::load_secret()?;
    if !base.starts_with("https://") || id.is_empty() {
        return None;
    }
    Some((format!("{}/api/device/{}/{}", base, id, path), secret))
}

type Fetched = (Vec<Check>, String, u64);

fn fetch(etag: &str) -> hbb_common::ResultType<Option<Fetched>> {
    let Some((url, secret)) = endpoint("checks") else { return Ok(None) };
    let mut req = jobs::client(&url)?.get(&url).timeout(Duration::from_secs(60)).header("X-Service-Secret", &secret);
    if !etag.is_empty() {
        req = req.header("If-None-Match", etag);
    }
    let resp = req.send()?;
    match resp.status().as_u16() {
        304 => Ok(None),
        200 => {
            let tag = resp.headers().get("etag").and_then(|v| v.to_str().ok()).unwrap_or_default().to_owned();
            let body: Value = resp.json()?;
            let every = body["report_every_s"].as_u64().unwrap_or(DEFAULT_REPORT_EVERY).clamp(300, 86_400);
            let list = body["checks"].as_array().map(|a| a.iter().filter_map(parse_check).collect()).unwrap_or_default();
            Ok(Some((list, tag, every)))
        }
        401 | 403 | 404 => Ok(None), // the jobs thread re-enrols
        code => hbb_common::anyhow::bail!("checks answered {}", code),
    }
}

fn parse_check(v: &Value) -> Option<Check> {
    Some(Check {
        key: v["key"].as_str()?.to_owned(),
        kind: v["kind"].as_str()?.to_owned(),
        target: v["target"].as_str().unwrap_or_default().to_owned(),
        params: v["params"].clone(),
        warn_at: v["warn_at"].as_f64(),
        error_at: v["error_at"].as_f64(),
        fails_before_alert: v["fails_before_alert"].as_u64().unwrap_or(1).clamp(1, 100) as u32,
        interval: Duration::from_secs(v["interval_s"].as_u64().unwrap_or(300).clamp(60, 86_400)),
        script: v.get("script").filter(|s| s.is_object()).cloned(),
    })
}

fn send(results: &[Value]) -> hbb_common::ResultType<()> {
    let Some((url, secret)) = endpoint("checks/results") else { return Ok(()) };
    let resp = jobs::client(&url)?
        .post(&url)
        .timeout(Duration::from_secs(60))
        .header("X-Service-Secret", &secret)
        .json(&json!({ "results": results }))
        .send()?;
    if !resp.status().is_success() {
        hbb_common::anyhow::bail!("results answered {}", resp.status().as_u16());
    }
    Ok(())
}

fn status_for(value: f64, warn_at: Option<f64>, error_at: Option<f64>) -> &'static str {
    if error_at.map_or(false, |e| value >= e) {
        "error"
    } else if warn_at.map_or(false, |w| value >= w) {
        "warning"
    } else {
        "ok"
    }
}

fn run_check(c: &Check) -> Outcome {
    match c.kind.as_str() {
        "cpu" => match cpu_percent() {
            Some(v) => Outcome { status: status_for(v, c.warn_at, c.error_at), value: Some(v), text: format!("{:.0} %", v) },
            None => Outcome::unknown("нет данных о процессоре"),
        },
        "memory" => match memory_percent() {
            Some(v) => Outcome { status: status_for(v, c.warn_at, c.error_at), value: Some(v), text: format!("{:.0} %", v) },
            None => Outcome::unknown("нет данных о памяти"),
        },
        "service" => service(&c.target),
        "ping" => ping(&c.target),
        "eventlog" => eventlog(c),
        "script" => script_check(c),
        other => Outcome::unknown(format!("неизвестная проверка {}", other)),
    }
}

// ── cpu / memory (kernel32, no extra crates) ──────────────────────────────────

#[repr(C)]
#[derive(Default, Clone, Copy)]
struct FileTime {
    low: u32,
    high: u32,
}

impl FileTime {
    fn ticks(self) -> u64 {
        ((self.high as u64) << 32) | self.low as u64
    }
}

#[repr(C)]
struct MemoryStatusEx {
    length: u32,
    memory_load: u32,
    total_phys: u64,
    avail_phys: u64,
    total_page_file: u64,
    avail_page_file: u64,
    total_virtual: u64,
    avail_virtual: u64,
    avail_extended_virtual: u64,
}

extern "system" {
    fn GetSystemTimes(idle: *mut FileTime, kernel: *mut FileTime, user: *mut FileTime) -> i32;
    fn GlobalMemoryStatusEx(status: *mut MemoryStatusEx) -> i32;
}

fn system_times() -> Option<(u64, u64)> {
    let (mut idle, mut kernel, mut user) = (FileTime::default(), FileTime::default(), FileTime::default());
    let ok = unsafe { GetSystemTimes(&mut idle, &mut kernel, &mut user) };
    // Kernel time includes idle time.
    (ok != 0).then(|| (idle.ticks(), kernel.ticks() + user.ticks()))
}

/// Average load over CPU_SAMPLES steps: one busy moment is not a problem, a busy minute is.
fn cpu_percent() -> Option<f64> {
    let (mut idle0, mut total0) = system_times()?;
    let mut sum = 0.0;
    for _ in 0..CPU_SAMPLES {
        thread::sleep(CPU_STEP);
        let (idle1, total1) = system_times()?;
        let (di, dt) = (idle1.saturating_sub(idle0), total1.saturating_sub(total0));
        sum += if dt == 0 { 0.0 } else { 100.0 * (1.0 - di as f64 / dt as f64) };
        idle0 = idle1;
        total0 = total1;
    }
    Some((sum / CPU_SAMPLES as f64).clamp(0.0, 100.0))
}

fn memory_percent() -> Option<f64> {
    let mut m = MemoryStatusEx {
        length: std::mem::size_of::<MemoryStatusEx>() as u32,
        memory_load: 0,
        total_phys: 0,
        avail_phys: 0,
        total_page_file: 0,
        avail_page_file: 0,
        total_virtual: 0,
        avail_virtual: 0,
        avail_extended_virtual: 0,
    };
    if unsafe { GlobalMemoryStatusEx(&mut m) } == 0 || m.total_phys == 0 {
        return None;
    }
    Some(100.0 * (1.0 - m.avail_phys as f64 / m.total_phys as f64))
}

// ── service / ping ────────────────────────────────────────────────────────────

fn safe_name(s: &str) -> bool {
    !s.is_empty() && s.len() <= 256 && s.chars().all(|c| c.is_alphanumeric() || " _.-$@".contains(c))
}

fn safe_host(s: &str) -> bool {
    !s.is_empty() && s.len() <= 253 && !s.starts_with('-') && s.chars().all(|c| c.is_ascii_alphanumeric() || ".-:".contains(c))
}

/// `sc query` prints "STATE : 4  RUNNING" in any language; the number is what counts.
fn sc_state(output: &str) -> Option<u32> {
    output.lines().find(|l| l.contains(':') && l.trim_start().to_uppercase().starts_with("STATE")).and_then(|l| {
        l.split(':').nth(1)?.split_whitespace().next()?.parse().ok()
    })
}

fn service(name: &str) -> Outcome {
    if !safe_name(name) {
        return Outcome::unknown("недопустимое имя службы");
    }
    let out = Command::new("sc").args(["query", name]).creation_flags(jobs::CREATE_NO_WINDOW).output();
    let Ok(out) = out else { return Outcome::unknown("sc не запустился") };
    let text = String::from_utf8_lossy(&out.stdout);
    match (out.status.code(), sc_state(&text)) {
        (Some(1060), _) => Outcome { status: "error", value: None, text: "служба не установлена".into() },
        (_, Some(4)) => Outcome { status: "ok", value: Some(4.0), text: "работает".into() },
        (_, Some(2)) | (_, Some(3)) => Outcome { status: "ok", value: None, text: "запускается или останавливается".into() },
        (_, Some(n)) => Outcome { status: "error", value: Some(n as f64), text: "остановлена".into() },
        _ => Outcome::unknown("состояние службы не прочитано"),
    }
}

fn ping(host: &str) -> Outcome {
    if !safe_host(host) {
        return Outcome::unknown("недопустимый адрес");
    }
    let status = Command::new("ping")
        .args(["-n", "2", "-w", "1500", host])
        .creation_flags(jobs::CREATE_NO_WINDOW)
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status();
    match status {
        Ok(s) if s.success() => Outcome { status: "ok", value: None, text: "отвечает".into() },
        Ok(_) => Outcome { status: "error", value: None, text: "не отвечает".into() },
        Err(_) => Outcome::unknown("ping не запустился"),
    }
}

// ── PowerShell: event log and script checks ───────────────────────────────────

/// Runs a PowerShell text with arguments in a fresh SYSTEM temp dir; (exit code, stdout).
fn run_ps(body: &str, args: &[String], timeout: Duration) -> Result<(i32, String), String> {
    let dir = std::env::temp_dir().join(format!("yp-check-{:08x}", hbb_common::rand::random::<u32>()));
    fs::create_dir(&dir).map_err(|e| format!("dir: {}", e))?;
    let script = dir.join("check.ps1");
    let written = fs::OpenOptions::new().write(true).create_new(true).open(&script).and_then(|mut f| {
        f.write_all(b"\xEF\xBB\xBF")?;
        f.write_all(jobs::PRELUDE.as_bytes())?;
        f.write_all(body.as_bytes())
    });
    if let Err(e) = written {
        let _ = fs::remove_dir_all(&dir);
        return Err(format!("script file: {}", e));
    }
    let child = Command::new(jobs::powershell_exe())
        .args(["-NoLogo", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File"])
        .arg(&script)
        .args(args)
        .current_dir(&dir)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .creation_flags(jobs::CREATE_NO_WINDOW)
        .spawn();
    let mut child = match child {
        Ok(c) => c,
        Err(e) => {
            let _ = fs::remove_dir_all(&dir);
            return Err(format!("powershell: {}", e));
        }
    };
    let out = jobs::Drain::start(child.stdout.take().unwrap());
    let started = Instant::now();
    let code = loop {
        match child.try_wait() {
            Ok(Some(s)) => break s.code().unwrap_or(-1),
            Ok(None) => {}
            Err(_) => break -1,
        }
        if started.elapsed() > timeout {
            jobs::kill_tree(child.id());
            let _ = child.wait();
            let _ = fs::remove_dir_all(&dir);
            return Err(format!("дольше {} с", timeout.as_secs()));
        }
        thread::sleep(Duration::from_millis(300));
    };
    let text = out.finish(Duration::from_secs(3));
    let _ = fs::remove_dir_all(&dir);
    Ok((code, text))
}

const EVENTLOG_PS: &str = r#"param([string]$Log, [int]$Minutes, [int]$MaxLevel, [string]$Ids)
$filter = @{ LogName = $Log; Level = 1..$MaxLevel; StartTime = (Get-Date).AddMinutes(-$Minutes) }
if ($Ids) { $filter.Id = [int[]]($Ids -split '[,; ]+' | Where-Object { $_ }) }
try { $n = @(Get-WinEvent -FilterHashtable $filter -ErrorAction Stop).Count } catch { $n = 0 }
Write-Output $n
"#;

fn eventlog(c: &Check) -> Outcome {
    let log = c.target.as_str();
    if log != "System" && log != "Application" {
        return Outcome::unknown("журнал не поддерживается");
    }
    let minutes = c.params["window_min"].as_u64().unwrap_or(60).clamp(5, 10_080);
    let max_level = if c.params["level"].as_str() == Some("warning") { 3 } else { 2 };
    let ids: String = c.params["event_ids"].as_str().unwrap_or_default().chars()
        .filter(|ch| ch.is_ascii_digit() || ", ;".contains(*ch)).take(200).collect();
    let args = vec![log.to_owned(), minutes.to_string(), max_level.to_string(), ids];
    match run_ps(EVENTLOG_PS, &args, Duration::from_secs(120)) {
        Ok((_, out)) => {
            let n: f64 = out.trim().lines().last().and_then(|l| l.trim().parse().ok()).unwrap_or(0.0);
            // Without thresholds any matching event is a warning.
            let warn = c.warn_at.or(Some(1.0));
            Outcome { status: status_for(n, warn, c.error_at), value: Some(n), text: format!("{} событий за {} мин", n, minutes) }
        }
        Err(e) => Outcome::unknown(e),
    }
}

fn script_check(c: &Check) -> Outcome {
    if jobs::remote_jobs_disabled() {
        return Outcome::unknown("скрипты запрещены на ПК");
    }
    let Some(script) = &c.script else { return Outcome::unknown("нет текста скрипта") };
    let body = script["body"].as_str().unwrap_or_default();
    let timeout = Duration::from_secs(script["timeout_s"].as_u64().unwrap_or(120).clamp(10, SCRIPT_TIMEOUT_MAX));
    let args: Vec<String> = script["args"].as_array()
        .map(|a| a.iter().filter_map(|v| v.as_str().map(str::to_owned)).collect()).unwrap_or_default();
    match run_ps(body, &args, timeout) {
        Ok((code, out)) => {
            let first = out.lines().map(str::trim).find(|l| !l.is_empty()).unwrap_or_default().to_owned();
            let status = match code { 0 => "ok", 1 => "warning", _ => "error" };
            Outcome { status, value: Some(code as f64), text: if first.is_empty() { format!("код {}", code) } else { first } }
        }
        Err(e) => Outcome { status: "error", value: None, text: e },
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sc_state_reads_the_number_in_any_language() {
        assert_eq!(sc_state("SERVICE_NAME: Spooler\n        STATE              : 4  RUNNING\n"), Some(4));
        assert_eq!(sc_state("        STATE              : 1  STOPPED\r\n"), Some(1));
        assert_eq!(sc_state("nothing"), None);
    }

    #[test]
    fn reports_on_change_while_climbing_and_as_heartbeat() {
        let mut st = State { status: "error".into(), fails: 1, ..Default::default() };
        assert!(should_report(&st, 2, 1800)); // first result
        st.reported_status = "error".into();
        st.reported_fails = 1;
        st.reported_at = Some(Instant::now());
        st.fails = 2;
        assert!(should_report(&st, 2, 1800)); // reaches the threshold
        st.reported_fails = 2;
        st.fails = 3;
        assert!(!should_report(&st, 2, 1800)); // past it: quiet until a change or the heartbeat
    }

    #[test]
    fn names_and_hosts_are_checked() {
        assert!(safe_name("Spooler") && safe_name("MSSQL$SQLEXPRESS"));
        assert!(!safe_name("a\"b") && !safe_name(""));
        assert!(safe_host("192.168.1.10") && safe_host("srv.local"));
        assert!(!safe_host("-t") && !safe_host("a b"));
    }

    #[test]
    fn thresholds() {
        assert_eq!(status_for(96.0, Some(90.0), Some(95.0)), "error");
        assert_eq!(status_for(91.0, Some(90.0), Some(95.0)), "warning");
        assert_eq!(status_for(10.0, Some(90.0), None), "ok");
    }
}
