//! [yapomogu] Remote jobs (ADR 0016 in yapomogu-rustdesk-platform).
//!
//! Runs inside the installed `--server` process (SYSTEM), so it works with nobody signed in and
//! without the agent window. It long-polls the bridge (`/api/device/{id}/jobs/next`) with its own
//! secret, runs the PowerShell script it gets, and posts stdout/stderr, the exit code and an
//! optional ZIP (`$env:YP_RESULT_ZIP`). Nothing reaches it from local users: no listening port, and the
//! server address is built in (RustDesk options can be changed by any local user over IPC; taking the
//! address from them would let that user point SYSTEM at their own "bridge").
//!
//! Enrolment: the agent window (which holds the agent secret of this PC) gets a one-time token from the
//! bridge and passes it in the RustDesk option `yp-service-enroll-token`; the service trades it for its
//! own secret and clears the option. A RustDesk ID alone enrols nothing.
//!
//! Mass install (task 42, ADR 0019): the client's administrator puts the branch's «Ключ для GPO» into
//! `HKLM\SOFTWARE\YaPomogu\EnrollKey` (REG_SZ) with GPO Preferences. Right after a silent install, before
//! anyone signs in, the service sends it to `POST /api/identify/enroll`: the bridge confirms the PC in that
//! branch and answers with the service secret. Only local administrators (and GPO) can write HKLM.
//!
//! Kill switch on the PC: `HKLM\SOFTWARE\YaPomogu\DisableRemoteJobs = 1` (DWORD) — the bridge is told,
//! queued jobs are rejected, nothing runs.

use hbb_common::{
    anyhow::{anyhow, bail},
    config::Config,
    log, ResultType,
};
use serde_json::{json, Value};
use std::{
    collections::{HashMap, VecDeque},
    fs,
    io::{Read, Write},
    os::windows::process::CommandExt,
    path::{Path, PathBuf},
    process::{Command, Stdio},
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Condvar, Mutex, Once,
    },
    thread,
    time::{Duration, Instant},
};

const POLL_WAIT_S: u64 = 50;
const POLL_HTTP_TIMEOUT: Duration = Duration::from_secs(75);
const HTTP_TIMEOUT: Duration = Duration::from_secs(60);
const UPLOAD_TIMEOUT: Duration = Duration::from_secs(600);
const SECRET_FILE: &str = "yp_service_secret";
const MAX_PARALLEL: usize = 3;
const FILE_MAX_BYTES: u64 = 50 * 1024 * 1024;
/// Bytes kept from each stream: the head and the tail (errors are usually at the end).
const OUTPUT_HALF: usize = 512 * 1024;
const EXIT_TIMEOUT: i32 = 98;
const EXIT_CANCELLED: i32 = -1;
pub(crate) const CREATE_NO_WINDOW: u32 = 0x0800_0000;
const EVENT_SOURCE: &str = "YaPomogu";
/// Prepended to every script. Output stays in the OEM code page (what native tools print too).
pub(crate) const PRELUDE: &str = "$ProgressPreference = 'SilentlyContinue'\r\n";

static START: Once = Once::new();

lazy_static::lazy_static! {
    /// Job id → cancel flag of the jobs running now.
    static ref RUNNING: Mutex<HashMap<String, Arc<AtomicBool>>> = Default::default();
    static ref SLOTS: (Mutex<usize>, Condvar) = (Mutex::new(0), Condvar::new());
}

pub fn start() {
    if !crate::platform::is_root() {
        return; // portable / user-mode runs never execute remote jobs
    }
    START.call_once(|| {
        thread::spawn(run);
    });
}

/// Built in at compile time (`YP_JOBS_SERVER`), never read from the user-changeable RustDesk options.
const JOBS_SERVER: &str = match option_env!("YP_JOBS_SERVER") {
    Some(s) => s,
    None => "https://agent.yapomogu.com",
};
const ENROLL_TOKEN_OPTION: &str = "yp-service-enroll-token";
const ENROLL_KEY_VALUE: &str = "EnrollKey";

/// The GPO key's last answer: a refused key is not sent again until the registry holds another one;
/// anything else waits until `next_try`.
#[derive(Default)]
struct GpoEnrolState {
    refused: String,
    next_try: Option<Instant>,
    failures: u32,
}

lazy_static::lazy_static! {
    static ref GPO_STATE: Mutex<GpoEnrolState> = Default::default();
}

pub(crate) fn api_base() -> String {
    JOBS_SERVER.trim_end_matches('/').to_owned()
}

pub(crate) fn jitter(max_s: u64) -> Duration {
    Duration::from_millis(hbb_common::rand::random::<u64>() % (max_s * 1000 + 1))
}

/// How often the service checks and reports, and the fleet pause (task 25): `GET /api/device/{id}/config`,
/// read at most every 15 min and shared by the checks and inventory threads. Without an answer the last
/// known (or built-in) values stay.
#[derive(Clone, Debug, PartialEq)]
pub(crate) struct ServerConfig {
    pub checks_poll_s: u64,
    pub software_s: u64,
    pub paused: bool,
    pub limit_data: bool,
}

impl Default for ServerConfig {
    fn default() -> Self {
        ServerConfig { checks_poll_s: 900, software_s: 86_400, paused: false, limit_data: false }
    }
}

impl ServerConfig {
    pub(crate) fn from_json(v: &Value) -> Self {
        let d = ServerConfig::default();
        ServerConfig {
            checks_poll_s: v["checks_poll_s"].as_u64().unwrap_or(d.checks_poll_s).clamp(300, 86_400),
            software_s: v["software_s"].as_u64().unwrap_or(d.software_s).clamp(3_600, 30 * 86_400),
            paused: v["paused"].as_bool().unwrap_or(false),
            limit_data: v["limit_data"].as_bool().unwrap_or(false),
        }
    }
}

const CONFIG_TTL: Duration = Duration::from_secs(900);

lazy_static::lazy_static! {
    static ref SERVER_CONFIG: Mutex<Option<(std::time::Instant, ServerConfig)>> = Default::default();
}

pub(crate) fn server_config() -> ServerConfig {
    let previous = {
        let guard = SERVER_CONFIG.lock().unwrap();
        match guard.as_ref() {
            Some((at, c)) if at.elapsed() < CONFIG_TTL => return c.clone(),
            Some((_, c)) => Some(c.clone()),
            None => None,
        }
    };
    let fresh = match fetch_server_config() {
        Ok(c) => c,
        Err(e) => {
            log::debug!("yp config: {}", e);
            previous.unwrap_or_default()
        }
    };
    *SERVER_CONFIG.lock().unwrap() = Some((std::time::Instant::now(), fresh.clone()));
    fresh
}

fn fetch_server_config() -> ResultType<ServerConfig> {
    let id = Config::get_id();
    if id.is_empty() {
        hbb_common::anyhow::bail!("no id yet");
    }
    let url = format!("{}/api/device/{}/config", api_base(), id);
    let resp = client(&url)?.get(&url).timeout(Duration::from_secs(30)).send()?;
    if !resp.status().is_success() {
        hbb_common::anyhow::bail!("config answered {}", resp.status().as_u16());
    }
    let v: Value = resp.json()?;
    Ok(ServerConfig::from_json(&v))
}

fn run() {
    // Spread 4000 PCs after a server restart.
    thread::sleep(Duration::from_secs(20) + jitter(60));
    let mut backoff = 5u64;
    loop {
        let pause = match poll_once() {
            Ok(pause) => {
                backoff = 5;
                pause
            }
            Err(err) => {
                log::warn!("yp jobs: {}", err);
                backoff = (backoff * 2).min(600);
                Duration::from_secs(backoff) + jitter(5)
            }
        };
        if !pause.is_zero() {
            thread::sleep(pause);
        }
    }
}

pub(crate) fn client(url: &str) -> ResultType<reqwest::blocking::Client> {
    // HTTPS only: a job is code that runs as SYSTEM.
    crate::hbbs_http::create_http_client_with_url_strict(url)
}

fn secret_path() -> PathBuf {
    Config::path(SECRET_FILE)
}

pub(crate) fn load_secret() -> Option<String> {
    let s = fs::read_to_string(secret_path()).ok()?;
    let s = s.trim().to_owned();
    (!s.is_empty()).then_some(s)
}

fn save_secret(secret: &str) -> ResultType<()> {
    let path = secret_path();
    if let Some(dir) = path.parent() {
        fs::create_dir_all(dir)?;
    }
    fs::write(&path, secret)?;
    Ok(())
}

pub(crate) fn remote_jobs_disabled() -> bool {
    use winreg::{enums::HKEY_LOCAL_MACHINE, RegKey};
    RegKey::predef(HKEY_LOCAL_MACHINE)
        .open_subkey("SOFTWARE\\YaPomogu")
        .and_then(|k| k.get_value::<u32, _>("DisableRemoteJobs"))
        .map(|v| v == 1)
        .unwrap_or(false)
}

/// The branch's «Ключ для GPO» from the registry (task 42); None when the administrator set none.
pub(crate) fn gpo_enroll_key() -> Option<String> {
    use winreg::{enums::HKEY_LOCAL_MACHINE, RegKey};
    let key: String = RegKey::predef(HKEY_LOCAL_MACHINE)
        .open_subkey("SOFTWARE\\YaPomogu")
        .and_then(|k| k.get_value(ENROLL_KEY_VALUE))
        .ok()?;
    let key = key.trim().to_owned();
    (!key.is_empty() && key.len() <= 64).then_some(key)
}

/// How long to wait after the n-th unsuccessful try (1, 2, 4 … min, at most an hour).
pub(crate) fn gpo_retry_after(failures: u32) -> Duration {
    Duration::from_secs((60u64 << failures.min(6)).min(3600))
}

/// Task 42: enrol with the GPO key; `Ok(None)` — no key, refused, or not now.
fn enroll_by_gpo_key(base: &str, id: &str) -> ResultType<Option<String>> {
    let key = match gpo_enroll_key() {
        Some(k) => k,
        None => return Ok(None),
    };
    {
        let st = GPO_STATE.lock().unwrap();
        if st.refused == key || st.next_try.map_or(false, |t| Instant::now() < t) {
            return Ok(None);
        }
    }
    let url = format!("{}/api/identify/enroll", base);
    let sent = client(&url)?
        .post(&url)
        .timeout(HTTP_TIMEOUT)
        .json(&json!({ "peer_id": id, "enroll_key": key, "hostname": crate::common::hostname() }))
        .send();
    let mut st = GPO_STATE.lock().unwrap();
    let resp = match sent {
        Ok(r) => r,
        Err(e) => {
            st.failures += 1;
            st.next_try = Some(Instant::now() + gpo_retry_after(st.failures) + jitter(30));
            return Err(e.into());
        }
    };
    match resp.status().as_u16() {
        200 => {
            st.failures = 0;
            let v: Value = resp.json()?;
            let secret = v["service_secret"].as_str().unwrap_or_default().to_owned();
            if secret.is_empty() {
                // Confirmed, but the bridge gave this service's secret out before: a technician resets it.
                log::warn!("yp jobs: confirmed by the GPO key, service already enrolled");
                st.next_try = Some(Instant::now() + Duration::from_secs(3600));
                return Ok(None);
            }
            save_secret(&secret)?;
            log::info!("yp jobs: enrolled by the GPO key");
            event_log("INFORMATION", 102, "Компьютер подключён к поддержке по ключу GPO");
            Ok(Some(secret))
        }
        403 => {
            log::warn!("yp jobs: the GPO key is refused (re-issued?)");
            event_log("WARNING", 103, "Ключ GPO (HKLM\\SOFTWARE\\YaPomogu\\EnrollKey) не принят сервером");
            st.refused = key;
            Ok(None)
        }
        code => {
            // 202 waits for a technician; 409 rustdesk-api has not seen this ID yet; 429/5xx — later.
            log::info!("yp jobs: GPO enrol answered {}", code);
            st.failures += 1;
            st.next_try = Some(Instant::now() + gpo_retry_after(st.failures) + jitter(30));
            Ok(None)
        }
    }
}

/// The service's secret; `Ok(None)` = not now (device not confirmed yet, enrolled elsewhere…), try later.
fn enroll(base: &str, id: &str) -> ResultType<Option<String>> {
    let token = Config::get_option(ENROLL_TOKEN_OPTION);
    if token.is_empty() {
        // No agent window token yet: a mass install carries the branch's GPO key instead (task 42).
        return enroll_by_gpo_key(base, id);
    }
    let url = format!("{}/api/device/{}/service/enroll", base, id);
    let resp = client(&url)?
        .post(&url)
        .timeout(HTTP_TIMEOUT)
        .json(&json!({ "token": token }))
        .send()?;
    // One try per token: whatever the bridge answered, it will not take this one again.
    Config::set_option(ENROLL_TOKEN_OPTION.to_owned(), "".to_owned());
    match resp.status().as_u16() {
        200 => {
            let v: Value = resp.json()?;
            let secret = v["service_secret"].as_str().unwrap_or_default().to_owned();
            if secret.is_empty() {
                bail!("enroll: empty secret");
            }
            save_secret(&secret)?;
            log::info!("yp jobs: enrolled");
            Ok(Some(secret))
        }
        403 => {
            log::warn!("yp jobs: enrolment token refused (expired?)");
            Ok(None)
        }
        404 => Ok(None), // not confirmed in the panel yet
        409 => {
            log::warn!("yp jobs: already enrolled, secret lost — reset it in the panel");
            Ok(None)
        }
        code => {
            log::warn!("yp jobs: enroll answered {}", code);
            Ok(None)
        }
    }
}

/// One long-poll round; returns how long to wait before the next one.
fn poll_once() -> ResultType<Duration> {
    let base = api_base();
    let id = Config::get_id();
    if base.is_empty() || !base.starts_with("https://") || id.is_empty() {
        return Ok(Duration::from_secs(300));
    }
    let secret = match load_secret() {
        Some(s) => s,
        None => match enroll(&base, &id)? {
            Some(s) => s,
            // The token is a RustDesk option the agent window sets: look again soon.
            None => return Ok(Duration::from_secs(60) + jitter(30)),
        },
    };
    let disabled = remote_jobs_disabled();
    // All slots taken: ask only for cancels, a new job would wait unstarted while the bridge's clock runs.
    let busy = RUNNING.lock().unwrap().len() >= MAX_PARALLEL;
    let url = format!(
        "{}/api/device/{}/jobs/next?wait={}&disabled={}&busy={}",
        base,
        id,
        POLL_WAIT_S,
        disabled as u8,
        busy as u8
    );
    let resp = client(&url)?
        .get(&url)
        .timeout(POLL_HTTP_TIMEOUT)
        .header("X-Service-Secret", &secret)
        .send()?;
    match resp.status().as_u16() {
        204 if disabled => Ok(Duration::from_secs(600)),
        204 if busy => Ok(Duration::from_secs(2)),
        204 => Ok(Duration::ZERO),
        200 => {
            let msg: Value = resp.json()?;
            handle(&base, &id, &secret, msg);
            Ok(Duration::ZERO)
        }
        401 | 403 => {
            // The bridge no longer knows this secret (device re-confirmed or reset): enroll again.
            log::warn!("yp jobs: secret refused, enrolling again");
            let _ = fs::remove_file(secret_path());
            Ok(Duration::from_secs(60))
        }
        404 => Ok(Duration::from_secs(600)),
        code => Err(anyhow!("jobs/next answered {}", code)),
    }
}

fn handle(base: &str, id: &str, secret: &str, msg: Value) {
    let job_id = msg["id"].as_str().unwrap_or_default().to_owned();
    if job_id.is_empty() || !job_id.chars().all(|c| c.is_ascii_alphanumeric()) {
        log::warn!("yp jobs: bad message");
        return;
    }
    match msg["type"].as_str() {
        Some("cancel") => {
            if let Some(flag) = RUNNING.lock().unwrap().get(&job_id) {
                flag.store(true, Ordering::SeqCst);
            }
        }
        Some("job") => {
            let cancel = Arc::new(AtomicBool::new(false));
            RUNNING.lock().unwrap().insert(job_id.clone(), cancel.clone());
            let (base, id, secret) = (base.to_owned(), id.to_owned(), secret.to_owned());
            thread::spawn(move || {
                acquire_slot();
                let report = run_job(&job_id, &msg, &cancel);
                release_slot();
                RUNNING.lock().unwrap().remove(&job_id);
                deliver(&base, &id, &secret, &job_id, report);
            });
        }
        _ => log::warn!("yp jobs: unknown message type"),
    }
}

fn acquire_slot() {
    let (lock, cv) = &*SLOTS;
    let mut n = lock.lock().unwrap();
    while *n >= MAX_PARALLEL {
        n = cv.wait(n).unwrap();
    }
    *n += 1;
}

fn release_slot() {
    let (lock, cv) = &*SLOTS;
    *lock.lock().unwrap() -= 1;
    cv.notify_one();
}

struct Report {
    exit_code: i32,
    stdout: String,
    stderr: String,
    duration_ms: u128,
    timed_out: bool,
    cancelled: bool,
    error: Option<String>,
    zip: Option<PathBuf>,
    dir: Option<PathBuf>,
    name: String,
}

impl Report {
    fn failed(name: String, error: impl Into<String>) -> Self {
        Report {
            exit_code: EXIT_CANCELLED,
            stdout: String::new(),
            stderr: String::new(),
            duration_ms: 0,
            timed_out: false,
            cancelled: false,
            error: Some(error.into()),
            zip: None,
            dir: None,
            name,
        }
    }
}

/// Head + tail of a stream, so a chatty script cannot eat the service's memory.
#[derive(Default)]
struct HeadTail {
    head: Vec<u8>,
    tail: VecDeque<u8>,
    dropped: usize,
}

impl HeadTail {
    fn push(&mut self, buf: &[u8]) {
        for &b in buf {
            if self.head.len() < OUTPUT_HALF {
                self.head.push(b);
            } else {
                if self.tail.len() == OUTPUT_HALF {
                    self.tail.pop_front();
                    self.dropped += 1;
                }
                self.tail.push_back(b);
            }
        }
    }

    fn text(self) -> String {
        let mut s = oem_to_string(&self.head);
        if self.dropped > 0 {
            s.push_str(&format!("\n… пропущено {} байт …\n", self.dropped));
        }
        let tail: Vec<u8> = self.tail.into_iter().collect();
        s.push_str(&oem_to_string(&tail));
        s
    }
}

/// Reads a pipe in its own thread. The result is taken with a deadline: a process the script left
/// running (`start app`) inherits the pipe and would keep it open, and the job, forever.
pub(crate) struct Drain {
    out: Arc<Mutex<HeadTail>>,
    done: std::sync::mpsc::Receiver<()>,
}

impl Drain {
    pub(crate) fn start(mut r: impl Read + Send + 'static) -> Self {
        let out = Arc::new(Mutex::new(HeadTail::default()));
        let (tx, done) = std::sync::mpsc::channel();
        let sink = out.clone();
        thread::spawn(move || {
            let mut buf = [0u8; 8192];
            while let Ok(n) = r.read(&mut buf) {
                if n == 0 {
                    break;
                }
                sink.lock().unwrap().push(&buf[..n]);
            }
            let _ = tx.send(());
        });
        Drain { out, done }
    }

    pub(crate) fn finish(self, wait: Duration) -> String {
        let complete = self.done.recv_timeout(wait).is_ok();
        let mut text = std::mem::take(&mut *self.out.lock().unwrap()).text();
        if !complete {
            text.push_str("\n[вывод не дочитан: запущенный скриптом процесс продолжает работать]");
        }
        text
    }
}

fn oem_to_string(bytes: &[u8]) -> String {
    extern "system" {
        fn GetOEMCP() -> u32;
        fn MultiByteToWideChar(cp: u32, flags: u32, s: *const u8, n: i32, w: *mut u16, wn: i32) -> i32;
    }
    if bytes.is_empty() {
        return String::new();
    }
    unsafe {
        let cp = GetOEMCP();
        let n = MultiByteToWideChar(cp, 0, bytes.as_ptr(), bytes.len() as i32, std::ptr::null_mut(), 0);
        if n <= 0 {
            return String::from_utf8_lossy(bytes).into_owned();
        }
        let mut wide = vec![0u16; n as usize];
        MultiByteToWideChar(cp, 0, bytes.as_ptr(), bytes.len() as i32, wide.as_mut_ptr(), n);
        String::from_utf16_lossy(&wide).replace("\r\n", "\n")
    }
}

fn event_log(kind: &str, id: u32, text: &str) {
    // eventcreate registers the source on first use; SYSTEM may. Quotes would end the argument early.
    let text: String = text.replace('"', "'").chars().take(900).collect();
    let _ = Command::new("eventcreate")
        .args(["/T", kind, "/ID", &id.to_string(), "/L", "APPLICATION", "/SO", EVENT_SOURCE, "/D", &text])
        .creation_flags(CREATE_NO_WINDOW)
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status();
}

pub(crate) fn powershell_exe() -> PathBuf {
    let root = std::env::var("SystemRoot").unwrap_or_else(|_| "C:\\Windows".to_owned());
    Path::new(&root).join("System32\\WindowsPowerShell\\v1.0\\powershell.exe")
}

pub(crate) fn kill_tree(pid: u32) {
    let _ = Command::new("taskkill")
        .args(["/PID", &pid.to_string(), "/T", "/F"])
        .creation_flags(CREATE_NO_WINDOW)
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status();
}

fn run_job(job_id: &str, msg: &Value, cancel: &AtomicBool) -> Report {
    let name = msg["name"].as_str().unwrap_or("скрипт").to_owned();
    let by = msg["by"].as_str().unwrap_or("").to_owned();
    if cancel.load(Ordering::SeqCst) {
        // Cancelled while waiting for a slot: never start it.
        let mut report = Report::failed(name, "");
        report.error = None;
        report.cancelled = true;
        return report;
    }
    if msg["run_as"].as_str().unwrap_or("system") != "system" {
        return Report::failed(name, "run_as_user_not_supported");
    }
    let body = msg["body"].as_str().unwrap_or_default();
    let timeout = Duration::from_secs(msg["timeout_s"].as_u64().unwrap_or(300).clamp(10, 3600));
    let args: Vec<String> = msg["args"]
        .as_array()
        .map(|a| a.iter().filter_map(|v| v.as_str().map(str::to_owned)).collect())
        .unwrap_or_default();

    // A fresh directory in SYSTEM's temp (C:\Windows\Temp): users cannot read or change what SYSTEM writes there.
    let dir = std::env::temp_dir().join(format!("yp-job-{}-{:08x}", job_id, hbb_common::rand::random::<u32>()));
    if let Err(e) = fs::create_dir(&dir) {
        return Report::failed(name, format!("job dir: {}", e));
    }
    let script = dir.join("job.ps1");
    let zip = dir.join(format!("result-{:08x}.zip", hbb_common::rand::random::<u32>()));
    let written = fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&script)
        .and_then(|mut f| {
            // BOM: Windows PowerShell 5.1 reads a file without one in the ANSI code page.
            f.write_all(b"\xEF\xBB\xBF")?;
            f.write_all(PRELUDE.as_bytes())?;
            f.write_all(body.as_bytes())
        });
    if let Err(e) = written {
        let _ = fs::remove_dir_all(&dir);
        return Report::failed(name, format!("script file: {}", e));
    }

    event_log(
        "INFORMATION",
        100,
        &format!("Я ПОМОГУ!: техник {} запустил «{}» (задание {})", by, name, job_id),
    );
    let started = Instant::now();
    let child = Command::new(powershell_exe())
        .args(["-NoLogo", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File"])
        .arg(&script)
        .args(&args)
        .current_dir(&dir)
        .env("YP_RESULT_ZIP", &zip)
        .env("YP_JOB_ID", job_id)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .creation_flags(CREATE_NO_WINDOW)
        .spawn();
    let mut child = match child {
        Ok(c) => c,
        Err(e) => {
            let _ = fs::remove_dir_all(&dir);
            return Report::failed(name, format!("powershell: {}", e));
        }
    };
    let out = Drain::start(child.stdout.take().unwrap());
    let err = Drain::start(child.stderr.take().unwrap());
    let (mut timed_out, mut cancelled) = (false, false);
    let exit_code = loop {
        match child.try_wait() {
            Ok(Some(status)) => break status.code().unwrap_or(EXIT_CANCELLED),
            Ok(None) => {}
            Err(_) => break EXIT_CANCELLED,
        }
        if cancel.load(Ordering::SeqCst) || started.elapsed() > timeout {
            cancelled = cancel.load(Ordering::SeqCst);
            timed_out = !cancelled;
            kill_tree(child.id());
            let _ = child.wait();
            break if timed_out { EXIT_TIMEOUT } else { EXIT_CANCELLED };
        }
        thread::sleep(Duration::from_millis(500));
    };
    let duration_ms = started.elapsed().as_millis();
    let stdout = out.finish(Duration::from_secs(5));
    let mut stderr = err.finish(Duration::from_secs(1));
    if timed_out {
        stderr.push_str(&format!("\nСкрипт остановлен: дольше {} с", timeout.as_secs()));
    }
    event_log(
        if exit_code == 0 { "INFORMATION" } else { "WARNING" },
        101,
        &format!("Я ПОМОГУ!: «{}» (задание {}) завершён, код {}", name, job_id, exit_code),
    );
    Report {
        exit_code,
        stdout,
        stderr,
        duration_ms,
        timed_out,
        cancelled,
        error: None,
        zip: zip.is_file().then_some(zip),
        dir: Some(dir),
        name,
    }
}

fn upload_zip(base: &str, id: &str, secret: &str, job_id: &str, zip: &Path) -> ResultType<()> {
    let size = fs::metadata(zip)?.len();
    if size > FILE_MAX_BYTES {
        bail!("ZIP {} МБ больше 50 МБ — не отправлен", size / 1024 / 1024);
    }
    let url = format!("{}/api/device/{}/jobs/{}/file", base, id, job_id);
    let resp = client(&url)?
        .put(&url)
        .timeout(UPLOAD_TIMEOUT)
        .header("X-Service-Secret", secret)
        .header("Content-Type", "application/zip")
        .body(reqwest::blocking::Body::from(fs::File::open(zip)?))
        .send()?;
    if !resp.status().is_success() {
        bail!("ZIP не принят: HTTP {}", resp.status().as_u16());
    }
    Ok(())
}

fn deliver(base: &str, id: &str, secret: &str, job_id: &str, mut report: Report) {
    if let Some(zip) = report.zip.take() {
        if let Err(e) = upload_zip(base, id, secret, job_id, &zip) {
            report.stderr.push_str(&format!("\n{}", e));
        }
    }
    if let Some(dir) = report.dir.take() {
        let _ = fs::remove_dir_all(dir);
    }
    let url = format!("{}/api/device/{}/jobs/{}/result", base, id, job_id);
    let body = json!({
        "exit_code": report.exit_code,
        "stdout": report.stdout,
        "stderr": report.stderr,
        "duration_ms": report.duration_ms as u64,
        "timed_out": report.timed_out,
        "cancelled": report.cancelled,
        "error": report.error,
    });
    // The bridge marks a job lost 10 min after its timeout (and still takes a late result): ~9 min of retries.
    for attempt in 0..7u32 {
        let sent = client(&url).and_then(|c| {
            Ok(c.post(&url)
                .timeout(HTTP_TIMEOUT)
                .header("X-Service-Secret", secret)
                .json(&body)
                .send()?)
        });
        match sent {
            Ok(resp) if resp.status().is_success() || resp.status().as_u16() == 409 => return,
            Ok(resp) => log::warn!("yp jobs: result of «{}» answered {}", report.name, resp.status()),
            Err(e) => log::warn!("yp jobs: result of «{}»: {}", report.name, e),
        }
        thread::sleep(Duration::from_secs((5u64 << attempt).min(240)));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn gpo_retry_grows_to_an_hour() {
        assert_eq!(gpo_retry_after(0), Duration::from_secs(60));
        assert_eq!(gpo_retry_after(1), Duration::from_secs(120));
        assert_eq!(gpo_retry_after(5), Duration::from_secs(1920));
        assert_eq!(gpo_retry_after(6), Duration::from_secs(3600));
        assert_eq!(gpo_retry_after(60), Duration::from_secs(3600));
    }
}
