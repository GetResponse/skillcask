//! Credentials from git's credential helper, so tokens can live in the macOS Keychain, the Windows
//! Credential Manager or libsecret instead of a plain-text `auth.json`. Asked per host after the
//! Composer sources; `SKILLCASK_GIT_CREDENTIALS=0` turns it off.

use std::io::Write;
use std::process::{Command, Stdio};

use crate::bail;
use crate::error::{AUTH, Result};

/// Username that marks a token for the `PRIVATE-TOKEN` header (GitLab).
pub const PRIVATE_TOKEN: &str = "PRIVATE-TOKEN";
/// Username git uses for OAuth tokens; sent as `Authorization: Bearer`.
pub const OAUTH2: &str = "oauth2";

pub fn enabled() -> bool {
    std::env::var("SKILLCASK_GIT_CREDENTIALS").map_or(true, |v| v != "0" && !v.eq_ignore_ascii_case("false"))
}

/// The host `auth set` and `auth remove` mean by `input`: `host`, `host:port` or an `https://` URL, whose
/// path and username are ignored, keyed as `http::auth_key` looks it up. `None` for anything else a URL
/// parser would still find a host in, such as `mailto:me@host`, a URL with a password or `8443`, an address.
pub fn host_key(input: &str) -> Option<String> {
    let input = input.trim();
    // `git.example.com:8443` is also a valid URL, with the scheme `git.example.com`.
    let rest = match input.split_once("://") {
        Some((scheme, rest)) if scheme.eq_ignore_ascii_case("https") => rest,
        Some(_) => return None,
        None => input,
    };
    if rest.contains(|c: char| matches!(c, '?' | '#' | '\\') || c.is_whitespace() || c.is_control()) {
        return None;
    }
    let authority = rest.split('/').next()?;
    let (user, host) = authority.rsplit_once('@').unwrap_or(("", authority));
    // A password would be dropped without a word; `file:/x` has an empty port.
    if user.contains(':') || host.contains('%') || host.ends_with(':') {
        return None;
    }
    let url = url::Url::parse(&format!("https://{host}")).ok()?;
    // `8443` parses as the address 0.0.32.251.
    let other_address = matches!(url.host(), Some(url::Host::Ipv4(ip)) if host.split(':').next() != Some(&*ip.to_string()));
    if other_address || url.port() == Some(0) { None } else { crate::http::auth_key(&url) }
}

/// `input` for the error that refuses it, without what may be a secret: whatever stands before an `@`, after
/// a `/` or in a query, and what is in the place of a port but is no number.
pub fn shown_host(input: &str) -> String {
    let input = input.trim();
    let (lead, rest) = match (input.rfind('@'), input.find("://")) {
        (Some(at), _) => ("…@", &input[at + 1..]),
        (None, Some(i)) => input.split_at(i + 3),
        (None, None) => ("", input),
    };
    let (authority, tail) = rest.split_at(rest.find(['/', '\\', '?', '#']).unwrap_or(rest.len()));
    let tail = tail.chars().next().map(|c| format!("{c}…")).unwrap_or_default();
    match authority.split_once(':') {
        Some((host, port)) if !port.bytes().all(|b| b.is_ascii_digit()) && authority.parse::<std::net::Ipv6Addr>().is_err() => {
            format!("{lead}{host}:…")
        }
        _ => format!("{lead}{authority}{tail}"),
    }
}

/// `git credential <action>` with `input` on stdin; `None` when git is missing or fails. Without
/// `prompt` git must not ask: no terminal prompt, no askpass program, no credential manager UI.
fn git(action: &str, input: &str, prompt: bool) -> Option<String> {
    let mut c = Command::new("git");
    if !prompt {
        // An empty core.askPass with GIT_ASKPASS unset also skips SSH_ASKPASS.
        c.args(["-c", "core.askPass=", "-c", "credential.interactive=never"])
            .env("GIT_TERMINAL_PROMPT", "0")
            .env("GCM_INTERACTIVE", "never")
            .env_remove("GIT_ASKPASS")
            .env_remove("SSH_ASKPASS")
            .stderr(Stdio::null());
    }
    let mut child = c.args(["credential", action]).stdin(Stdio::piped()).stdout(Stdio::piped()).spawn().ok()?;
    child.stdin.take()?.write_all(input.as_bytes()).ok()?;
    let out = child.wait_with_output().ok()?;
    out.status.success().then(|| String::from_utf8_lossy(&out.stdout).into_owned())
}

/// `host` is `host` or `host:port`, from a parsed URL, so it holds no newline.
fn describe(host: &str, username: Option<&str>, password: Option<&str>) -> String {
    let mut s = format!("protocol=https\nhost={host}\n");
    for (k, v) in [("username", username), ("password", password)] {
        if let Some(v) = v {
            s.push_str(&format!("{k}={v}\n"));
        }
    }
    s + "\n"
}

fn field(out: &str, key: &str) -> Option<String> {
    out.lines().find_map(|l| l.strip_prefix(key)?.strip_prefix('=')).filter(|v| !v.is_empty()).map(String::from)
}

/// (username, password) git's helper holds for `https://<host>`. The usernames `auth set` stores
/// come first: without a username the Keychain returns the first entry for the host, often the
/// user's own git login, which the GitLab API ignores and answers 404.
pub fn fill(host: &str) -> Option<(String, String)> {
    [Some(PRIVATE_TOKEN), Some(OAUTH2), None].into_iter().find_map(|user| {
        let out = git("fill", &describe(host, user, None), false)?;
        Some((field(&out, "username")?, field(&out, "password")?))
    })
}

/// Stores a token for `host` with git's helper. `token`: from a pipe; `None` lets git prompt
/// without echo. Returns the token's length in characters and the helpers that keep it, so the
/// user can tell the paste arrived without the token being shown.
pub fn store(host: &str, username: &str, token: Option<&str>) -> Result<(usize, String)> {
    // A newline would add fields to git's credential protocol.
    if username.is_empty()
        || token == Some("")
        || [Some(username), token].into_iter().flatten().any(|v| v.contains(|c: char| c.is_control()))
    {
        bail!(AUTH, "the username and token must be one line without control characters");
    }
    let helpers = Command::new("git").args(["config", "--get-all", "credential.helper"]).output();
    let helpers = helpers.map(|o| String::from_utf8_lossy(&o.stdout).into_owned()).unwrap_or_default();
    if helpers.trim().is_empty() {
        bail!(AUTH, "git has no credential helper; set credential.helper (osxkeychain, manager or libsecret) first");
    }
    if helpers.lines().any(|h| h.trim() == "store") {
        crate::ui::warn("git's credential helper `store` keeps the token in plain text in ~/.git-credentials");
    }
    // A stored token would be returned instead of the prompt.
    git("reject", &describe(host, Some(username), None), false);
    let token = match token {
        Some(t) => t.to_string(),
        None => {
            let out = git("fill", &describe(host, Some(username), None), true)
                .ok_or_else(|| crate::error::Error::new(AUTH, "no token entered"))?;
            field(&out, "password").ok_or_else(|| crate::error::Error::new(AUTH, "no token entered"))?
        }
    };
    if git("approve", &describe(host, Some(username), Some(&token)), false).is_none() {
        bail!(AUTH, "git credential approve failed for {host}");
    }
    let helpers: Vec<&str> = helpers.lines().map(str::trim).filter(|h| !h.is_empty()).collect();
    Ok((token.chars().count(), helpers.join(", ")))
}

/// Only the entry of `username`: without one git would erase every credential for the host,
/// including the user's own for git itself.
pub fn remove(host: &str, username: &str) -> Result<()> {
    if username.is_empty() || username.contains(|c: char| c.is_control()) {
        bail!(AUTH, "invalid username {username:?}");
    }
    if git("reject", &describe(host, Some(username), None), false).is_none() {
        bail!(AUTH, "git credential reject failed for {host}");
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_host_is_the_one_the_reader_sees() {
        for (input, key) in [
            ("git.example.com", "git.example.com"),
            ("git.example.com:8443", "git.example.com:8443"),
            ("localhost:8443", "localhost:8443"),
            ("GIT.Example.com:443", "git.example.com"),
            ("git.example.com:8443/group/project", "git.example.com:8443"),
            ("git.example.com/", "git.example.com"),
            ("https://git.example.com", "git.example.com"),
            ("HTTPS://git.example.com:8443/a%20b", "git.example.com:8443"),
            ("https://me@git.example.com/x", "git.example.com"),
            ("me@git.example.com:8443", "git.example.com:8443"),
            ("b\u{fc}cher.example", "xn--bcher-kva.example"),
            ("127.0.0.1", "127.0.0.1"),
            ("127.0.0.1:8443", "127.0.0.1:8443"),
            ("[::1]", "[::1]"),
            ("[::1]:8443", "[::1]:8443"),
            ("https://[::1]:8443", "[::1]:8443"),
            (" git.example.com ", "git.example.com"),
        ] {
            assert_eq!(host_key(input).as_deref(), Some(key), "{input:?}");
        }
        for input in [
            "",
            "https://",
            "https:/x",
            "https:x",
            "https:///x",
            "http://h.example",
            "ftp://h.example",
            "h.example:",
            "h.example:0",
            "h.example:port",
            "h.example:99999",
            "::1",
            "file:/etc",
            "mailto:me@h.example",
            "me:secret@h.example",
            "https://me:secret@h.example",
            "h.example?x",
            "h.example#x",
            "h.example/?u=https://y",
            "other.example\\@h.example",
            "h.exa\tmple",
            "h.exa\nmple",
            "%68.example",
            "8443",
            "0x7f.1",
        ] {
            assert_eq!(host_key(input), None, "{input:?}");
        }
    }

    #[test]
    fn a_refused_host_is_shown_without_what_may_be_a_secret() {
        for (input, shown) in [
            ("h:s3cret", "h:…"),
            ("https://u:s3cret", "https://u:…"),
            ("h:s3cret:99", "h:…"),
            ("h:s3/cret", "h:…"),
            ("u:s3cret@h", "…@h"),
            ("u:s3cret@x://y", "…@x:/…"),
            ("https://h/?private_token=s3cret", "https://h/…"),
            ("h#s3cret", "h#…"),
            ("h:99999", "h:99999"),
            ("h:0", "h:0"),
            ("h:", "h:"),
            ("::1", "::1"),
            ("ftp://h:21", "ftp://h:21"),
            ("8443", "8443"),
            ("", ""),
        ] {
            assert_eq!(shown_host(input), shown, "{input:?}");
        }
    }

    #[test]
    fn describes_and_reads_the_protocol() {
        assert_eq!(describe("h:8443", Some("u"), None), "protocol=https\nhost=h:8443\nusername=u\n\n");
        let out = "protocol=https\nhost=h\nusername=oauth2\npassword=a=b\n";
        assert_eq!((field(out, "username").as_deref(), field(out, "password").as_deref()), (Some("oauth2"), Some("a=b")));
        assert_eq!(field("password=\n", "password"), None);
    }
}
