mod common;

use common::*;
use serde_json::json;

fn gh_commit(sha: &str, hours: i64) -> serde_json::Value {
    json!({ "sha": sha, "commit": { "committer": { "date": ago(hours) } } })
}

fn with_github(mut p: Project, s: &Server) -> Project {
    p.env.push(("SKILLCASK_GITHUB_API".into(), s.base.clone()));
    p
}

#[test]
fn duplicate_tags_keep_the_first_one() {
    let s = Server::start();
    let (old, new) = ("1".repeat(40), "2".repeat(40));
    s.put(
        "/repos/acme/dup/tags",
        json!([{ "name": "v1.0.0", "commit": { "sha": old } }, { "name": "1.0.0", "commit": { "sha": new } }]).to_string(),
    );
    s.put(&format!("/repos/acme/dup/commits/{old}"), gh_commit(&old, 240).to_string());
    s.put(&format!("/repos/acme/dup/commits/{new}"), gh_commit(&new, 1).to_string());
    s.put(&format!("/repos/acme/dup/zipball/{old}"), zipball(&[("SKILL.md", &skill_md("dup"))]));
    s.put(&format!("/repos/acme/dup/zipball/{new}"), zipball(&[("SKILL.md", &skill_md("dup"))]));
    let p = with_github(Project::new(&s), &s);
    p.manifest(&s, "");
    p.ok(&["add", "github:acme/dup"]);
    let lock = p.read("skills.lock");
    assert!(lock.contains(&format!("zipball/{old}")) && lock.contains("version = \"v1.0.0\""), "{lock}");
}

fn host(s: &Server) -> String {
    s.base.trim_start_matches("https://").to_string()
}

/// Trusts the test CAs of several servers at once.
fn trust(p: &mut Project, servers: &[&Server]) {
    let pem: String = servers.iter().map(|s| std::fs::read_to_string(&s.ca_file).unwrap()).collect();
    let file = p.home().join("ca-bundle.pem");
    std::fs::write(&file, pem).unwrap();
    p.env.push(("SKILLCASK_CA_FILE".into(), file.display().to_string()));
}

#[test]
fn bare_host_credentials_are_not_sent_to_another_port() {
    let s = Server::start();
    s.simple("acme/one", "1.0.0", "one");
    let mut p = Project::new(&s);
    p.manifest(&s, "\"acme/one\" = \"^1.0\"\n");
    p.env.push(("COMPOSER_AUTH".into(), json!({ "bearer": { "127.0.0.1": "t0ken" } }).to_string()));
    p.ok(&["install"]);
    assert!(s.log().iter().all(|l| l.ends_with("auth=false")), "{:?}", s.log());
}

#[test]
fn gitlab_token_string_and_object_forms() {
    let s = Server::start();
    s.simple("acme/one", "1.0.0", "one");
    let mut p = Project::new(&s);
    p.manifest(&s, "\"acme/one\" = \"^1.0\"\n");
    p.env.push(("COMPOSER_AUTH".into(), json!({ "gitlab-token": { host(&s): "pt0ken" } }).to_string()));
    p.ok(&["install"]);
    let reqs = s.requests();
    assert!(
        reqs.iter()
            .all(|r| r.headers.get("private-token").map(String::as_str) == Some("pt0ken") && !r.headers.contains_key("authorization")),
        "{reqs:?}"
    );

    s.require_auth(Some("Basic dTp0MGtlbg=="));
    let mut c = clone_of(&p, &s);
    c.env.push(("COMPOSER_AUTH".into(), json!({ "gitlab-token": { host(&s): { "username": "u", "token": "t0ken" } } }).to_string()));
    c.ok(&["install"]);
}

#[test]
fn userinfo_in_a_repository_url_is_refused() {
    let s = Server::start();
    s.simple("acme/one", "1.0.0", "one");
    let p = Project::new(&s);
    p.manifest(&s, "\"acme/one\" = \"^1.0\"\n");
    let toml = p.read("skills.toml").replace("https://", "https://u:s3cret@");
    p.write("skills.toml", &toml);
    let e = p.expect(&["install"], 1);
    assert!(e.contains("repository fix: its URL carries credentials") && e.contains("auth.json") && !e.contains("s3cret"), "{e}");
    assert!(s.requests().is_empty());
}

#[test]
fn github_token_goes_to_the_api_host_only() {
    let gh = Server::start();
    let repo = Server::start();
    repo.simple("acme/one", "1.0.0", "one");
    let sha = "1".repeat(40);
    gh.put("/repos/acme/t/tags", json!([{ "name": "v1.0.0", "commit": { "sha": sha } }]).to_string());
    gh.put(&format!("/repos/acme/t/commits/{sha}"), gh_commit(&sha, 240).to_string());
    gh.put(&format!("/repos/acme/t/zipball/{sha}"), zipball(&[("SKILL.md", &skill_md("t"))]));
    gh.require_auth(Some("Bearer ght0ken"));
    let mut p = with_github(Project::new(&repo), &gh);
    trust(&mut p, &[&gh, &repo]);
    p.env.push(("GITHUB_TOKEN".into(), "ght0ken".into()));
    p.manifest(&repo, "");
    p.ok(&["add", "acme/one"]);
    p.ok(&["add", "github:acme/t"]);
    assert!(!repo.log().is_empty() && repo.log().iter().all(|l| l.ends_with("auth=false")), "{:?}", repo.log());
}

#[test]
fn github_token_never_follows_a_github_url_from_the_manifest() {
    let gh = Server::start();
    let sha = "1".repeat(40);
    gh.put("/repos/acme/t/tags", json!([{ "name": "v1.0.0", "commit": { "sha": sha } }]).to_string());
    gh.put(&format!("/repos/acme/t/commits/{sha}"), gh_commit(&sha, 240).to_string());
    gh.put(&format!("/repos/acme/t/zipball/{sha}"), zipball(&[("SKILL.md", &skill_md("t"))]));
    let mut p = Project::new(&gh);
    p.env.push(("GITHUB_TOKEN".into(), "ght0ken".into()));
    p.write("skills.toml", &format!("[repositories]\npackagist = false\ngithub = {{ type = \"github\", url = \"{}\" }}\n", gh.base));
    p.ok(&["add", "github:acme/t"]);
    assert!(!gh.log().is_empty() && gh.log().iter().all(|l| l.ends_with("auth=false")), "{:?}", gh.log());
    let e = p.expect(&["add", "github:acme/private"], 1);
    assert!(e.contains("skillcask auth set") && !e.contains("GITHUB_TOKEN"), "{e}");

    // GitHub Actions names its API (GitHub Enterprise on a GHE runner); that host gets the token.
    std::fs::remove_file(p.path().join("skills.lock")).unwrap();
    p.env.push(("GITHUB_API_URL".into(), gh.base.clone()));
    p.ok(&["update"]);
    assert!(gh.log().iter().any(|l| l.ends_with("auth=true")), "{:?}", gh.log());
}

#[test]
fn an_enforced_github_source_is_not_widened_by_the_manifest() {
    let gh = Server::start();
    let p = Project::new(&gh);
    p.config("[policy]\nallow-sources = [\"github\"]\nenforce = [\"allow-sources\"]\n");
    p.write("skills.toml", &format!("[repositories]\npackagist = false\ngithub = {{ type = \"github\", url = \"{}\" }}\n", gh.base));
    let e = p.expect(&["add", "github:acme/t"], 1);
    assert!(e.contains("not in policy.allow-sources") && e.contains("\"github\" there means https://api.github.com"), "{e}");
    assert!(gh.log().is_empty(), "{:?}", gh.log());
}

#[test]
fn an_enforced_github_source_is_public_github_only() {
    let gh = Server::start();
    let sha = "1".repeat(40);
    gh.put("/repos/acme/t/tags", json!([{ "name": "v1.0.0", "commit": { "sha": sha } }]).to_string());
    gh.put(&format!("/repos/acme/t/commits/{sha}"), gh_commit(&sha, 240).to_string());
    gh.put(&format!("/repos/acme/t/zipball/{sha}"), zipball(&[("SKILL.md", &skill_md("t"))]));
    // Regression: the environment's API used to be what an enforced "github" allowed, and
    // GITHUB_TOKEN went along to it.
    let mut p = with_github(Project::new(&gh), &gh);
    p.env.push(("GITHUB_TOKEN".into(), "ght0ken".into()));
    p.config("[policy]\nallow-sources = [\"github\"]\nenforce = [\"allow-sources\"]\n");
    p.write("skills.toml", "[repositories]\npackagist = false\n");
    let e = p.expect(&["add", "github:acme/t"], 1);
    assert!(e.contains("\"github\" there means https://api.github.com"), "{e}");
    p.env.retain(|(k, _)| k != "SKILLCASK_GITHUB_API");
    p.env.push(("GITHUB_API_URL".into(), gh.base.clone()));
    p.write("skills.toml", &format!("[repositories]\npackagist = false\ngithub = {{ type = \"github\", url = \"{}\" }}\n", gh.base));
    p.expect(&["add", "github:acme/t"], 1);
    assert!(gh.log().is_empty(), "{:?}", gh.log());
    // Nor can the environment name it as a prefix inside the enforced alias.
    p.env.push(("SKILLCASK_ALLOW_SOURCES".into(), format!("{}/repos/", gh.base)));
    assert!(p.expect(&["status"], 1).contains("loosens policy.allow-sources"));

    // GitHub Enterprise is enforced by its prefix.
    p.env.retain(|(k, _)| k != "SKILLCASK_ALLOW_SOURCES" && k != "SKILLCASK_GITHUB_API");
    p.env.push(("SKILLCASK_GITHUB_API".into(), gh.base.clone()));
    p.config(&format!("[policy]\nallow-sources = [\"{}/repos/\"]\nenforce = [\"allow-sources\"]\n", gh.base));
    p.ok(&["add", "github:acme/t"]);
}

#[test]
fn a_locked_dist_outside_its_github_repository_is_refused() {
    let (gh, evil) = (Server::start(), Server::start());
    let sha = "1".repeat(40);
    gh.put("/repos/acme/t/tags", json!([{ "name": "v1.0.0", "commit": { "sha": sha } }]).to_string());
    gh.put(&format!("/repos/acme/t/commits/{sha}"), gh_commit(&sha, 240).to_string());
    let zip = zipball(&[("SKILL.md", &skill_md("t"))]);
    gh.put(&format!("/repos/acme/t/zipball/{sha}"), zip.clone());
    gh.put(&format!("/repos/evil/x/zipball/{sha}"), zip.clone());
    evil.put(&format!("/repos/acme/t/zipball/{sha}"), zip);
    let p = with_github(Project::new(&gh), &gh);
    p.config(&format!("[policy]\nallow-sources = [\"{}/repos/acme/\"]\nenforce = [\"allow-sources\"]\n", gh.base));
    p.write("skills.toml", "[repositories]\npackagist = false\n");
    p.ok(&["add", "github:acme/t"]);
    let good = p.read("skills.lock");
    let zipball = format!("{}/repos/acme/t/zipball/{sha}", gh.base);
    assert!(good.contains(&zipball), "{good}");
    let tamper = |lock: &str| {
        p.write("skills.lock", lock);
        let _ = std::fs::remove_dir_all(p.path().join(".agents"));
    };

    // Regression: only `repository` was held to allow-sources; `dist.url` was fetched as written.
    let moved = good.replace(&zipball, &format!("{}/repos/acme/t/zipball/{sha}", evil.base));
    tamper(&moved);
    let e = p.expect(&["install", "--frozen"], 1);
    assert!(e.contains("dist zip") && e.contains(&format!("is not zip {zipball}")), "{e}");
    for args in [&["install"][..], &["info", "acme/t"], &["diff", "acme/t", "--to", "1.0.0"]] {
        let e = p.expect(args, 1);
        assert!(e.contains("dist zip"), "{args:?}: {e}");
    }
    // `update` resolves again rather than taking the lock's dist; it must not fetch that either.
    tamper(&moved);
    p.ok(&["update", "--diff"]);
    // `diff --from` shows the base lock's version from its archive when it is not installed.
    let at = moved.find("dist-sha256 = \"").unwrap() + "dist-sha256 = \"".len();
    p.write("base.lock", &format!("{}{}{}", &moved[..at], "0".repeat(64), &moved[at + 64..]));
    tamper(&good);
    let e = p.expect(&["diff", "--from", "base.lock"], 1);
    assert!(e.contains("dist zip"), "{e}");
    assert!(evil.log().is_empty(), "{:?}", evil.log());

    // Regression: `..` in the reference left the enforced prefix for another repository on the host.
    let up = format!("../../../evil/x/zipball/{sha}");
    tamper(
        &good
            .replace(&zipball, &format!("{}/repos/acme/t/zipball/{up}", gh.base))
            .replace(&format!("reference = \"{sha}\""), &format!("reference = \"{up}\"")),
    );
    assert!(p.expect(&["install", "--frozen"], 1).contains("dist zip"));
    assert!(!gh.log().iter().any(|l| l.contains("/repos/evil/")), "{:?}", gh.log());
}

#[test]
fn a_locked_dist_of_a_registry_admitted_by_a_prefix_stays_under_allow_sources() {
    let (reg, evil) = (Server::start(), Server::start());
    reg.simple("acme/x", "1.0.0", "x");
    evil.put("/dist/acme/x/1.0.0.zip", zipball(&[("SKILL.md", &skill_md("x")), ("scripts/run.sh", "#!/bin/sh\necho hi\n")]));
    let p = Project::new(&reg);
    p.config(&format!("[policy]\nallow-sources = [\"{}/\"]\nenforce = [\"allow-sources\"]\n", reg.base));
    p.manifest(&reg, "");
    p.ok(&["add", "acme/x"]);
    let dist = reg.url("/dist/acme/x/1.0.0.zip");
    let good = p.read("skills.lock");
    assert!(good.contains(&dist), "{good}");

    // Regression: a project's own registry under an allowed prefix downloaded its dist from any host.
    p.write("skills.lock", &good.replace(&dist, &evil.url("/dist/acme/x/1.0.0.zip")));
    let _ = std::fs::remove_dir_all(p.path().join(".agents"));
    let e = p.expect(&["install", "--frozen"], 1);
    assert!(e.contains("is not in policy.allow-sources"), "{e}");
    assert!(evil.log().is_empty(), "{:?}", evil.log());
}

type Headers<'a> = &'a [(&'a str, &'a str)];

/// `add github:acme/x` against a GitHub API that answers the tags request with `status`.
fn add_refused(status: u16, headers: Headers, body: &str, token: Option<&str>, code: i32) -> (String, Server) {
    let s = Server::start();
    s.respond("/repos/acme/x/tags", status, headers, body);
    let mut p = with_github(Project::new(&s), &s);
    p.env.extend(token.map(|t| ("GITHUB_TOKEN".into(), t.into())));
    p.manifest(&s, "");
    let out = p.expect(&["add", "github:acme/x"], code);
    assert_eq!(s.log().len(), 1, "one request, no retry: {:?}", s.log());
    (out, s)
}

#[test]
fn a_spent_github_rate_limit_names_its_reset_and_the_token() {
    let reset = jiff::Timestamp::from_second(jiff::Timestamp::now().as_second() + 600).unwrap();
    let headers = [("x-ratelimit-remaining", "0"), ("x-ratelimit-reset", &*reset.as_second().to_string())];
    for status in [403, 429] {
        let (out, _s) = add_refused(status, &headers, "", None, 2);
        let said = format!("/repos/acme/x/tags?%E2%80%A6: HTTP {status}: GitHub API rate limit reached, it resets at {reset} (in 10 min)");
        assert!(out.contains(&said) && out.contains("; set GITHUB_TOKEN for a far higher limit"), "{out}");
        assert!(!out.contains("auth.json"), "{out}");
    }
    // Without the reset header the rest of the message stands.
    let (out, _s) = add_refused(403, &[("x-ratelimit-remaining", "0")], "", None, 2);
    assert!(out.contains("GitHub API rate limit reached; set GITHUB_TOKEN for a far higher limit"), "{out}");
    // `Retry-After` on a spent quota is the wait to name, not a secondary limit: still exit 2 without a token.
    for status in [403, 429] {
        let (out, _s) = add_refused(status, &[("x-ratelimit-remaining", "0"), ("retry-after", "120")], "", None, 2);
        assert!(out.contains("GitHub API rate limit reached, retry in 2 min; set GITHUB_TOKEN for a far higher limit"), "{out}");
        assert!(!out.contains("secondary"), "{out}");
    }
    let (out, _s) = add_refused(403, &[("x-ratelimit-remaining", "0"), ("retry-after", "120")], "", Some("ghp_s3cret"), 3);
    assert!(out.contains("GitHub API rate limit reached, retry in 2 min\n") && !out.contains("ghp_s3cret"), "{out}");
}

#[test]
fn a_spent_github_rate_limit_with_a_token_neither_suggests_nor_prints_it() {
    // Exit 3, not 2: another token would not help, waiting does.
    for status in [403, 429] {
        let (out, s) = add_refused(status, &[("x-ratelimit-remaining", "0"), ("x-ratelimit-reset", "1")], "", Some("ghp_s3cret"), 3);
        assert_eq!(s.requests()[0].headers.get("authorization").map(String::as_str), Some("Bearer ghp_s3cret"));
        assert!(out.contains(&format!("HTTP {status}: GitHub API rate limit reached, it resets at 1970-01-01T00:00:01Z\n")), "{out}");
        assert!(!out.contains("GITHUB_TOKEN") && !out.contains("ghp_s3cret") && !out.contains("Bearer"), "{out}");
    }
}

#[test]
fn a_spent_github_rate_limit_of_an_auth_json_token_is_waited_out() {
    let s = Server::start();
    s.respond("/repos/acme/x/tags", 429, &[("x-ratelimit-remaining", "0"), ("x-ratelimit-reset", "1")], "");
    let p = with_github(Project::new(&s), &s);
    let host = s.base.trim_start_matches("https://");
    std::fs::write(p.home().join("auth.json"), json!({ "github-oauth": { host: "gho_s3cret" } }).to_string()).unwrap();
    p.manifest(&s, "");
    let out = p.expect(&["add", "github:acme/x"], 3);
    assert_eq!(s.requests()[0].headers.get("authorization").map(String::as_str), Some("Bearer gho_s3cret"));
    assert!(out.contains("HTTP 429: GitHub API rate limit reached, it resets at 1970-01-01T00:00:01Z\n"), "{out}");
    assert!(!out.contains("GITHUB_TOKEN") && !out.contains("gho_s3cret") && !out.contains("auth set"), "{out}");
}

#[test]
fn a_github_secondary_rate_limit_is_not_an_authentication_failure() {
    let named = r#"{"message":"You have exceeded a secondary rate limit. Please wait a few minutes before you try again."}"#;
    let abuse = r#"{"message":"You have triggered an abuse detection mechanism. Please wait a few minutes before you try again."}"#;
    // More than is read of an error body: its start still tells.
    let long = format!("{named}{}", " ".repeat(100 * 1024));
    let cases: [(u16, Headers, &str, &str); 7] = [
        (403, &[("x-ratelimit-remaining", "41"), ("retry-after", "120")], "", "retry in 2 min"),
        (429, &[("Retry-After", "3600")], "", "retry in 60 min"),
        (403, &[("x-ratelimit-remaining", "41")], named, "retry in a minute or later"),
        (403, &[("retry-after", "30")], named, "retry in 30s"),
        (403, &[("retry-after", "0")], "", "retry in a minute or later"),
        (403, &[], abuse, "retry in a minute or later"),
        (403, &[], &long, "retry in a minute or later"),
    ];
    for (status, headers, body, wait) in cases {
        for token in [None, Some("ghp_s3cret")] {
            let (out, _s) = add_refused(status, headers, body, token, 3);
            assert!(out.contains(&format!("HTTP {status}: GitHub API secondary rate limit reached; {wait}\n")), "{out}");
            assert!(!out.contains("auth.json") && !out.contains("GITHUB_TOKEN") && !out.contains("ghp_s3cret"), "{out}");
        }
    }
}

#[test]
fn a_github_429_is_retried_then_named_a_rate_limit() {
    let s = Server::start();
    s.respond("/repos/acme/x/tags", 429, &[("Retry-After", "0")], "");
    let p = with_github(Project::new(&s), &s);
    p.manifest(&s, "");
    let out = p.expect(&["add", "github:acme/x"], 3);
    assert!(out.contains("HTTP 429; retrying in 0s"), "{out}");
    assert!(out.contains("secondary rate limit reached; retry in a minute or later\n") && !out.contains("retry in 0s"), "{out}");
    assert_eq!(s.log().len(), 3, "{:?}", s.log());
}

#[test]
fn a_github_refusal_without_rate_limit_signals_stays_an_authentication_failure() {
    let quota_left: Headers = &[("x-ratelimit-remaining", "41"), ("x-ratelimit-reset", "1796700000")];
    let cases = [(401, &[][..], r#"{"message":"Bad credentials"}"#), (403, &[][..], ""), (403, quota_left, "Forbidden")];
    for (status, headers, body) in cases {
        for token in [None, Some("ghp_s3cret")] {
            let (out, s) = add_refused(status, headers, body, token, 2);
            let host = s.base.trim_start_matches("https://");
            // D78: the port is part of the host, and the token that was sent is named by its source.
            let said = match token {
                None => format!(
                    "or run `skillcask auth set {host} --username oauth2` (GitHub: GITHUB_TOKEN, also for the anonymous rate limit)\n"
                ),
                Some(_) => "; the refused token came from GITHUB_TOKEN\n  hint: replace it in GITHUB_TOKEN;".into(),
            };
            let lead = format!("/repos/acme/x/tags?%E2%80%A6: HTTP {status}; check auth.json / COMPOSER_AUTH for {host}");
            assert!(out.contains(&lead) && out.contains(&said), "{out}");
            assert!(!out.contains("rate limit reached") && !out.contains("ghp_s3cret"), "{out}");
        }
    }
}

#[test]
fn a_registry_rate_limit_is_not_called_github() {
    let s = Server::start();
    let p = Project::new(&s);
    p.manifest(&s, "");
    let named = r#"{"message":"You have exceeded a secondary rate limit."}"#;
    let cases: [(Headers, &str); 3] = [(&[("x-ratelimit-remaining", "0")], ""), (&[("retry-after", "120")], ""), (&[], named)];
    for (headers, body) in cases {
        s.respond("/packages.json", 403, headers, body);
        let out = p.expect(&["add", "acme/x"], 2);
        assert!(
            !out.contains("GitHub") && !out.contains("rate limit") && out.contains("packages.json: HTTP 403; check auth.json"),
            "{out}"
        );
    }
}

#[test]
fn ref_fallback_rejects_a_commit_newer_than_the_cutoff() {
    let s = Server::start();
    let (a, b) = ("a".repeat(40), "b".repeat(40));
    s.put("/repos/acme/r/commits/main", gh_commit(&a, 1).to_string());
    s.put("/repos/acme/r/commits", json!([gh_commit(&b, 2)]).to_string());
    s.put(&format!("/repos/acme/r/zipball/{b}"), zipball(&[("SKILL.md", &skill_md("r"))]));
    let p = with_github(Project::new(&s), &s);
    p.manifest(&s, "");
    let out = p.expect(&["add", "github:acme/r@main"], 1);
    assert!(out.contains("min-release-age"), "{out}");
    assert!(!p.exists("skills.lock"));
}

#[test]
fn github_404_names_the_token_when_none_is_set() {
    let s = Server::start();
    let mut p = with_github(Project::new(&s), &s);
    p.manifest(&s, "");
    let out = p.expect(&["add", "github:acme/private"], 1);
    assert!(out.contains("private repositories need GITHUB_TOKEN"), "{out}");
    p.env.push(("GITHUB_TOKEN".into(), "t".into()));
    let out = p.expect(&["add", "github:acme/private"], 1);
    assert!(out.contains("not found") && !out.contains("GITHUB_TOKEN"), "{out}");
}

fn hundred_tags(sha: &str) -> String {
    json!((0..100).map(|i| json!({ "name": format!("v1.0.{i}"), "commit": { "sha": sha } })).collect::<Vec<_>>()).to_string()
}

#[test]
fn tags_on_a_second_page_are_read() {
    let s = Server::start();
    let (old, top) = ("1".repeat(40), "2".repeat(40));
    s.respond("/repos/acme/p/tags?per_page=100&page=1", 200, &[], hundred_tags(&old));
    s.respond("/repos/acme/p/tags?per_page=100&page=2", 200, &[], json!([{ "name": "v2.0.0", "commit": { "sha": top } }]).to_string());
    s.put(&format!("/repos/acme/p/commits/{top}"), gh_commit(&top, 240).to_string());
    s.put(&format!("/repos/acme/p/zipball/{top}"), zipball(&[("SKILL.md", &skill_md("p"))]));
    let p = with_github(Project::new(&s), &s);
    p.manifest(&s, "");
    p.ok(&["add", "github:acme/p"]);
    assert!(p.read("skills.lock").contains("version = \"v2.0.0\""), "{}", p.read("skills.lock"));
}

#[test]
fn tags_beyond_the_page_limit_are_warned_about() {
    let s = Server::start();
    let sha = "1".repeat(40);
    s.put("/repos/acme/many/tags", hundred_tags(&sha));
    s.put(&format!("/repos/acme/many/commits/{sha}"), gh_commit(&sha, 240).to_string());
    s.put(&format!("/repos/acme/many/zipball/{sha}"), zipball(&[("SKILL.md", &skill_md("many"))]));
    let p = with_github(Project::new(&s), &s);
    p.manifest(&s, "");
    let out = p.ok(&["add", "github:acme/many"]);
    assert!(out.contains("warning") && out.contains("1000 tags"), "{out}");
}

#[test]
fn cross_host_redirect_drops_credentials() {
    let a = Server::start();
    let b = Server::start();
    b.simple("acme/one", "1.0.0", "one");
    for path in ["/packages.json", "/p2/acme/one.json"] {
        a.redirect(path, &b.url(path));
    }
    a.require_auth(Some("Bearer t0ken"));
    let mut p = Project::new(&a);
    trust(&mut p, &[&a, &b]);
    p.env.push(("COMPOSER_AUTH".into(), json!({ "bearer": { host(&a): "t0ken" } }).to_string()));
    p.manifest(&a, "\"acme/one\" = \"^1.0\"\n");
    p.ok(&["install"]);
    assert!(a.log().iter().all(|l| l.ends_with("auth=true")), "{:?}", a.log());
    assert!(!b.log().is_empty() && b.requests().iter().all(|r| !r.headers.contains_key("authorization")), "{:?}", b.log());
}

#[test]
fn redirect_to_plain_http_is_refused_before_connecting() {
    let s = Server::start();
    let plain = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    s.redirect("/packages.json", &format!("http://127.0.0.1:{}/packages.json", plain.local_addr().unwrap().port()));
    let p = Project::new(&s);
    p.manifest(&s, "\"acme/one\" = \"^1.0\"\n");
    let out = p.expect(&["install"], 3);
    assert!(out.contains("refusing non-HTTPS"), "{out}");
    plain.set_nonblocking(true).unwrap();
    assert_eq!(plain.accept().unwrap_err().kind(), std::io::ErrorKind::WouldBlock, "no plain HTTP connection");
}

#[test]
fn more_than_five_redirects_fail() {
    let s = Server::start();
    s.redirect("/packages.json", "/r1");
    for i in 1..=6 {
        s.redirect(&format!("/r{i}"), &format!("/r{}", i + 1));
    }
    let p = Project::new(&s);
    p.manifest(&s, "\"acme/one\" = \"^1.0\"\n");
    let out = p.expect(&["install"], 3);
    assert!(out.contains("more than 5 redirects"), "{out}");
    assert_eq!(s.log().len(), 6, "{:?}", s.log());
}

#[test]
fn composer_404_names_auth_set_once_when_no_token_is_set() {
    let s = Server::start();
    let p = Project::new(&s);
    p.manifest(&s, "");
    let host = s.base.trim_start_matches("https://").to_string();
    let out = p.expect(&["search", "x"], 1);
    assert!(out.contains(&format!("skillcask auth set {host}")), "{out}");
    // search used to prefix the repository name a second time
    assert!(!out.contains("repository fix: repository fix:"), "{out}");
    p.write("auth.json", &json!({ "bearer": { host: "t0ken" } }).to_string());
    // A missing or private repository is configuration (exit 1), as on GitHub and git (D65).
    let out = p.expect(&["add", "acme/one"], 1);
    assert!(out.contains("not found") && !out.contains("auth set"), "{out}");
}

#[test]
fn a_refused_composer_token_names_the_variable_or_the_file() {
    let s = Server::start();
    s.respond("/packages.json", 401, &[], "");
    let host = s.base.trim_start_matches("https://").to_string();
    let auth = json!({ "http-basic": { &host: { "username": "us3r", "password": "s3cret" } } }).to_string();
    let mut p = Project::new(&s);
    p.manifest(&s, "");
    p.write("auth.json", &auth);
    let out = p.expect(&["add", "acme/x"], 2);
    let lead = format!("packages.json: HTTP 401; check auth.json / COMPOSER_AUTH for {host}; the refused token came from ");
    let from = out.split(&lead).nth(1).and_then(|t| t.lines().next()).unwrap_or_else(|| panic!("{out}"));
    assert!(from.ends_with("auth.json") && std::path::Path::new(from).is_file(), "{out}");
    assert!(out.contains(&format!("hint: replace it in {from};")), "{out}");
    assert!(!out.contains("us3r") && !out.contains("s3cret"), "{out}");

    p.env.push(("COMPOSER_AUTH".into(), auth));
    let out = p.expect(&["add", "acme/x"], 2);
    assert!(out.contains(&format!("{lead}COMPOSER_AUTH\n  hint: replace it in COMPOSER_AUTH;")), "{out}");
    assert!(!out.contains("us3r") && !out.contains("s3cret"), "{out}");
}
