//! `outdated` reports a package it cannot check on its row and goes on with the others (D77).
mod common;

use common::*;
use serde_json::{Value, json};

const GONE: &str = "acme/two: not found in its locked repository";

/// `names` (`acme/<skill>`) installed at 1.0.0, each with a 1.1.0 released since.
fn behind(s: &Server, names: &[&str]) -> Project {
    let p = Project::new(s);
    let skills: String = names.iter().map(|n| format!("\"{n}\" = \"^1.0\"\n")).collect();
    p.manifest(s, &skills);
    names.iter().for_each(|n| s.simple(n, "1.0.0", n.split_once('/').unwrap().1));
    p.ok(&["install"]);
    names.iter().for_each(|n| newer(s, n));
    p
}

fn newer(s: &Server, name: &str) {
    let zip = zipball(&[("SKILL.md", &skill_md(name.split_once('/').unwrap().1))]);
    let v = |version, zip| Ver { version, time: Some(ago(240)), zip, extra: None };
    s.package(name, vec![v("1.1.0", zip.clone()), v("1.0.0", zip)]);
}

fn p2(name: &str) -> String {
    format!("/p2/{name}.json")
}

/// Exit code, stdout and stderr.
fn run(p: &Project, args: &[&str]) -> (i32, String, String) {
    let o = p.run(args);
    (o.status.code().unwrap(), String::from_utf8(o.stdout).unwrap(), String::from_utf8(o.stderr).unwrap())
}

fn doc(p: &Project, args: &[&str], code: i32) -> Value {
    let (got, out, err) = run(p, args);
    assert_eq!(got, code, "{out}{err}");
    assert_eq!(out.lines().count(), 1, "{out}");
    serde_json::from_str(&out).unwrap()
}

fn row<'a>(out: &'a str, package: &str) -> Vec<&'a str> {
    out.lines().find(|l| l.starts_with(package)).unwrap_or_else(|| panic!("no {package}: {out}")).split_whitespace().collect()
}

fn asked(s: &Server, prefix: &str) -> usize {
    s.requests().iter().filter(|r| r.path.starts_with(prefix)).count()
}

#[test]
fn a_failed_package_is_reported_on_its_row() {
    let s = Server::start();
    let p = behind(&s, &["acme/one", "acme/two", "acme/zed"]);
    s.respond(&p2("acme/two"), 404, &[], "");
    let (code, out, err) = run(&p, &["outdated"]);
    assert_eq!(code, 1, "{out}{err}");
    assert_eq!(row(&out, "acme/one"), ["acme/one", "1.0.0", "1.1.0", "1.1.0"]);
    assert_eq!(row(&out, "acme/two"), ["acme/two", "1.0.0", "-", "-", "not", "checked"]);
    assert_eq!(row(&out, "acme/zed"), ["acme/zed", "1.0.0", "1.1.0", "1.1.0"]);
    let errors: Vec<&str> = err.lines().filter(|l| l.starts_with("error: ")).collect();
    assert_eq!(errors.len(), 2, "{err}");
    assert!(errors[0].starts_with(&format!("error: {GONE}")), "the package leads the message once: {err}");
    assert_eq!(errors[1], "error: 1 of 3 package(s) could not be checked");
}

#[test]
fn json_carries_the_error_and_its_exit_code() {
    let s = Server::start();
    let p = behind(&s, &["acme/one", "acme/two"]);
    let ok = doc(&p, &["outdated", "--json"], 0);
    assert!(ok["packages"].as_array().unwrap().iter().all(|r| r.as_object().unwrap().get("error") == Some(&Value::Null)), "{ok}");

    for (status, code, says) in [(404, 1, GONE), (403, 2, "two.json: HTTP 403; "), (500, 3, "two.json: HTTP 500")] {
        s.respond(&p2("acme/two"), status, &[("Retry-After", "0")], "");
        let d = doc(&p, &["outdated", "--json"], 1);
        // Everything about the others is as in a run without a failure.
        assert_eq!(d["packages"][0], ok["packages"][0]);
        let r = &d["packages"][1];
        assert_eq!(r["error"]["code"], json!(code), "{r}");
        assert!(r["error"]["message"].as_str().unwrap().contains(says), "{r}");
        assert_eq!(r["error"].as_object().unwrap().get("hint"), Some(&Value::Null));
        assert_eq!((&r["locked"], &r["locked-released"]), (&json!("1.0.0"), &ok["packages"][1]["locked-released"]));
        for unknown in ["within", "latest", "note", "within-released", "latest-released", "eligible"] {
            assert_eq!(r[unknown], Value::Null, "{unknown}: {r}");
        }
    }
}

#[test]
fn a_blocked_repository_fails_only_its_packages() {
    let (s, other) = (Server::start(), Server::start());
    s.simple("acme/one", "1.0.0", "one");
    other.simple("corp/two", "1.0.0", "two");
    let mut p = Project::new(&s);
    trust(&mut p, &[&s, &other]);
    let manifest = |policy: &str| {
        format!(
            "[repositories]\nfix = {{ type = \"composer\", url = \"{}\" }}\ncorp = {{ type = \"composer\", url = \"{}\" }}\n\n[skills]\n\"acme/one\" = \"^1.0\"\n\"corp/two\" = {{ version = \"^1.0\", repository = \"corp\" }}\n\n[policy]\npackagist = false\n{policy}",
            s.url("/packages.json"),
            other.url("/packages.json")
        )
    };
    p.write("skills.toml", &manifest(""));
    p.ok(&["install"]);
    p.write("skills.toml", &manifest("allow-sources = [\"fix\"]\n"));
    let before = other.log().len();
    let d = doc(&p, &["outdated", "--json"], 1);
    assert_eq!((&d["packages"][0]["within"], &d["packages"][0]["error"]), (&json!("1.0.0"), &Value::Null));
    let e = &d["packages"][1]["error"];
    assert_eq!(e["code"], 1);
    assert!(e["message"].as_str().unwrap().contains("allow-sources"), "{e}");
    assert_eq!(other.log().len(), before, "a blocked repository is not asked");
}

#[test]
fn when_every_package_fails_alike_there_is_no_report_and_the_code_stays() {
    let s = Server::start();
    let p = behind(&s, &["acme/one", "acme/two"]);
    for (status, code) in [(403, 2), (500, 3), (404, 1)] {
        for n in ["acme/one", "acme/two"] {
            s.respond(&p2(n), status, &[("Retry-After", "0")], "");
        }
        for args in [&["outdated"][..], &["outdated", "--json"]] {
            let (got, out, err) = run(&p, args);
            assert_eq!((got, out.as_str()), (code, ""), "{err}");
            assert_eq!(err.lines().filter(|l| l.starts_with("error: ")).count(), 1, "{err}");
            // The same refusal by the same server is told once; two missing packages are two facts.
            let others = err.lines().filter(|l| l.starts_with("warning: acme/two: ")).count();
            assert_eq!(others, usize::from(status == 404), "{err}");
            assert_eq!(err.matches("warning: none of 2 package(s) could be checked\n").count(), 1, "{err}");
        }
    }
}

#[test]
fn when_every_package_fails_differently_the_code_is_1() {
    let s = Server::start();
    let p = behind(&s, &["acme/one", "acme/two"]);
    s.respond(&p2("acme/one"), 403, &[], "");
    s.respond(&p2("acme/two"), 404, &[], "");
    let (code, out, err) = run(&p, &["outdated", "--json"]);
    assert_eq!((code, out.as_str()), (1, ""), "{err}");
    let at = |s: &str| err.find(s).unwrap_or_else(|| panic!("no {s:?}: {err}"));
    assert!(at(&format!("warning: {GONE}")) < at("error: https://"), "{err}");
    assert!(err.contains("one.json: HTTP 403"), "{err}");
}

#[test]
fn an_unavailable_registry_is_asked_once() {
    let s = Server::start();
    let p = behind(&s, &["acme/one", "acme/two", "acme/zed"]);
    s.respond("/packages.json", 500, &[("Retry-After", "0")], "");
    let before = s.log().len();
    let (code, out, err) = run(&p, &["outdated"]);
    assert_eq!((code, out.as_str()), (3, ""), "{err}");
    assert_eq!(s.log().len() - before, 3, "one request and its two retries: {:?}", &s.log()[before..]);
    assert!(!err.contains("acme/two"), "the same failure is told once: {err}");
}

#[test]
fn a_registry_that_limits_requests_is_not_asked_for_the_other_packages() {
    let s = Server::start();
    let p = behind(&s, &["acme/one", "acme/two", "acme/zed"]);
    s.respond(&p2("acme/two"), 429, &[("Retry-After", "3600")], "");
    let before = asked(&s, "/p2/");
    let d = doc(&p, &["outdated", "--json"], 1);
    assert_eq!(asked(&s, "/p2/") - before, 2, "acme/zed is not asked for");
    assert_eq!(d["packages"][0]["error"], Value::Null);
    let zed = d["packages"][2]["error"]["message"].as_str().unwrap();
    let repeats = |answer: &str| {
        let url = |n: &str| s.url(&p2(n));
        format!("{}: not asked, this server already failed: {}: {answer}", url("acme/zed"), url("acme/two"))
    };
    assert_eq!(zed, repeats("HTTP 429 (Retry-After: 3600)"));
    assert!(!d["packages"][1]["error"]["message"].as_str().unwrap().contains("not asked"), "{d}");

    // A 429 that names no wait and no quota left is not retried, and is remembered too.
    s.respond(&p2("acme/two"), 429, &[("x-ratelimit-remaining", "0")], "");
    let before = asked(&s, "/p2/");
    let d = doc(&p, &["outdated", "--json"], 1);
    assert_eq!(asked(&s, "/p2/") - before, 2);
    let zed = d["packages"][2]["error"]["message"].as_str().unwrap();
    assert_eq!(zed, repeats("HTTP 429"));
}

#[test]
fn a_server_error_for_one_package_does_not_give_up_the_registry() {
    let s = Server::start();
    let p = behind(&s, &["acme/one", "acme/two"]);
    s.respond(&p2("acme/one"), 500, &[("Retry-After", "0")], "");
    let d = doc(&p, &["outdated", "--json"], 1);
    assert_eq!(d["packages"][0]["error"]["code"], 3);
    assert_eq!((&d["packages"][1]["within"], &d["packages"][1]["error"]), (&json!("1.1.0"), &Value::Null));
}

#[test]
fn after_one_exhausted_retry_a_registry_gets_one_attempt_per_package() {
    let s = Server::start();
    let p = behind(&s, &["acme/one", "acme/two", "acme/zed"]);
    for n in ["acme/one", "acme/two"] {
        s.respond(&p2(n), 503, &[("Retry-After", "0")], "");
    }
    let counts = || ["acme/one", "acme/two", "acme/zed"].map(|n| asked(&s, &p2(n)));
    let before = counts();
    let d = doc(&p, &["outdated", "--json"], 1);
    let after = counts();
    assert_eq!([0, 1, 2].map(|i| after[i] - before[i]), [3, 1, 1]);
    assert_eq!(d["packages"][1]["error"]["code"], 3);
    assert_eq!(d["packages"][2]["within"], "1.1.0", "a path that answers is still read: {d}");
}

#[test]
fn a_registry_that_answered_5xx_still_gets_its_retries_for_a_429() {
    let s = Server::start();
    let p = behind(&s, &["acme/one", "acme/two", "acme/zed"]);
    s.respond(&p2("acme/one"), 503, &[("Retry-After", "0")], "");
    s.respond_once(&p2("acme/two"), 429, &[("Retry-After", "0")], "");
    let before = asked(&s, &p2("acme/two"));
    let d = doc(&p, &["outdated", "--json"], 1);
    assert_eq!(asked(&s, &p2("acme/two")) - before, 2);
    assert_eq!(d["packages"][0]["error"]["code"], 3);
    for i in [1, 2] {
        assert_eq!((&d["packages"][i]["within"], &d["packages"][i]["error"]), (&json!("1.1.0"), &Value::Null), "{d}");
    }
}

#[test]
fn a_spent_github_limit_is_asked_once_and_leaves_the_other_sources() {
    let (s, gh) = (Server::start(), Server::start());
    s.simple("acme/one", "1.0.0", "one");
    let mut p = Project::new(&s);
    trust(&mut p, &[&s, &gh]);
    p.env.push(("SKILLCASK_GITHUB_API".into(), gh.base.clone()));
    let entries = "\"acme/a\" = { github = true, ref = \"main\" }\n\"acme/b\" = { github = true, version = \"^1.0\" }\n";
    p.manifest(&s, &format!("{entries}\"acme/one\" = \"^1.0\"\n"));
    let spent = [("x-ratelimit-remaining", "0")];
    gh.respond("/repos/acme/a/commits/main", 403, &spent, "");
    gh.respond("/repos/acme/b/tags", 403, &spent, "");
    let d = doc(&p, &["outdated", "--json"], 1);
    assert_eq!(gh.log().len(), 1, "{:?}", gh.log());
    for (i, path) in [(0, "/repos/acme/a/"), (1, "/repos/acme/b/")] {
        let e = &d["packages"][i]["error"];
        assert_eq!(e["code"], 2, "without a token the remedy is one: {e}");
        let msg = e["message"].as_str().unwrap();
        assert!(msg.contains(path) && msg.contains("GitHub API rate limit reached") && msg.contains("GITHUB_TOKEN"), "{msg}");
    }
    assert_eq!((&d["packages"][2]["within"], &d["packages"][2]["error"]), (&json!("1.0.0"), &Value::Null));

    // Only GitHub entries: nothing could be checked, so the exit code still asks for a token.
    p.manifest(&s, entries);
    let before = gh.log().len();
    let (code, out, err) = run(&p, &["outdated", "--json"]);
    assert_eq!((code, out.as_str(), gh.log().len() - before), (2, "", 1), "{err}");
    let warnings: Vec<&str> = err.lines().filter(|l| l.starts_with("warning: ")).collect();
    assert_eq!(warnings, ["warning: none of 2 package(s) could be checked"]);
}

#[test]
fn strict_does_not_pass_an_unchecked_package() {
    let s = Server::start();
    let p = behind(&s, &["acme/one", "acme/two"]);
    s.respond(&p2("acme/two"), 404, &[], "");
    let (code, out, err) = run(&p, &["outdated", "--strict", "--json"]);
    assert_eq!(code, 1, "{err}");
    let d: Value = serde_json::from_str(&out).unwrap();
    assert_eq!(d["behind"], json!(["acme/one 1.0.0 -> 1.1.0"]));
    assert!(err.contains("have a newer version within their constraint: acme/one 1.0.0 -> 1.1.0; run skillcask update\n"), "{err}");
    assert!(err.ends_with("error: 1 of 2 package(s) could not be checked\n"), "{err}");

    // Nothing behind: the failure alone is exit 1.
    s.simple("acme/one", "1.0.0", "one");
    let (code, _, err) = run(&p, &["outdated", "--strict"]);
    assert_eq!(code, 1, "{err}");
    assert!(!err.contains("have a newer version"), "{err}");
}

#[test]
fn a_strict_failure_keeps_the_versions_read_before_it() {
    let s = Server::start();
    s.simple("acme/one", "1.0.0", "one");
    let sha = "a".repeat(40);
    let commit = json!({ "sha": sha, "commit": { "committer": { "date": ago(240) } } }).to_string();
    s.put("/repos/acme/tools/commits/main", commit);
    s.put(&format!("/repos/acme/tools/zipball/{sha}"), zipball(&[("SKILL.md", &skill_md("tools"))]));
    let mut p = Project::new(&s);
    p.env.push(("SKILLCASK_GITHUB_API".into(), s.base.clone()));
    p.manifest(&s, "\"acme/one\" = \"^1.0\"\n\"acme/tools\" = { github = true, ref = \"main\" }\n");
    p.ok(&["install"]);
    s.respond("/repos/acme/tools/activity", 400, &[], "");
    let d = doc(&p, &["outdated", "--strict", "--json"], 1);
    let r = &d["packages"][1];
    assert_eq!((&r["within"], &r["latest"], &r["error"]["code"]), (&json!(sha[..12]), &json!(sha[..12]), &json!(3)), "{r}");
    let d = doc(&p, &["outdated", "--json"], 0);
    // The macOS app takes a row with `latest` and no `latest-released` as answered by GitHub, not by a
    // registry, which dates its versions (D67).
    let r = &d["packages"][1];
    assert_eq!((&r["latest"], &r["within-released"], &r["latest-released"]), (&json!(sha[..12]), &Value::Null, &Value::Null), "{r}");
    assert!(d["packages"][0]["latest-released"].is_string(), "{d}");
}

#[test]
fn strict_reports_a_newer_tag_whose_commit_is_not_found() {
    let s = Server::start();
    s.simple("acme/one", "1.0.0", "one");
    let (old, new) = ("1".repeat(40), "2".repeat(40));
    let tag = |v: &str, sha: &str| json!({ "name": v, "commit": { "sha": sha } });
    let commit = |sha: &str, hours| json!({ "sha": sha, "commit": { "committer": { "date": ago(hours) } } }).to_string();
    s.put("/repos/acme/tools/tags", json!([tag("v1.0.0", &old)]).to_string());
    s.put(&format!("/repos/acme/tools/commits/{old}"), commit(&old, 240));
    s.put(&format!("/repos/acme/tools/zipball/{old}"), zipball(&[("SKILL.md", &skill_md("tools"))]));
    let mut p = Project::new(&s);
    p.env.push(("SKILLCASK_GITHUB_API".into(), s.base.clone()));
    p.manifest(&s, "\"acme/one\" = \"^1.0\"\n\"acme/tools\" = { github = true, version = \"^1.0\" }\n");
    p.ok(&["install"]);
    s.put("/repos/acme/tools/tags", json!([tag("v1.1.0", &new), tag("v1.0.0", &old)]).to_string());

    // `update` fails on it, so the gate must not pass.
    p.expect(&["update"], 1);
    let d = doc(&p, &["outdated", "--strict", "--json"], 1);
    let r = &d["packages"][1];
    assert_eq!((&r["within"], &r["error"]["code"]), (&json!("v1.1.0"), &json!(1)), "{r}");
    assert!(r["error"]["message"].as_str().unwrap().contains("not found"), "{r}");

    // Every matching version in the cooldown: `update` has nothing to lock, which is no failure.
    s.put("/repos/acme/tools/tags", json!([tag("v1.1.0", &new)]).to_string());
    s.put(&format!("/repos/acme/tools/commits/{new}"), commit(&new, 1));
    let (code, out, err) = run(&p, &["outdated", "--strict"]);
    assert_eq!(code, 0, "{out}{err}");
    assert!(err.contains("warning: ") && err.contains("min-release-age"), "{err}");
}

#[test]
fn strict_reports_a_commit_list_it_cannot_read() {
    let s = Server::start();
    let (old, new) = ("a".repeat(40), "b".repeat(40));
    let commit = |sha: &str, hours| json!({ "sha": sha, "commit": { "committer": { "date": ago(hours) } } }).to_string();
    s.put("/repos/acme/tools/commits/main", commit(&old, 240));
    s.put(&format!("/repos/acme/tools/zipball/{old}"), zipball(&[("SKILL.md", &skill_md("tools"))]));
    s.simple("acme/one", "1.0.0", "one");
    let mut p = Project::new(&s);
    p.env.push(("SKILLCASK_GITHUB_API".into(), s.base.clone()));
    p.manifest(&s, "\"acme/one\" = \"^1.0\"\n\"acme/tools\" = { github = true, ref = \"main\" }\n");
    p.ok(&["install"]);
    // The head is in the cooldown, so an older commit is looked for.
    s.put("/repos/acme/tools/commits/main", commit(&new, 1));
    s.put("/repos/acme/tools/commits", "{}");
    p.expect(&["update"], 1);
    let d = doc(&p, &["outdated", "--strict", "--json"], 1);
    assert_eq!(d["packages"][1]["error"]["code"], 1, "{d}");
    // No older commit at all: nothing for `update` to lock, which is no failure.
    s.put("/repos/acme/tools/commits", "[]");
    p.expect(&["update"], 1);
    p.ok(&["outdated", "--strict"]);
}

/// `acme/one` in one registry and `corp/two` in another, both of which refuse the token of `COMPOSER_AUTH`;
/// `extra` entries come from the first.
fn refused_by_two(s: &Server, other: &Server, extra: &str) -> Project {
    let mut p = Project::new(s);
    trust(&mut p, &[s, other]);
    let host = |s: &Server| s.base.trim_start_matches("https://").to_string();
    p.env.push(("COMPOSER_AUTH".into(), json!({ "bearer": { host(s): "s3cret", host(other): "s3cret" } }).to_string()));
    let repo = |name: &str, s: &Server| format!("{name} = {{ type = \"composer\", url = \"{}\" }}\n", s.url("/packages.json"));
    p.write(
        "skills.toml",
        &format!(
            "[repositories]\n{}{}\n[skills]\n\"acme/one\" = {{ version = \"^1.0\", repository = \"fix\" }}\n\"corp/two\" = {{ version = \"^1.0\", repository = \"corp\" }}\n{extra}\n[policy]\npackagist = false\n",
            repo("fix", s),
            repo("corp", other)
        ),
    );
    s.simple("acme/one", "1.0.0", "one");
    other.simple("corp/two", "1.0.0", "two");
    s.respond(&p2("acme/one"), 403, &[], "");
    other.respond(&p2("corp/two"), 403, &[], "");
    p
}

const REMEDY: &str = "; the refused token came from COMPOSER_AUTH; replace it in COMPOSER_AUTH";

#[test]
fn only_the_first_failure_has_a_hint_line() {
    let (s, other) = (Server::start(), Server::start());
    s.simple("acme/zed", "1.0.0", "zed");
    let p = refused_by_two(&s, &other, "\"acme/zed\" = { version = \"^1.0\", repository = \"fix\" }\n");
    let (code, _, err) = run(&p, &["outdated"]);
    assert_eq!(code, 1, "{err}");
    let lines: Vec<&str> = err.lines().collect();
    assert!(lines[0].starts_with("error: acme/one: https://") && lines[0].ends_with("came from COMPOSER_AUTH"), "{err}");
    assert!(lines[1].starts_with("  hint: replace it in COMPOSER_AUTH"), "{err}");
    assert!(lines[2].starts_with("error: corp/two: https://") && lines[2].contains(REMEDY), "{err}");
    assert_eq!((err.matches("  hint: ").count(), err.contains("s3cret")), (1, false), "{err}");
}

#[test]
fn when_no_package_can_be_checked_a_warning_carries_its_remedy() {
    let (s, other) = (Server::start(), Server::start());
    let p = refused_by_two(&s, &other, "");
    for args in [&["outdated"][..], &["outdated", "--json"]] {
        let (code, out, err) = run(&p, args);
        assert_eq!((code, out.as_str()), (2, ""), "{err}");
        let warning = err.lines().find(|l| l.starts_with("warning: corp/two: https://")).unwrap_or_else(|| panic!("{err}"));
        assert!(warning.contains(REMEDY), "{err}");
        // The `hint:` line belongs to the error that ends the command.
        let (_, end) = err.split_once("\nerror: https://").unwrap_or_else(|| panic!("{err}"));
        assert!(end.contains("one.json: HTTP 403") && end.contains("\n  hint: replace it in COMPOSER_AUTH"), "{err}");
        assert_eq!((err.matches("  hint: ").count(), err.contains("s3cret")), (1, false), "{err}");
    }
}

#[test]
fn failures_at_one_server_with_another_remedy_are_all_told() {
    // git and a registry refuse the same token with the same words, but what replaces it differs (D78).
    let s = Server::start();
    for n in ["acme/one", "acme/two"] {
        s.simple(n, "1.0.0", n.split_once('/').unwrap().1);
    }
    let mut p = Project::new(&s);
    let git = format!("{{ git = \"{}\", ref = \"main\" }}", s.url("/acme/git.git"));
    p.manifest(&s, &format!("\"acme/git\" = {git}\n\"acme/one\" = \"^1.0\"\n\"acme/two\" = \"^1.0\"\n"));
    let host = s.base.trim_start_matches("https://").to_string();
    p.env.push(("COMPOSER_AUTH".into(), json!({ "bearer": { host: "s3cret" } }).to_string()));
    for path in [&p2("acme/one"), &p2("acme/two"), "/acme/git.git/info/refs"] {
        s.respond(path, 403, &[], "");
    }
    for args in [&["outdated"][..], &["outdated", "--json"]] {
        let (code, out, err) = run(&p, args);
        assert_eq!((code, out.as_str()), (2, ""), "{err}");
        let warnings: Vec<&str> = err.lines().filter(|l| l.starts_with("warning: ")).collect();
        // acme/two fails exactly as acme/one, so it is not told again.
        assert_eq!(warnings.len(), 2, "{err}");
        assert!(warnings[0].starts_with("warning: acme/one: https://") && warnings[0].contains(REMEDY), "{err}");
        assert_eq!(warnings[1], "warning: none of 3 package(s) could be checked");
        let (_, end) = err.split_once("\nerror: https://").unwrap_or_else(|| panic!("{err}"));
        assert!(end.contains("/acme/git.git/info/refs") && end.contains("add `http-basic` for "), "{err}");
        assert!(!warnings[0].contains("add `http-basic` for ") && !err.contains("s3cret"), "{err}");
    }
}

#[test]
fn an_error_prints_no_credentials() {
    let s = Server::start();
    let mut p = behind(&s, &["acme/one", "acme/two"]);
    let host = s.base.trim_start_matches("https://").to_string();
    p.env.push(("COMPOSER_AUTH".into(), json!({ "bearer": { host: "s3cret" } }).to_string()));
    s.redirect(&p2("acme/two"), &format!("{}/private?token=s3cret", s.base.replace("https://", "https://user:s3cret@")));
    s.respond("/private", 403, &[], "s3cret");
    let (code, out, err) = run(&p, &["outdated", "--json"]);
    assert_eq!(code, 1, "{out}{err}");
    assert!(out.contains("/private?") && !out.contains("s3cret") && !err.contains("s3cret"), "{out}{err}");
}
