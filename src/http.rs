//! HTTPS-only client with Composer `auth.json` credentials.

use std::io::Read as _;
use std::path::{Path, PathBuf};
use std::time::Duration;

use base64::Engine as _;
use jiff::Timestamp;
use serde_json::Value;
use ureq::tls::{PemItem, RootCerts, TlsConfig};
use url::Url;

use crate::bail;
use crate::error::{AUTH, Context, Error, IO, NETWORK, Result};

const MAX_REDIRECTS: usize = 5;
const JSON_LIMIT: u64 = 50 * 1024 * 1024;
const ATTEMPTS: u32 = 3;
/// A longer `Retry-After` (a rate limit window) fails at once instead of stalling the command.
const MAX_RETRY_AFTER: u64 = 60;
/// Bytes read of a GitHub error body to tell a secondary rate limit from a refusal.
const ERROR_BODY_LIMIT: u64 = 64 * 1024;
/// A shorter `Retry-After` on a rate limit we gave up on is not a wait worth naming.
const MIN_WAIT_SHOWN: u64 = 5;

#[derive(Clone, PartialEq)]
enum Cred {
    Basic(String, String),
    Bearer(String),
    PrivateToken(String),
}

/// The variant only: a token, or a username that is one, must not reach a panic or a log.
impl std::fmt::Debug for Cred {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(match self {
            Cred::Basic(..) => "Basic(…)",
            Cred::Bearer(_) => "Bearer(…)",
            Cred::PrivateToken(_) => "PrivateToken(…)",
        })
    }
}

impl Cred {
    fn header(&self) -> (&'static str, String) {
        match self {
            Cred::Basic(u, p) => {
                ("Authorization", format!("Basic {}", base64::engine::general_purpose::STANDARD.encode(format!("{u}:{p}"))))
            }
            Cred::Bearer(t) => ("Authorization", format!("Bearer {t}")),
            Cred::PrivateToken(t) => ("PRIVATE-TOKEN", t.clone()),
        }
    }
}

/// Entries in source priority order; the first entry for a host wins. With `git`, a host none of
/// them covers is asked from git's credential helper, once.
#[derive(Debug, Default)]
struct Auth(Vec<(String, Cred)>, bool, std::cell::RefCell<Vec<(String, Option<Cred>)>>);

impl Auth {
    fn load(config: &Path) -> Result<Auth> {
        let home = crate::scope::home();
        // Composer's Platform::isXdg(): any XDG_* variable, or a system XDG directory.
        let xdg = std::env::vars_os().any(|(k, _)| k.to_string_lossy().starts_with("XDG_")) || Path::new("/etc/xdg").is_dir();
        let global = global_auth_paths(|k| std::env::var_os(k), home.as_deref(), xdg).into_iter().find(|p| p.exists());
        let mut auth = Auth::default();
        if let Ok(env) = std::env::var("COMPOSER_AUTH") {
            auth.add(&env, "COMPOSER_AUTH")?;
        }
        for path in std::iter::once(config.join("auth.json")).chain(global) {
            match std::fs::read_to_string(&path) {
                Ok(text) => auth.add(&text, &path.display().to_string())?,
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
                Err(e) => return Err(e).ctx(path.display()),
            }
        }
        let token = ["GITHUB_TOKEN", "GH_TOKEN"].iter().find_map(|k| std::env::var(k).ok().filter(|t| !t.is_empty()));
        if let (Some(t), Some(host)) = (token, Url::parse(&crate::github::trusted_api()).ok().as_ref().and_then(auth_key)) {
            auth.0.push((host, Cred::Bearer(t)));
        }
        auth.1 = crate::credential::enabled();
        Ok(auth)
    }

    fn add(&mut self, json: &str, source: &str) -> Result<()> {
        let bad = || Error::new(AUTH, format!("{source}: invalid auth JSON"));
        let v: Value = serde_json::from_str(json).map_err(|_| bad())?;
        let section = |k: &str| v.get(k).and_then(Value::as_object).into_iter().flatten();
        let str_or = |v: &Value, k: &str| v.as_str().or_else(|| v.get(k).and_then(Value::as_str)).map(String::from);
        for (host, c) in section("http-basic") {
            let user = c.get("username").and_then(Value::as_str).ok_or_else(bad)?;
            let pass = c.get("password").and_then(Value::as_str).unwrap_or("");
            self.0.push((host.clone(), Cred::Basic(user.into(), pass.into())));
        }
        for (host, c) in section("bearer") {
            self.0.push((host.clone(), Cred::Bearer(c.as_str().ok_or_else(bad)?.into())));
        }
        for (host, c) in section("gitlab-token") {
            let token = str_or(c, "token").ok_or_else(bad)?;
            // As in Composer: with a username the token is a password for HTTP Basic.
            let cred = match c.get("username").and_then(Value::as_str) {
                Some(u) => Cred::Basic(u.into(), token),
                None => Cred::PrivateToken(token),
            };
            self.0.push((host.clone(), cred));
        }
        for (host, c) in section("gitlab-oauth") {
            self.0.push((host.clone(), Cred::Bearer(str_or(c, "token").ok_or_else(bad)?)));
        }
        for (host, c) in section("github-oauth") {
            let token = Cred::Bearer(c.as_str().ok_or_else(bad)?.into());
            // Composer keys the token by github.com; the API that skillcask calls lives on api.github.com.
            if host.eq_ignore_ascii_case("github.com") {
                self.0.push(("api.github.com".into(), token.clone()));
            }
            self.0.push((host.clone(), token));
        }
        Ok(())
    }

    /// `host:port` must match exactly; a bare host means port 443.
    fn lookup(&self, url: &Url) -> Option<Cred> {
        let key = auth_key(url)?;
        let keys = if url.port().is_some() { vec![key.clone()] } else { vec![format!("{key}:443"), key.clone()] };
        if let Some((_, c)) = self.0.iter().find(|(k, _)| keys.iter().any(|x| k.eq_ignore_ascii_case(x))) {
            return Some(c.clone());
        }
        if !self.1 {
            return None;
        }
        let mut seen = self.2.borrow_mut();
        if let Some((_, c)) = seen.iter().find(|(k, _)| *k == key) {
            return c.clone();
        }
        let c = crate::credential::fill(&key).map(|(user, pass)| match user.as_str() {
            crate::credential::PRIVATE_TOKEN => Cred::PrivateToken(pass),
            crate::credential::OAUTH2 => Cred::Bearer(pass),
            _ => Cred::Basic(user, pass),
        });
        seen.push((key, c.clone()));
        c
    }
}

/// `host`, or `host:port` for a port other than the scheme's default.
pub fn auth_key(url: &Url) -> Option<String> {
    let host = url.host_str()?;
    Some(url.port().map_or_else(|| host.to_string(), |p| format!("{host}:{p}")))
}

/// Candidates for the global `auth.json`, in Composer's home order: `COMPOSER_HOME`, else
/// `%APPDATA%\Composer` on Windows, else the XDG config dir (when the system uses XDG) before
/// `~/.composer`. `~/.config/composer` stays a fallback either way.
fn global_auth_paths(var: impl Fn(&str) -> Option<std::ffi::OsString>, home: Option<&Path>, xdg: bool) -> Vec<PathBuf> {
    let set = |k: &str| var(k).filter(|v| !v.is_empty()).map(PathBuf::from);
    if let Some(c) = set("COMPOSER_HOME") {
        return vec![c.join("auth.json")];
    }
    let mut dirs = Vec::new();
    if cfg!(windows) {
        dirs.extend(set("APPDATA").map(|a| a.join("Composer")));
    } else if xdg {
        dirs.extend(set("XDG_CONFIG_HOME").map(|x| x.join("composer")).or_else(|| home.map(|h| h.join(".config/composer"))));
    }
    if let Some(h) = home {
        for d in [h.join(".composer"), h.join(".config/composer")] {
            if !dirs.contains(&d) {
                dirs.push(d);
            }
        }
    }
    dirs.into_iter().map(|d| d.join("auth.json")).collect()
}

/// `redact` for a string that is not a valid URL: everything up to the last `@` may be userinfo.
fn redact_raw(s: &str) -> String {
    let start = s.find("://").map_or(0, |i| i + 3);
    let mut out = match s.rfind('@').filter(|&at| at >= start) {
        Some(at) => format!("{}…@{}", &s[..start], &s[at + 1..]),
        None => s.to_string(),
    };
    if let Some(q) = out.find(['?', '#']) {
        out.truncate(q);
        out.push_str("?…");
    }
    out
}

/// `redact` for a string that may or may not parse as a URL.
pub fn shown_url(s: &str) -> String {
    Url::parse(s).map_or_else(|_| redact_raw(s), |u| redact(&u))
}

/// URL safe to print: no userinfo, no query or fragment (tokens sometimes travel there).
pub fn redact(url: &Url) -> String {
    let mut u = url.clone();
    let _ = u.set_username("");
    let _ = u.set_password(None);
    u.set_fragment(None);
    if u.query().is_some() {
        u.set_query(Some("…"));
    }
    u.to_string()
}

pub struct Http {
    agent: ureq::Agent,
    auth: Auth,
    verbose: bool,
    /// First retry delay without `Retry-After`; doubles per retry.
    backoff: Duration,
    /// No credential of any kind, on every hop (D51).
    anonymous: bool,
    /// Origins that did not answer or reported a rate limit, with the exit code and the message of
    /// that failure. A command that goes on after a failure asks each of them once (D77).
    given_up: std::cell::RefCell<Vec<(url::Origin, u8, String)>>,
    /// Origins where a request used up its retries on a 5xx: a later 5xx there is not retried (D77).
    strained: std::cell::RefCell<Vec<url::Origin>>,
}

/// Between the URL of a request that was not sent, since its origin is in `given_up`, and the message of
/// the failure that gave the origin up: that one names its own URL, so its status is not read as an
/// answer for this one.
pub const NOT_ASKED: &str = ": not asked, this server already failed: ";

/// Failures worth another attempt: the connection broke, not the request. ureq 3 reports TLS
/// failures (rustls: `InvalidData`) and OS timeouts as I/O errors too; those would fail again (D20).
fn transient(e: &ureq::Error) -> bool {
    match e {
        ureq::Error::ConnectionFailed => true,
        ureq::Error::Io(io) => !matches!(io.kind(), std::io::ErrorKind::InvalidData | std::io::ErrorKind::TimedOut),
        _ => false,
    }
}

/// The server was not reached or broke the connection, whatever the path. Any other error can belong
/// to one response.
fn unanswered(e: &ureq::Error) -> bool {
    use ureq::Error as E;
    matches!(e, E::ConnectionFailed | E::HostNotFound | E::ConnectProxyFailed(_) | E::Io(_) | E::Timeout(_) | E::Tls(_) | E::Rustls(_))
}

/// GitHub's quota is spent until its reset, typically far beyond any retry.
fn rate_limited<B>(r: &ureq::http::Response<B>) -> bool {
    r.headers().get("x-ratelimit-remaining").is_some_and(|v| v.as_bytes() == b"0")
}

/// GitHub's answer to too many requests (D75).
#[derive(Debug, PartialEq)]
enum Limited {
    /// The quota is spent (`x-ratelimit-remaining: 0`) until `x-ratelimit-reset`, in epoch seconds;
    /// then the `Retry-After` seconds, which GitHub asks to honour first when it sends them.
    Primary(Option<i64>, Option<u64>),
    /// A secondary limit, with the `Retry-After` seconds when GitHub sends them.
    Secondary(Option<u64>),
}

/// Which limit a 403 or 429 of the GitHub API reports, if any: a 403 with none of the signals is
/// an authentication failure. The headers are `x-ratelimit-remaining`, `x-ratelimit-reset` and
/// `retry-after`; `body` is read only when they do not tell.
fn github_limit(status: u16, [remaining, reset, retry_after]: [Option<&str>; 3], body: impl FnOnce() -> Vec<u8>) -> Option<Limited> {
    let after = retry_after.and_then(|v| v.trim().parse().ok());
    // `Retry-After` on a spent quota changes the wait, not the kind: GitHub tells a secondary
    // limit by its message, and only the kind decides the exit code.
    if remaining.is_some_and(|v| v.trim() == "0") {
        return Some(Limited::Primary(reset.and_then(|v| v.trim().parse().ok()), after));
    }
    if retry_after.is_some() {
        return Some(Limited::Secondary(after));
    }
    // "abuse detection" is the wording of older GitHub Enterprise Server versions.
    let named = || {
        let text = String::from_utf8_lossy(&body()).to_ascii_lowercase();
        text.contains("secondary rate limit") || text.contains("abuse detection")
    };
    (status == 429 || named()).then_some(Limited::Secondary(None))
}

/// `45s` below a minute, else minutes rounded up.
fn wait_shown(secs: u64) -> String {
    if secs < 60 { format!("{secs}s") } else { format!("{} min", secs.div_ceil(60)) }
}

impl Limited {
    /// `hint`: how to send a token, when the request carried none. Only then is a spent quota an
    /// authentication failure: a token lifts it. Every other limit is waited out.
    fn error(&self, shown: &str, status: u16, hint: Option<String>, now: Timestamp) -> Error {
        let code = if matches!(self, Limited::Primary(..)) && hint.is_some() { AUTH } else { NETWORK };
        let msg = match self {
            Limited::Primary(reset, after) => {
                let after = after.filter(|s| *s >= MIN_WAIT_SHOWN).map(|s| format!(", retry in {}", wait_shown(s)));
                let reset = reset.and_then(|s| Timestamp::from_second(s).ok()).map(|t| {
                    let left = u64::try_from(t.as_second() - now.as_second()).ok().filter(|s| *s > 0);
                    format!(", it resets at {t}{}", left.map(|s| format!(" (in {})", wait_shown(s))).unwrap_or_default())
                });
                let token = hint.map(|h| format!("; set {h} for a far higher limit")).unwrap_or_default();
                format!("GitHub API rate limit reached{}{}{token}", after.unwrap_or_default(), reset.unwrap_or_default())
            }
            Limited::Secondary(Some(s)) if *s >= MIN_WAIT_SHOWN => {
                format!("GitHub API secondary rate limit reached; retry in {}", wait_shown(*s))
            }
            // Also after the retries of a short `Retry-After` are used up: not "retry in 0s".
            Limited::Secondary(_) => "GitHub API secondary rate limit reached; retry in a minute or later".into(),
        };
        Error::new(code, format!("{shown}: HTTP {status}: {msg}"))
    }
}

/// Wait before retry number `retry` (1-based), or `None` when `Retry-After` asks for longer than
/// we are willing to wait. Only the delay-seconds form is read; a date falls back to backoff.
fn retry_delay(retry: u32, retry_after: Option<&str>, backoff: Duration) -> Option<Duration> {
    match retry_after.and_then(|v| v.trim().parse::<u64>().ok()) {
        Some(s) if s > MAX_RETRY_AFTER => None,
        Some(s) => Some(Duration::from_secs(s)),
        None => Some(backoff * 2u32.pow(retry - 1)),
    }
}

impl Http {
    pub fn new(config: &Path, verbose: bool) -> Result<Http> {
        Ok(Http { auth: Auth::load(config)?, anonymous: false, ..Http::anonymous(verbose)? })
    }

    /// Sends no credential at all: no `auth.json`, `COMPOSER_AUTH`, `GITHUB_TOKEN`, git credential
    /// helper or userinfo in the URL, also after a redirect. A 401 or 403 is a network error here.
    pub fn anonymous(verbose: bool) -> Result<Http> {
        let roots = match std::env::var_os("SKILLCASK_CA_FILE") {
            None => RootCerts::PlatformVerifier,
            Some(path) => {
                let pem =
                    std::fs::read(&path).map_err(|e| Error::new(IO, format!("SKILLCASK_CA_FILE {}: {e}", Path::new(&path).display())))?;
                let certs: Vec<_> = ureq::tls::parse_pem(&pem)
                    .filter_map(|i| match i {
                        Ok(PemItem::Certificate(c)) => Some(c),
                        _ => None,
                    })
                    .collect();
                if certs.is_empty() {
                    bail!(IO, "SKILLCASK_CA_FILE {}: no certificates found", Path::new(&path).display());
                }
                RootCerts::from(certs)
            }
        };
        let agent = ureq::Agent::config_builder()
            .tls_config(TlsConfig::builder().root_certs(roots).build())
            .https_only(true)
            .http_status_as_error(false)
            .max_redirects(0)
            .max_redirects_will_error(false)
            .timeout_global(Some(Duration::from_secs(300)))
            .user_agent(concat!("skillcask/", env!("CARGO_PKG_VERSION")))
            .build()
            .into();
        Ok(Http {
            agent,
            auth: Auth::default(),
            verbose,
            backoff: Duration::from_secs(1),
            anonymous: true,
            given_up: Default::default(),
            strained: Default::default(),
        })
    }

    /// `Ok(None)` on 404/410. Connection failures, 429 and 5xx are retried: every request is a GET
    /// or a read-only git `upload-pack` POST.
    pub fn get(&self, url: &str, max_bytes: u64) -> Result<Option<Vec<u8>>> {
        self.send(url, None, max_bytes)
    }

    /// A POST of `body` (content type, bytes) that only reads, such as git's `upload-pack`, so
    /// it is retried like a GET. Redirects are followed only when they keep the method (307, 308).
    pub fn post(&self, url: &str, body: (&str, &[u8]), max_bytes: u64) -> Result<Option<Vec<u8>>> {
        self.send(url, Some(body), max_bytes)
    }

    /// `e`, the error of a request to `cur`, also fails every later request to its origin.
    fn give_up(&self, cur: &Url, e: Error) -> Error {
        self.given_up.borrow_mut().push((cur.origin(), e.code, e.msg.clone()));
        e
    }

    /// The error of a 403 or 429 of the GitHub API that is about the whole server: a rate limit, or a
    /// body that stalls, which leaves open whether it was one.
    fn github_failure(&self, cur: &Url, shown: &str, resp: &mut ureq::http::Response<ureq::Body>, anonymous: bool) -> Option<Error> {
        let status = resp.status().as_u16();
        let header = |k: &str| resp.headers().get(k).and_then(|v| v.to_str().ok()).map(String::from);
        let headers = [header("x-ratelimit-remaining"), header("x-ratelimit-reset"), header("retry-after")];
        let mut stalled = None;
        let limit = github_limit(status, headers.each_ref().map(Option::as_deref), || {
            // The start of a longer or broken body is still read for its wording.
            let mut start = Vec::new();
            let read = resp.body_mut().as_reader().take(ERROR_BODY_LIMIT).read_to_end(&mut start);
            stalled = read.err().map(ureq::Error::from).filter(|e| matches!(e, ureq::Error::Timeout(_)));
            start
        });
        let e = match (limit, stalled) {
            (Some(limit), _) => limit.error(shown, status, anonymous.then(crate::github::token_hint), Timestamp::now()),
            (None, Some(e)) => Error::new(NETWORK, format!("{shown}: HTTP {status}: {e}")),
            (None, None) => return None,
        };
        Some(self.give_up(cur, e))
    }

    fn send(&self, url: &str, body: Option<(&str, &[u8])>, max_bytes: u64) -> Result<Option<Vec<u8>>> {
        let method = if body.is_some() { "POST" } else { "GET" };
        let mut cur = Url::parse(url).map_err(|e| Error::new(NETWORK, format!("invalid URL {:?}: {e}", redact_raw(url))))?;
        for _ in 0..=MAX_REDIRECTS {
            if cur.scheme() != "https" {
                bail!(NETWORK, "refusing non-HTTPS URL {}", redact(&cur));
            }
            let shown = redact(&cur);
            if let Some((_, code, failure)) = self.given_up.borrow().iter().find(|(o, ..)| *o == cur.origin()) {
                bail!(*code, "{shown}{NOT_ASKED}{failure}");
            }
            // Credentials come from auth.json only (D62); userinfo from a redirect or a lock is dropped.
            let _ = cur.set_username("");
            let _ = cur.set_password(None);
            let cred = if self.anonymous { None } else { self.auth.lookup(&cur) };
            // D74: git's smart HTTP takes no GitLab API header; the token goes as HTTP Basic.
            let git = cur.path().ends_with("/git-upload-pack") || cur.query() == Some("service=git-upload-pack");
            let cred = cred.map(|c| match c {
                Cred::PrivateToken(t) if git => Cred::Basic(crate::credential::OAUTH2.into(), t),
                c => c,
            });
            let github_api = !self.anonymous && crate::github::is_api_host(&cur);
            let mut retry = 0;
            let mut resp = loop {
                if self.verbose {
                    eprintln!("{method} {shown}");
                }
                let mut req = ureq::http::Request::builder().method(method).uri(cur.as_str());
                if let Some(c) = &cred {
                    let (k, v) = c.header();
                    req = req.header(k, v);
                }
                let sent = match body {
                    Some((kind, b)) => {
                        let req =
                            req.header("content-type", kind).body(b.to_vec()).map_err(|e| Error::new(NETWORK, format!("{shown}: {e}")))?;
                        self.agent.run(req)
                    }
                    None => self.agent.run(req.body(()).map_err(|e| Error::new(NETWORK, format!("{shown}: {e}")))?),
                };
                let (why, after, last) = match sent {
                    Ok(r) if (r.status() == 429 && !rate_limited(&r)) || r.status().is_server_error() => {
                        let after = r.headers().get("retry-after").and_then(|v| v.to_str().ok()).map(String::from);
                        (format!("HTTP {}", r.status().as_u16()), after, Some(r))
                    }
                    Ok(r) => break r,
                    Err(e) if transient(&e) => (e.to_string(), None, None),
                    Err(e) if unanswered(&e) => return Err(self.give_up(&cur, Error::new(NETWORK, format!("{shown}: {e}")))),
                    Err(e) => bail!(NETWORK, "{shown}: {e}"),
                };
                retry += 1;
                // Only another 5xx is taken as final: a 429 or a broken connection gives the whole origin
                // up, so it keeps its retries.
                let server_error = last.as_ref().is_some_and(|r| r.status().is_server_error());
                let attempts = if server_error && self.strained.borrow().contains(&cur.origin()) { 1 } else { ATTEMPTS };
                let wait = (retry < attempts).then(|| retry_delay(retry, after.as_deref(), self.backoff)).flatten();
                let Some(wait) = wait else {
                    // A 5xx can belong to one path, so the others are still asked, once each; a 429 is
                    // about the caller.
                    if server_error {
                        self.strained.borrow_mut().push(cur.origin());
                    }
                    // GitHub's last 429 is named as its rate limit below.
                    if let Some(r) = last.filter(|r| r.status() == 429 && github_api) {
                        break r;
                    }
                    let after = after.map(|a| format!(" (Retry-After: {})", a.trim())).unwrap_or_default();
                    let e = Error::new(NETWORK, format!("{shown}: {why}{after}"));
                    return Err(if server_error { e } else { self.give_up(&cur, e) });
                };
                drop(last);
                crate::ui::warn(format!("{shown}: {why}; retrying in {}s", wait.as_secs()));
                std::thread::sleep(wait);
            };
            let status = resp.status().as_u16();
            if github_api
                && matches!(status, 403 | 429)
                && let Some(e) = self.github_failure(&cur, &shown, &mut resp, cred.is_none())
            {
                return Err(e);
            }
            match status {
                200..=299 => {
                    return match resp.body_mut().with_config().limit(max_bytes).read_to_vec() {
                        Ok(b) => Ok(Some(b)),
                        Err(ureq::Error::BodyExceedsLimit(_)) => {
                            Err(Error::new(IO, format!("{shown}: response exceeds the limit of {max_bytes} bytes")))
                        }
                        // As when no answer comes: the next path could wait as long. A body that breaks is
                        // about this path only.
                        Err(e @ ureq::Error::Timeout(_)) => Err(self.give_up(&cur, Error::new(NETWORK, format!("{shown}: {e}")))),
                        Err(e) => Err(Error::new(NETWORK, format!("{shown}: {e}"))),
                    };
                }
                301..=303 if body.is_some() => bail!(NETWORK, "{shown}: HTTP {status} redirect of a POST"),
                301 | 302 | 303 | 307 | 308 => {
                    let loc = resp
                        .headers()
                        .get("location")
                        .and_then(|v| v.to_str().ok())
                        .ok_or_else(|| Error::new(NETWORK, format!("{shown}: redirect without Location")))?;
                    cur = cur.join(loc).map_err(|e| Error::new(NETWORK, format!("{shown}: bad redirect: {e}")))?;
                }
                404 | 410 => return Ok(None),
                401 | 403 | 429 if self.anonymous => bail!(NETWORK, "{shown}: HTTP {status}"),
                401 | 403 => {
                    let github = if crate::github::on_trusted_host(&cur) {
                        " (GitHub: GITHUB_TOKEN, also for the anonymous rate limit)"
                    } else {
                        ""
                    };
                    let host = cur.host_str().unwrap_or("");
                    bail!(
                        AUTH,
                        "{shown}: HTTP {status}; check auth.json / COMPOSER_AUTH for {host} or run `skillcask auth set {host}`{github}"
                    )
                }
                429 => return Err(self.give_up(&cur, Error::new(NETWORK, format!("{shown}: HTTP 429")))),
                _ => bail!(NETWORK, "{shown}: HTTP {status}"),
            }
        }
        bail!(NETWORK, "{}: more than {MAX_REDIRECTS} redirects", redact(&cur))
    }

    pub fn has_credential(&self, url: &str) -> bool {
        Url::parse(url).is_ok_and(|u| !u.username().is_empty() || self.auth.lookup(&u).is_some())
    }

    pub fn get_json(&self, url: &str) -> Result<Option<Value>> {
        match self.get(url, JSON_LIMIT)? {
            None => Ok(None),
            Some(b) => {
                serde_json::from_slice(&b).map(Some).map_err(|e| Error::new(NETWORK, format!("{}: invalid JSON: {e}", shown_url(url))))
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_unreadable_auth_json_names_the_file() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::create_dir(dir.path().join("auth.json")).unwrap();
        let e = Auth::load(dir.path()).unwrap_err();
        assert!(e.msg.starts_with(&format!("{}: ", dir.path().join("auth.json").display())), "{}", e.msg);
    }

    #[test]
    fn only_broken_connections_are_transient() {
        use std::io::{Error as IoError, ErrorKind};
        let io = |e: IoError| transient(&ureq::Error::Io(e));
        assert!(io(IoError::from(ErrorKind::ConnectionReset)));
        assert!(io(IoError::new(ErrorKind::UnexpectedEof, "Peer disconnected")));
        assert!(transient(&ureq::Error::ConnectionFailed));
        assert!(!io(IoError::new(ErrorKind::InvalidData, rustls::Error::InvalidCertificate(rustls::CertificateError::Expired))));
        assert!(!io(IoError::from(ErrorKind::TimedOut)));
        assert!(!transient(&ureq::Error::HostNotFound));
    }

    #[test]
    fn auth_sources_and_host_matching() {
        let mut a = Auth::default();
        a.add(
            r#"{"http-basic":{"git.example.com":{"username":"gitlab-ci-token","password":"job"}},"bearer":{"repo.example.com:8443":"b1"}}"#,
            "env",
        )
        .unwrap();
        a.add(r#"{"http-basic":{"git.example.com":{"username":"other","password":"x"}},"gitlab-token":{"gl.example.com":{"username":"u","token":"pt"}},"gitlab-oauth":{"oa.example.com":"ot"},"bearer":{"repo.example.com":"b2"},"github-oauth":{"github.com":"gh"}}"#, "file").unwrap();
        let get = |u: &str| a.lookup(&Url::parse(u).unwrap());
        assert_eq!(get("https://git.example.com/x"), Some(Cred::Basic("gitlab-ci-token".into(), "job".into())));
        assert_eq!(get("https://repo.example.com:8443/x"), Some(Cred::Bearer("b1".into())));
        assert_eq!(get("https://repo.example.com/x"), Some(Cred::Bearer("b2".into())));
        assert_eq!(get("https://gl.example.com/x"), Some(Cred::Basic("u".into(), "pt".into())));
        assert_eq!(get("https://oa.example.com/x"), Some(Cred::Bearer("ot".into())));
        assert_eq!(get("https://api.github.com/repos/a/b"), Some(Cred::Bearer("gh".into())));
        assert_eq!(get("https://none.example.com/x"), None);
        assert_eq!(Cred::Basic("a".into(), "b".into()).header().1, "Basic YTpi");
        assert!(a.add("not json", "x").is_err());
        assert!(a.add(r#"{"bearer":{"h":5}}"#, "x").is_err());
    }

    #[test]
    fn credentials_match_host_and_port() {
        let mut a = Auth::default();
        a.add(r#"{"bearer":{"bare.example.com":"b","p.example.com:443":"p443","h.example.com:8443":"h8443"},"gitlab-token":{"gl.example.com":"pt"}}"#, "x").unwrap();
        let get = |u: &str| a.lookup(&Url::parse(u).unwrap());
        assert_eq!(get("https://bare.example.com/x"), Some(Cred::Bearer("b".into())));
        assert_eq!(get("https://bare.example.com:443/x"), Some(Cred::Bearer("b".into())));
        assert_eq!(get("https://bare.example.com:8443/x"), None, "a bare host is port 443 only");
        assert_eq!(get("https://p.example.com/x"), Some(Cred::Bearer("p443".into())));
        assert_eq!(get("https://h.example.com:8443/x"), Some(Cred::Bearer("h8443".into())));
        assert_eq!(get("https://h.example.com/x"), None);
        assert_eq!(get("https://127.0.0.1:9/x"), None);
        assert_eq!(get("https://gl.example.com/x"), Some(Cred::PrivateToken("pt".into())));
    }

    #[test]
    fn debug_hides_secrets() {
        let mut a = Auth::default();
        a.add(r#"{"http-basic":{"h.example.com":{"username":"ghp_user","password":"s3cret"}},"bearer":{"b.example.com":"tok"}}"#, "x")
            .unwrap();
        a.lookup(&Url::parse("https://b.example.com/x").unwrap());
        let shown = format!("{a:?}");
        assert!(shown.contains("h.example.com") && shown.contains("Basic(…)") && shown.contains("Bearer(…)"), "{shown}");
        assert!(!shown.contains("ghp_user") && !shown.contains("s3cret") && !shown.contains("tok\""), "{shown}");
    }

    #[test]
    fn invalid_url_error_hides_userinfo_and_query() {
        let http = Http::new(Path::new("/nonexistent"), false).unwrap();
        let e = http.get("https://u:secret@bad host/x?token=abc", 10).unwrap_err();
        assert_eq!(e.code, NETWORK);
        assert!(e.msg.contains("invalid URL") && !e.msg.contains("secret") && !e.msg.contains("u:") && !e.msg.contains("abc"), "{}", e.msg);
        assert!(e.msg.contains("bad host/x"), "{}", e.msg);
    }

    #[cfg(not(windows))]
    #[test]
    fn global_auth_follows_composer_home_order() {
        let env = |vars: &'static [(&'static str, &'static str)]| move |k: &str| vars.iter().find(|v| v.0 == k).map(|v| v.1.into());
        let home = Path::new("/h");
        let paths = |vars, xdg| global_auth_paths(env(vars), Some(home), xdg);
        let p = |s: &str| PathBuf::from(s);
        assert_eq!(paths(&[("COMPOSER_HOME", "/c"), ("XDG_CONFIG_HOME", "/x")], true), [p("/c/auth.json")]);
        assert_eq!(
            paths(&[("XDG_CONFIG_HOME", "/x")], true),
            [p("/x/composer/auth.json"), p("/h/.composer/auth.json"), p("/h/.config/composer/auth.json")]
        );
        assert_eq!(paths(&[], true), [p("/h/.config/composer/auth.json"), p("/h/.composer/auth.json")]);
        assert_eq!(paths(&[("COMPOSER_HOME", "")], false), [p("/h/.composer/auth.json"), p("/h/.config/composer/auth.json")]);
    }

    #[test]
    fn redacts_credentials() {
        let u = Url::parse("https://user:secret@h.example.com/p.json?private_token=abc").unwrap();
        let r = redact(&u);
        assert!(!r.contains("secret") && !r.contains("user") && !r.contains("abc"), "{r}");
        assert!(r.starts_with("https://h.example.com/p.json"));
        assert_eq!(redact(&Url::parse("https://h.example.com/p#token=abc").unwrap()), "https://h.example.com/p");
        assert_eq!(shown_url("https://user:secret@[bad/p"), "https://…@[bad/p");
    }

    #[test]
    fn retry_delay_backs_off_and_honours_retry_after() {
        let unit = Duration::from_millis(100);
        assert_eq!(retry_delay(1, None, unit), Some(unit));
        assert_eq!(retry_delay(2, None, unit), Some(unit * 2));
        assert_eq!(retry_delay(1, Some(" 7 "), unit), Some(Duration::from_secs(7)));
        assert_eq!(retry_delay(1, Some("0"), unit), Some(Duration::ZERO));
        assert_eq!(retry_delay(1, Some("60"), unit), Some(Duration::from_secs(60)));
        assert_eq!(retry_delay(1, Some("3600"), unit), None);
        assert_eq!(retry_delay(2, Some("Wed, 21 Oct 2026 07:28:00 GMT"), unit), Some(unit * 2));
    }

    #[test]
    fn github_limits_are_told_from_a_refusal() {
        let none = Vec::new;
        let secondary = || br#"{"message":"You have exceeded a secondary rate limit. Please wait."}"#.to_vec();
        assert_eq!(github_limit(403, [Some("0"), Some(" 1796700000 "), None], none), Some(Limited::Primary(Some(1_796_700_000), None)));
        // `Retry-After` on a spent quota is kept for the message; the limit stays the primary one.
        assert_eq!(github_limit(429, [Some("0"), None, Some("5")], none), Some(Limited::Primary(None, Some(5))));
        assert_eq!(github_limit(403, [Some("0"), Some("7"), Some("soon")], secondary), Some(Limited::Primary(Some(7), None)));
        assert_eq!(github_limit(403, [Some("41"), Some("1796700000"), Some("120")], none), Some(Limited::Secondary(Some(120))));
        assert_eq!(github_limit(403, [None, None, Some("Wed, 21 Oct 2026 07:28:00 GMT")], none), Some(Limited::Secondary(None)));
        assert_eq!(github_limit(403, [Some("41"), None, None], secondary), Some(Limited::Secondary(None)));
        let abuse = || b"You have triggered an Abuse Detection mechanism. Please wait a few minutes.".to_vec();
        assert_eq!(github_limit(403, [None, None, None], abuse), Some(Limited::Secondary(None)));
        assert_eq!(github_limit(429, [None, None, None], none), Some(Limited::Secondary(None)));
        assert_eq!(github_limit(403, [Some("41"), Some("1796700000"), None], || b"Bad credentials".to_vec()), None);
        assert_eq!(github_limit(403, [None, None, None], none), None);
    }

    #[test]
    fn a_github_limit_names_the_reset_the_wait_and_the_token() {
        let now: Timestamp = "2026-12-08T15:19:10Z".parse().unwrap();
        let at = |t: &str| Some(t.parse::<Timestamp>().unwrap().as_second());
        let error = |l: Limited, hint: Option<&str>| l.error("https://api.github.com/x", 403, hint.map(String::from), now);
        let msg = |l: Limited, hint: Option<&str>| {
            let e = error(l, hint);
            assert_eq!(e.code, NETWORK);
            e.msg
        };
        // Without a token the remedy is one, so it stays an authentication failure.
        let e = error(Limited::Primary(at("2026-12-08T15:23:00Z"), None), Some("GITHUB_TOKEN"));
        assert_eq!(e.code, AUTH);
        assert_eq!(
            e.msg,
            "https://api.github.com/x: HTTP 403: GitHub API rate limit reached, it resets at 2026-12-08T15:23:00Z (in 4 min); set GITHUB_TOKEN for a far higher limit"
        );
        // A token was sent: its own quota is spent.
        assert!(
            msg(Limited::Primary(at("2026-12-08T15:19:55Z"), None), None).ends_with("reached, it resets at 2026-12-08T15:19:55Z (in 45s)")
        );
        // A reset in the past (clock skew) or none: no wait is made up.
        assert!(msg(Limited::Primary(at("2026-12-08T15:00:00Z"), None), None).ends_with("it resets at 2026-12-08T15:00:00Z"));
        assert!(msg(Limited::Primary(None, None), None).ends_with("GitHub API rate limit reached"));
        assert!(msg(Limited::Primary(Some(i64::MAX), None), None).ends_with("GitHub API rate limit reached"));
        // `Retry-After` comes first, as GitHub asks; without a reset it is the only wait named.
        assert!(msg(Limited::Primary(None, Some(120)), None).ends_with("GitHub API rate limit reached, retry in 2 min"));
        assert!(msg(Limited::Primary(None, Some(4)), None).ends_with("GitHub API rate limit reached"));
        let e = error(Limited::Primary(at("2026-12-08T15:23:00Z"), Some(30)), Some("GITHUB_TOKEN"));
        assert_eq!(e.code, AUTH, "the wait does not change the kind of limit");
        assert!(
            e.msg.ends_with("reached, retry in 30s, it resets at 2026-12-08T15:23:00Z (in 4 min); set GITHUB_TOKEN for a far higher limit")
        );
        assert!(msg(Limited::Secondary(Some(30)), Some("GITHUB_TOKEN")).ends_with("secondary rate limit reached; retry in 30s"));
        assert!(msg(Limited::Secondary(Some(61)), None).ends_with("retry in 2 min"));
        assert!(msg(Limited::Secondary(Some(5)), None).ends_with("retry in 5s"));
        for soon in [0, 4] {
            assert!(msg(Limited::Secondary(Some(soon)), None).ends_with("retry in a minute or later"));
        }
        assert!(msg(Limited::Secondary(None), None).ends_with("retry in a minute or later"));
    }

    #[test]
    fn retries_a_dropped_connection() {
        let (port, accepted) = dropping();
        let mut http = Http::new(Path::new("/nonexistent"), false).unwrap();
        http.backoff = Duration::from_millis(1);
        let e = http.get(&format!("https://127.0.0.1:{port}/packages.json"), 10).unwrap_err();
        assert_eq!(e.code, NETWORK);
        let accepted = accepted.load(std::sync::atomic::Ordering::SeqCst);
        // Windows CI accepted 7 connections for 3 calls; the extra ones come from below this retry
        // loop, so only the lower bound holds there.
        if cfg!(windows) {
            assert!(accepted >= ATTEMPTS, "{accepted}");
        } else {
            assert_eq!(accepted, ATTEMPTS);
        }
    }

    /// A server that drops every connection: its port and the number of connections so far.
    fn dropping() -> (u16, std::sync::Arc<std::sync::atomic::AtomicU32>) {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let accepted = std::sync::Arc::new(std::sync::atomic::AtomicU32::new(0));
        let count = accepted.clone();
        std::thread::spawn(move || {
            for s in listener.incoming() {
                count.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
                drop(s);
            }
        });
        (port, accepted)
    }

    #[test]
    fn an_origin_that_did_not_answer_is_not_dialled_again() {
        let seen = |n: &std::sync::atomic::AtomicU32| n.load(std::sync::atomic::Ordering::SeqCst);
        let ((port, accepted), (other, dialled)) = (dropping(), dropping());
        let mut http = Http::anonymous(false).unwrap();
        http.backoff = Duration::from_millis(1);
        let get = |port: u16, path: &str| http.get(&format!("https://127.0.0.1:{port}/{path}"), 10).unwrap_err();
        let first = get(port, "a.json");
        let before = seen(&accepted);
        let second = get(port, "b.json");
        // On Windows connections come from below the retry loop too, and may be counted late.
        if !cfg!(windows) {
            assert_eq!(seen(&accepted), before);
        }
        assert_eq!(http.given_up.borrow().len(), 1);
        // The URL that was wanted, then the failure of the one that was asked for.
        let wanted = format!("https://127.0.0.1:{port}/b.json");
        assert_eq!((second.code, second.msg), (first.code, format!("{wanted}{NOT_ASKED}{}", first.msg)));
        // Another port is another server.
        get(other, "a.json");
        assert!(seen(&dialled) >= ATTEMPTS);
        assert_eq!(http.given_up.borrow().len(), 2);
    }

    #[test]
    fn a_tls_failure_is_not_retried_and_gives_the_origin_up() {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let accepted = std::sync::Arc::new(std::sync::atomic::AtomicU32::new(0));
        let count = accepted.clone();
        std::thread::spawn(move || {
            for mut s in listener.incoming().flatten() {
                count.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
                // Reads the ClientHello first and the rest after: closing with unread bytes would reset
                // the connection, which is retried.
                let _ = s.read(&mut [0; 16 * 1024]);
                let _ = std::io::Write::write_all(&mut s, b"HTTP/1.1 400 not TLS\r\n\r\n");
                let _ = std::io::copy(&mut s, &mut std::io::sink());
            }
        });
        // The default backoff: a retry would show as a second connection and a slow test.
        let http = Http::anonymous(false).unwrap();
        let get = |path: &str| http.get(&format!("https://127.0.0.1:{port}/{path}"), 10).unwrap_err();
        assert_eq!(get("a.json").code, NETWORK);
        assert_eq!(accepted.load(std::sync::atomic::Ordering::SeqCst), 1);
        assert!(get("b.json").msg.contains(NOT_ASKED));
        assert_eq!((accepted.load(std::sync::atomic::Ordering::SeqCst), http.given_up.borrow().len()), (1, 1));
    }

    /// A TLS server that answers every request with `status`, a `Content-Length` of 100 and only the
    /// start of a body, then hangs or, with `cut`, closes: its port and the number of requests so far.
    fn partial(status: &'static str, start: &'static str, cut: bool) -> (u16, std::sync::Arc<std::sync::atomic::AtomicU32>) {
        let key = rcgen::KeyPair::generate().unwrap();
        let cert = rcgen::CertificateParams::new(vec!["127.0.0.1".to_string()]).unwrap().self_signed(&key).unwrap();
        let config = rustls::ServerConfig::builder_with_provider(rustls::crypto::aws_lc_rs::default_provider().into())
            .with_safe_default_protocol_versions()
            .unwrap()
            .with_no_client_auth()
            .with_single_cert(vec![cert.der().clone()], rustls::pki_types::PrivateKeyDer::Pkcs8(key.serialize_der().into()))
            .unwrap();
        let config = std::sync::Arc::new(config);
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let asked = std::sync::Arc::new(std::sync::atomic::AtomicU32::new(0));
        let count = asked.clone();
        std::thread::spawn(move || {
            let mut open = Vec::new();
            for s in listener.incoming().flatten() {
                let mut s = rustls::StreamOwned::new(rustls::ServerConnection::new(config.clone()).unwrap(), s);
                let _ = s.read(&mut [0; 4096]);
                count.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
                let _ = std::io::Write::write_all(&mut s, format!("HTTP/1.1 {status}\r\nContent-Length: 100\r\n\r\n{start}").as_bytes());
                if !cut {
                    open.push(s);
                }
            }
        });
        (port, asked)
    }

    /// A client that waits one second for a whole answer and trusts `partial`.
    fn impatient() -> Http {
        let agent = ureq::Agent::config_builder()
            .tls_config(TlsConfig::builder().disable_verification(true).build())
            .http_status_as_error(false)
            .timeout_global(Some(Duration::from_secs(1)))
            .build()
            .into();
        Http { agent, ..Http::anonymous(false).unwrap() }
    }

    #[test]
    fn a_body_that_stalls_gives_the_origin_up_and_one_that_breaks_does_not() {
        for (cut, requests) in [(false, 1), (true, 2)] {
            let (port, asked) = partial("200 OK", "{", cut);
            let http = impatient();
            let get = |path: &str| http.get(&format!("https://127.0.0.1:{port}/{path}"), 1000).unwrap_err();
            let (first, second) = (get("a.json"), get("b.json"));
            assert_eq!((first.code, second.code), (NETWORK, NETWORK));
            assert_eq!(asked.load(std::sync::atomic::Ordering::SeqCst), requests, "{} / {}", first.msg, second.msg);
            assert_eq!((first.msg.contains("timeout"), second.msg.contains(NOT_ASKED)), (!cut, !cut), "{}", second.msg);
        }
    }

    #[test]
    fn a_github_refusal_whose_body_stalls_is_a_network_failure() {
        let failure = |start, cut| {
            let (port, _) = partial("403 Forbidden", start, cut);
            let http = impatient();
            let url = format!("https://127.0.0.1:{port}/x");
            let mut resp = http.agent.get(&url).call().unwrap();
            let e = http.github_failure(&Url::parse(&url).unwrap(), &url, &mut resp, false);
            assert_eq!(http.given_up.borrow().len(), usize::from(e.is_some()));
            e.map(|e| (e.code, e.msg.replace(&url, "u")))
        };
        let (code, msg) = failure("{", false).unwrap();
        assert!(code == NETWORK && msg.starts_with("u: HTTP 403: timeout"), "{msg}");
        // What came before the stall can still name the limit; a body that breaks leaves a plain refusal.
        let (code, msg) = failure("secondary rate limit", false).unwrap();
        assert!(code == NETWORK && msg.contains("GitHub API secondary rate limit reached"), "{msg}");
        assert_eq!(failure("{", true), None);
    }

    #[test]
    fn refuses_plain_http_before_any_request() {
        let http = Http::new(Path::new("/nonexistent"), false).unwrap();
        let e = http.get("http://example.com/packages.json", 10).unwrap_err();
        assert_eq!(e.code, NETWORK);
        assert!(e.msg.contains("refusing non-HTTPS"));
    }
}
