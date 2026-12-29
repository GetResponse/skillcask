//! Tokens from git's credential helper (Keychain, Credential Manager, libsecret).
mod common;

use common::*;
use serde_json::json;

/// A git config in the test HOME whose helper answers `get` with `answer` and appends what it
/// is asked to store to `$HOME/stored`.
fn helper(p: &Project, answer: &str) {
    let script = format!("!f() {{ case \"$1\" in get) printf '{answer}';; store) cat >> \"$HOME/stored\";; esac; }}; f");
    std::fs::write(p.home().join(".gitconfig"), format!("[credential]\n\thelper = {script:?}\n")).unwrap();
}

#[test]
fn a_token_from_git_is_sent_unless_turned_off() {
    let s = Server::start();
    s.simple("acme/one", "1.0.0", "one");
    s.require_auth(Some("Bearer t0ken"));
    let mut p = Project::new(&s);
    p.manifest(&s, "\"acme/one\" = \"^1.0\"\n");
    helper(&p, "username=oauth2\\npassword=t0ken\\n");
    p.ok(&["install"]);

    std::fs::remove_dir_all(p.path().join(".agents/skills/one")).unwrap();
    p.env.push(("SKILLCASK_GIT_CREDENTIALS".into(), "0".into()));
    p.expect(&["install"], 2);
}

#[test]
fn auth_set_stores_a_piped_token_with_git() {
    let s = Server::start();
    let p = Project::new(&s);
    helper(&p, "");
    let o = p.run_input(&["auth", "set", "git.example.com"], "s3cret\n");
    assert!(o.status.success(), "{}", String::from_utf8_lossy(&o.stderr));
    let shown = format!("{}{}", String::from_utf8_lossy(&o.stdout), String::from_utf8_lossy(&o.stderr));
    assert!(shown.contains("stored a 6-character token for git.example.com"), "{shown}");
    assert!(!shown.contains("s3cret"), "the token itself is never shown: {shown}");
    let stored = std::fs::read_to_string(p.home().join("stored")).unwrap();
    assert!(stored.contains("host=git.example.com\n") && stored.contains("username=PRIVATE-TOKEN\npassword=s3cret\n"), "{stored}");
    assert!(!p.run_input(&["auth", "set", "git.example.com"], "a\nb\n").status.success(), "a newline would inject fields");
}

#[test]
fn a_token_from_auth_set_wins_over_the_users_own_git_login() {
    let s = Server::start();
    s.simple("acme/one", "1.0.0", "one");
    s.require_auth(Some("Bearer t0ken"));
    let p = Project::new(&s);
    p.manifest(&s, "\"acme/one\" = \"^1.0\"\n");
    // Like osxkeychain: a lookup without a username returns the first entry for the host, which
    // was git's own login, so the token stored by `auth set` was never sent.
    let script = "!f() { [ \"$1\" = get ] || return 0; case \"$(cat)\" in *username=oauth2*) printf 'username=oauth2\\npassword=t0ken\\n';; *username=*) ;; *) printf 'username=me\\npassword=git-login\\n';; esac; }; f";
    std::fs::write(p.home().join(".gitconfig"), format!("[credential]\n\thelper = {script:?}\n")).unwrap();
    p.ok(&["install"]);
}

/// A helper that keeps what `auth set` stores in the test HOME, one file per username with the token and its host, and answers
/// a lookup without a username with the user's own git login. Shell builtins only, for Git for Windows.
fn keychain(p: &Project) {
    let script = "!f() { u=; p=; h=; while IFS='=' read -r k v; do case \"$k\" in username) u=$v;; password) p=$v;; host) h=$v;; esac; done; \
                  f=\"$HOME/token-$u\"; t=; th=; if [ -f \"$f\" ]; then { read -r t; read -r th; } < \"$f\"; fi; \
                  case \"$1\" in store) printf '%s\\n%s\\n' \"$p\" \"$h\" > \"$f\";; erase) if [ \"$th\" = \"$h\" ]; then rm -f \"$f\"; fi;; \
                  get) if [ -z \"$u\" ]; then printf 'username=ghp_l0gin\\npassword=g1tpass\\n'; \
                  elif [ -n \"$t\" ] && [ \"$th\" = \"$h\" ]; then printf 'username=%s\\npassword=%s\\n' \"$u\" \"$t\"; fi;; esac; }; f";
    std::fs::write(p.home().join(".gitconfig"), format!("[credential]\n\thelper = {script:?}\n")).unwrap();
}

/// Runs `skillcask <cmd>` with `token` on stdin after checking that the output names exactly that command.
fn run_printed(p: &Project, out: &str, cmd: &str, token: &str) {
    assert!(out.contains(&format!("`skillcask {cmd}`")), "no `skillcask {cmd}` in {out}");
    let o = p.run_input(&cmd.split(' ').collect::<Vec<_>>(), token);
    assert!(o.status.success(), "{cmd}: {}", String::from_utf8_lossy(&o.stderr));
}

fn last_header(s: &Server, name: &str) -> Option<String> {
    s.requests().last().unwrap().headers.get(name).cloned()
}

fn host_of(s: &Server) -> String {
    s.base.trim_start_matches("https://").to_string()
}

/// Two servers' certificates in one CA file, so one command reaches both.
fn trust_both(p: &mut Project, a: &Server, b: &Server) {
    let ca = p.home().join("both.pem");
    std::fs::write(&ca, [a, b].map(|s| std::fs::read_to_string(&s.ca_file).unwrap()).concat()).unwrap();
    p.env.push(("SKILLCASK_CA_FILE".into(), ca.display().to_string()));
}

fn add_repository(p: &Project, name: &str, s: &Server) {
    let entry = format!("[repositories]\n{name} = {{ type = \"composer\", url = \"{}\" }}\n", s.url("/packages.json"));
    p.write("skills.toml", &p.read("skills.toml").replace("[repositories]\n", &entry));
}

fn hides_secrets(out: &str) {
    for secret in ["ghp_l0gin", "g1tpass", "0ld", "n3w"] {
        assert!(!out.contains(secret), "{out}");
    }
}

const OWN_LOGIN: &str =
    "; the refused login came from git's credential helper (your own git login, or a token stored under another username)\n";

#[test]
fn the_commands_named_for_a_refused_stored_token_work_as_printed() {
    let s = Server::start();
    s.respond("/packages.json", 401, &[], "");
    let port = s.base.rsplit(':').next().unwrap();
    // A DNS name with a port is also a URL with a scheme; an address is not.
    let cases = [
        ("localhost", "PRIVATE-TOKEN", "", "token", "private-token", "n3w"),
        ("127.0.0.1", "oauth2", " --username oauth2", "login", "authorization", "Bearer n3w"),
    ];
    for (name, user, flag, what, header, value) in cases {
        let p = Project::new(&s);
        p.manifest(&s, "");
        let host = format!("{name}:{port}");
        p.write("skills.toml", &p.read("skills.toml").replace(&host_of(&s), &host));
        keychain(&p);
        assert!(p.run_input(&["auth", "set", &host, "--username", user], "0ld").status.success());
        let out = p.expect(&["add", "acme/x"], 2);
        let said = format!(
            "packages.json: HTTP 401; check auth.json / COMPOSER_AUTH for {host}; the refused {what} came from git's credential helper (username {user}"
        );
        assert!(out.contains(&said), "{out}");
        hides_secrets(&out);

        run_printed(&p, &out, &format!("auth set {host}{flag}"), "n3w");
        hides_secrets(&p.expect(&["add", "acme/x"], 2));
        assert_eq!(last_header(&s, header).as_deref(), Some(value));

        run_printed(&p, &out, &format!("auth remove {host}{flag}"), "");
        let out = p.expect(&["add", "acme/x"], 2);
        assert!(out.contains(OWN_LOGIN), "the stored token is gone: {out}");
    }
}

#[test]
fn an_oauth2_login_can_be_git_s_own_and_is_left_alone_by_the_first_command() {
    let s = Server::start();
    s.respond("/packages.json", 401, &[], "");
    let host = host_of(&s);
    let p = Project::new(&s);
    p.manifest(&s, "");
    keychain(&p);
    std::fs::write(p.home().join("token-oauth2"), format!("0ld\n{host}\n")).unwrap();
    let out = p.expect(&["add", "acme/x"], 2);
    assert!(out.contains("(username oauth2: a stored token or git's own OAuth login)\n"), "{out}");
    assert!(out.contains(&format!("hint: `skillcask auth set {host}` stores a GitLab token that is sent instead; ")), "{out}");
    assert!(out.contains("deletes it, also when it is git's own login"), "{out}");
    hides_secrets(&out);
    run_printed(&p, &out, &format!("auth set {host}"), "n3w");
    p.expect(&["add", "acme/x"], 2);
    assert_eq!(last_header(&s, "private-token").as_deref(), Some("n3w"));
    assert_eq!(std::fs::read_to_string(p.home().join("token-oauth2")).unwrap(), format!("0ld\n{host}\n"));
}

#[test]
fn a_registry_with_a_username_and_password_is_pointed_to_auth_json() {
    let s = Server::start();
    s.simple("acme/one", "1.0.0", "one");
    s.require_auth(Some("Basic Ym9iOm4zdw==")); // bob:n3w
    let host = host_of(&s);
    let p = Project::new(&s);
    p.manifest(&s, "");
    keychain(&p);
    let basic = format!("; a registry that takes a username and password needs `http-basic` for {host} in auth.json\n");
    let out = p.expect(&["add", "acme/one"], 2);
    assert!(out.contains(OWN_LOGIN) && out.contains(&basic), "{out}");
    assert!(!out.contains("auth remove"), "it would not delete that login: {out}");
    hides_secrets(&out);
    // Following the other half stores a token this registry ignores; the next message still says what works.
    run_printed(&p, &out, &format!("auth set {host}"), "n3w");
    let out = p.expect(&["add", "acme/one"], 2);
    assert_eq!(last_header(&s, "private-token").as_deref(), Some("n3w"));
    assert!(out.contains("(username PRIVATE-TOKEN)\n") && out.contains(&basic), "{out}");
    hides_secrets(&out);
    // auth.json comes before the helper, so nothing stored there hides it.
    p.write("auth.json", &format!(r#"{{"http-basic":{{"{host}":{{"username":"bob","password":"n3w"}}}}}}"#));
    p.ok(&["add", "acme/one"]);
}

#[test]
fn a_404_to_gits_own_login_says_so() {
    let s = Server::start();
    let host = host_of(&s);
    let p = Project::new(&s);
    p.manifest(&s, "");
    keychain(&p);
    let out = p.expect(&["add", "acme/x"], 1);
    assert!(out.contains("packages.json not found (private GitLab repository? its API ignores the login"), "{out}");
    assert!(out.contains(&format!("sent instead of that login to every repository on {host})")), "{out}");
    hides_secrets(&out);
    run_printed(&p, &out, &format!("auth set {host}"), "n3w");
    let out = p.expect(&["add", "acme/x"], 1);
    assert!(out.contains("packages.json not found") && !out.contains("repository?"), "{out}");
}

#[test]
fn a_github_api_is_offered_a_token_it_reads() {
    let s = Server::start();
    s.respond("/repos/acme/x/tags", 401, &[], "");
    let mut p = Project::new(&s);
    p.env.push(("SKILLCASK_GITHUB_API".into(), s.base.clone()));
    p.manifest(&s, "");
    keychain(&p);
    let host = host_of(&s);
    // The default username sends GitLab's header; asked for first, that token would hide the next one.
    assert!(p.run_input(&["auth", "set", &host], "0ld").status.success());
    let out = p.expect(&["add", "github:acme/x"], 2);
    assert!(out.contains("(username PRIVATE-TOKEN)\n"), "{out}");
    run_printed(&p, &out, &format!("auth remove {host}"), "");
    let own = p.expect(&["add", "github:acme/x"], 2);
    assert!(own.contains(OWN_LOGIN), "{own}");
    for out in [out, own] {
        hides_secrets(&out);
        run_printed(&p, &out, &format!("auth set {host} --username oauth2"), "n3w");
        p.expect(&["add", "github:acme/x"], 2);
        assert_eq!(last_header(&s, "authorization").as_deref(), Some("Bearer n3w"));
    }
}

#[test]
fn a_git_endpoint_on_the_api_host_is_pointed_to_what_both_read() {
    let s = Server::start();
    s.require_auth(Some("nothing"));
    let mut p = Project::new(&s);
    p.env.push(("SKILLCASK_GITHUB_API".into(), format!("{}/api/v3", s.base)));
    p.manifest(&s, "");
    keychain(&p);
    let host = host_of(&s);
    let git = format!("git:{}/acme/x.git", s.base);
    assert!(p.run_input(&["auth", "set", &host, "--username", "oauth2"], "0ld").status.success());
    let out = p.expect(&["add", &git], 2);
    let said =
        format!("hint: `http-basic` for {host} in auth.json, with a token as its password, is sent first, to git and to the GitHub API\n");
    assert!(out.contains("info/refs") && out.contains(&said) && !out.contains("skillcask auth"), "{out}");
    hides_secrets(&out);
    p.write("auth.json", &format!(r#"{{"http-basic":{{"{host}":{{"username":"oauth2","password":"n3w"}}}}}}"#));
    for spec in [&git, "github:acme/x"] {
        p.expect(&["add", spec], 2);
        assert_eq!(last_header(&s, "authorization").as_deref(), Some("Basic b2F1dGgyOm4zdw=="), "oauth2:n3w to {spec}");
    }
}

#[test]
fn a_git_server_is_not_offered_a_second_bearer_token() {
    let s = Server::start();
    s.require_auth(Some("Basic b2F1dGgyOm4zdw==")); // oauth2:n3w, as D74 sends it
    let p = Project::new(&s);
    p.manifest(&s, "");
    keychain(&p);
    let host = host_of(&s);
    let git = format!("git:{}/acme/x.git", s.base);
    assert!(p.run_input(&["auth", "set", &host, "--username", "oauth2"], "0ld").status.success());
    let out = p.expect(&["add", &git], 2);
    assert!(!out.contains(&format!("auth set {host} --username")), "{out}");
    assert!(out.contains("deletes this one, also when it is git's own login"), "{out}");
    hides_secrets(&out);
    run_printed(&p, &out, &format!("auth set {host}"), "n3w");
    let next = p.expect(&["add", &git], 1);
    assert!(!next.contains("HTTP 401"), "the token is accepted: {next}");
    run_printed(&p, &out, &format!("auth remove {host} --username oauth2"), "");
    assert!(!p.home().join("token-oauth2").exists());
}

#[test]
fn auth_set_is_not_named_when_the_helper_is_off() {
    let s = Server::start();
    let host = host_of(&s);
    let mut p = Project::new(&s);
    p.env.push(("SKILLCASK_GIT_CREDENTIALS".into(), "0".into()));
    p.manifest(&s, "");
    let out = p.expect(&["add", "acme/x"], 1);
    let clue = format!("not found (private repository? add a token for {host} to auth.json / COMPOSER_AUTH)");
    assert!(out.contains(&clue) && !out.contains("auth set"), "{out}");
    s.respond("/packages.json", 401, &[], "");
    let out = p.expect(&["add", "acme/x"], 2);
    assert!(out.contains(&format!("check auth.json / COMPOSER_AUTH for {host}\n")) && !out.contains("auth set"), "{out}");
    p.env.push(("COMPOSER_AUTH".into(), format!(r#"{{"bearer":{{"{host}":"0ld"}}}}"#)));
    let out = p.expect(&["add", "acme/x"], 2);
    assert!(out.contains("came from COMPOSER_AUTH\n  hint: replace it in COMPOSER_AUTH\n"), "{out}");
    hides_secrets(&out);
}

#[test]
fn search_keeps_a_warnings_next_step_on_its_line() {
    let (ok, refused) = (Server::start(), Server::start());
    ok.simple("acme/one", "1.0.0", "one");
    refused.respond("/packages.json", 401, &[], "");
    let mut p = Project::new(&ok);
    trust_both(&mut p, &ok, &refused);
    p.manifest(&ok, "");
    add_repository(&p, "private", &refused);
    keychain(&p);
    let set = format!("`skillcask auth set {}`", host_of(&refused));
    let out = p.ok(&["search", "one"]);
    let warning = out.lines().find(|l| l.starts_with("warning: repository private: ")).unwrap_or_else(|| panic!("{out}"));
    assert!(warning.contains(&set) && !out.contains("  hint: "), "{out}");
    hides_secrets(&out);

    // Every repository fails: one `hint:` line, of the failure that becomes the error.
    ok.respond("/packages.json", 401, &[], "");
    let out = p.expect(&["search", "one"], 2);
    let hints: Vec<&str> = out.lines().filter(|l| l.starts_with("  hint: ")).collect();
    let error = out.lines().find(|l| l.starts_with("error: ")).unwrap();
    let (last, other) = if error.contains(&host_of(&ok)) { (&ok, &refused) } else { (&refused, &ok) };
    assert_eq!(hints.len(), 1, "{out}");
    assert!(hints[0].contains(&host_of(last)) && !hints[0].contains(&host_of(other)), "{out}");
    for s in [last, other] {
        assert_eq!(out.matches(&format!("`skillcask auth set {}`", host_of(s))).count(), 1, "{out}");
    }
}

#[test]
fn audit_advisories_keep_the_next_step_of_a_refused_source() {
    let s = Server::start();
    s.simple("acme/one", "1.0.0", "one");
    let mut p = Project::new(&s);
    p.manifest(&s, "\"acme/one\" = \"^1.0\"\n");
    p.ok(&["install"]);
    s.respond("/packages.json", 401, &[], "");
    keychain(&p);
    let set = format!("`skillcask auth set {}`", host_of(&s));
    let out = p.expect(&["audit", "--advisories"], 1);
    let warning = out.lines().find(|l| l.starts_with("warning: advisories could not be read: ")).unwrap_or_else(|| panic!("{out}"));
    assert!(warning.contains(&set) && !out.contains("  hint: "), "{out}");
    let doc = |p: &Project, flag: &str| -> serde_json::Value {
        let o = p.run(&["audit", "--advisories", flag]);
        serde_json::from_slice(&o.stdout).unwrap()
    };
    let failed = doc(&p, "--json")["advisories"]["failed"][0].as_str().unwrap().to_string();
    assert!(failed.contains(&set) && !failed.contains('\n'), "{failed}");
    hides_secrets(&failed);

    // SARIF is uploaded: the path of a global auth.json does not name the user's home.
    std::fs::write(p.home().join("auth.json"), format!(r#"{{"bearer":{{"{}":"0ld"}}}}"#, host_of(&s))).unwrap();
    p.env.push(("COMPOSER_HOME".into(), p.home().display().to_string()));
    let v = doc(&p, "--sarif");
    let text = v["runs"][0]["invocations"][0]["toolExecutionNotifications"][0]["message"]["text"].as_str().unwrap();
    let path = format!("~{}auth.json", std::path::MAIN_SEPARATOR);
    assert!(text.contains(&format!("came from {path}; replace it in {path}; ")), "{text}");
    assert!(!text.contains(&p.home().display().to_string()), "{text}");
    hides_secrets(text);
}

#[test]
fn adopting_all_pairs_only_the_first_error_with_a_hint_line() {
    let s = Server::start();
    s.require_auth(Some("nothing"));
    let mut p = Project::new(&s);
    p.env.push(("SKILLCASK_GITHUB_API".into(), s.base.clone()));
    keychain(&p);
    p.global_manifest(&s, "");
    let mut skills = Vec::new();
    for n in ["one", "two"] {
        let dir = p.home().join(".agents/skills").join(n);
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("SKILL.md"), skill_md(n)).unwrap();
        skills.push(format!(r#""{n}":{{"source":"acme/{n}","sourceType":"github","skillPath":"SKILL.md"}}"#));
    }
    std::fs::write(p.home().join(".agents/.skill-lock.json"), format!(r#"{{"version":3,"skills":{{{}}}}}"#, skills.join(","))).unwrap();
    let out = p.global(&["add", "--adopt", "--all"], 1);
    assert_eq!(out.lines().filter(|l| l.starts_with("  hint: ")).count(), 1, "{out}");
    assert_eq!(out.matches("stores a token that is sent instead").count(), 2, "{out}");
    hides_secrets(&out);
}

/// D76's refusal has its `hint:` line when it comes first, and not after a failure without a hint.
#[test]
fn adopting_all_keeps_a_modified_refusals_hint_from_an_earlier_error() {
    let s = Server::start();
    let release = |version: &str, digit: &str, x: &str| {
        let sha = digit.repeat(40);
        s.put("/repos/acme/b/tags", json!([{ "name": version, "commit": { "sha": sha } }]).to_string());
        let commit = json!({ "sha": sha, "commit": { "committer": { "date": ago(240) } } });
        s.put(&format!("/repos/acme/b/commits/{sha}"), commit.to_string());
        let files = [("skills/x/SKILL.md", x), ("skills/y/SKILL.md", &*skill_md("y"))];
        s.put(&format!("/repos/acme/b/zipball/{sha}"), zipball(&files));
    };
    release("v1.0.0", "1", &skill_md("x"));
    let mut p = Project::new(&s);
    p.env.push(("SKILLCASK_GITHUB_API".into(), s.base.clone()));
    p.global_manifest(&s, "");
    p.global(&["add", "github:acme/b/x"], 0);
    // Adopting `y` moves the entry to a version that changes `x`, which was edited in place.
    release("v1.1.0", "2", &(skill_md("x") + "new\n"));
    let store = p.home().join(".agents/skills");
    std::fs::write(store.join("x/SKILL.md"), skill_md("x") + "edited\n").unwrap();
    let copy = |n: &str| {
        std::fs::create_dir_all(store.join(n)).unwrap();
        std::fs::write(store.join(n).join("SKILL.md"), skill_md(n)).unwrap();
    };
    let recorded = |sources: serde_json::Value| {
        std::fs::write(p.home().join(".agents/.skill-lock.json"), json!({ "version": 3, "skills": sources }).to_string()).unwrap();
    };
    let hints = |out: &str| out.lines().filter(|l| l.starts_with("  hint: ")).count();
    let b = json!({ "source": "acme/b", "sourceType": "github" });

    copy("y");
    recorded(json!({ "y": b }));
    let alone = p.global(&["add", "--adopt", "--all"], 6);
    assert!(hints(&alone) == 1 && alone.contains("--force"), "{alone}");

    // `acme/a` is not found, an error without a hint, and is tried first.
    copy("z");
    recorded(json!({ "y": b, "z": { "source": "acme/a", "sourceType": "github" } }));
    p.env.push(("GITHUB_TOKEN".into(), "t".into()));
    let out = p.global(&["add", "--adopt", "--all"], 1);
    let (a, b) = (out.find("acme/a").unwrap(), out.find("modified").unwrap_or_else(|| panic!("{out}")));
    assert!(a < b && hints(&out) == 0 && out.contains("--force"), "{out}");
}

#[test]
fn auth_takes_a_dns_name_with_a_port() {
    let s = Server::start();
    let p = Project::new(&s);
    keychain(&p);
    let file = p.home().join("token-PRIVATE-TOKEN");
    let hosts = ["git.example.com:8443", "localhost:8443", "127.0.0.1:8443", "[::1]:8443"];
    for host in hosts {
        let o = p.run_input(&["auth", "set", host], "n3w");
        let out = String::from_utf8_lossy(&[o.stdout, o.stderr].concat()).into_owned();
        assert!(o.status.success() && out.contains(&format!("token for {host} with")), "{host}: {out}");
        assert_eq!(std::fs::read_to_string(&file).unwrap(), format!("n3w\n{host}\n"));
        p.ok(&["auth", "remove", host]);
        assert!(!file.exists(), "{host}");
    }
}

#[test]
fn a_refused_auth_argument_is_not_repeated() {
    let s = Server::start();
    let p = Project::new(&s);
    keychain(&p);
    for arg in [
        "h:s3cret",
        "https://u:s3cret@h",
        "https://u:s3cret",
        "us3r:s3cret@h",
        "ftp://us3r:s3cret@h",
        "me:pa@s3cret:x",
        "us3r:s3cret://y",
        "h/s3cret://y",
        "h#s3cret://",
        "h/cb?private_token=s3cret&u=https://y",
        "h s3cret",
        "h\ts3cret",
        "h\ns3cret",
        "h\u{1b}[31ms3cret",
        "h\\s3cret",
        "%s3cret",
        "h:za\u{17c}\u{f3}\u{142}\u{107}-s3cret",
        "h:99999",
        "git.example.com:",
        "",
    ] {
        for action in ["set", "remove"] {
            let o = p.run_input(&["auth", action, arg], "n3w");
            assert_eq!((o.status.code(), &*o.stdout), (Some(1), &b""[..]), "{action} {arg:?}");
            let fixed = "error: invalid host\n  hint: give a host, host:port or https:// URL, without a password\n";
            assert_eq!(String::from_utf8_lossy(&o.stderr), fixed, "{action} {arg:?}");
            assert!(!p.home().join("token-PRIVATE-TOKEN").exists());
        }
    }
}

/// An `http://` API is refused, and its host does not get the token over https.
#[test]
fn a_github_token_is_not_loaded_for_an_http_api() {
    let s = Server::start();
    s.require_auth(Some("nothing"));
    let mut p = Project::new(&s);
    p.env.push(("SKILLCASK_GITHUB_API".into(), format!("http://{}/api/v3", host_of(&s))));
    p.env.push(("GITHUB_TOKEN".into(), "0ld".into()));
    p.manifest(&s, "");
    let out = p.expect(&["add", &format!("git:{}/acme/x.git", s.base)], 2);
    assert_eq!(last_header(&s, "authorization"), None, "{out}");
    assert!(!out.contains("GITHUB_TOKEN"), "{out}");
}

/// GitHub Enterprise, one host for the API and git, where git takes HTTP Basic only.
#[test]
fn a_bearer_token_refused_by_git_on_the_api_host_is_pointed_to_http_basic() {
    let s = Server::start();
    s.require_auth(Some("Basic b2F1dGgyOm4zdw==")); // oauth2:n3w
    let host = host_of(&s);
    let bearer = |kind: &str| format!(r#""{kind}":{{"{host}":"n3w"}}"#);
    let basic = format!(r#""http-basic":{{"{host}":{{"username":"oauth2","password":"n3w"}}}}"#);
    let git = format!("git:{}/acme/x.git", s.base);
    let project = |var: Option<(&str, String)>| {
        let mut p = Project::new(&s);
        p.env.push(("SKILLCASK_GITHUB_API".into(), format!("{}/api/v3", s.base)));
        p.env.extend(var.map(|(k, v)| (k.to_string(), v)));
        p.manifest(&s, "");
        p
    };
    let refused = |p: &Project, from: &str, source: &str| {
        let out = p.expect(&["add", &git], 2);
        assert_eq!(last_header(&s, "authorization").as_deref(), Some("Bearer n3w"));
        assert!(out.contains(&format!("{from}\n  hint: `http-basic` for {host} in ")), "{out}");
        assert!(out.contains(&format!("{source}, with a token as its password, is sent first")) && !out.contains("replace it"), "{out}");
        hides_secrets(&out);
    };
    // The token was good all along: following the hint is accepted, with the refused entry still there.
    let accepted = |p: &Project| {
        let out = p.expect(&["add", &git], 1);
        assert!(!out.contains("HTTP 401"), "{out}");
        assert_eq!(last_header(&s, "authorization").as_deref(), Some("Basic b2F1dGgyOm4zdw=="));
    };
    for var in ["GITHUB_TOKEN", "GH_TOKEN"] {
        let p = project(Some((var, "n3w".into())));
        refused(&p, &format!("came from {var}"), "in auth.json");
        p.write("auth.json", &format!("{{{basic}}}"));
        accepted(&p);
    }
    for kind in ["bearer", "gitlab-oauth", "github-oauth"] {
        let p = project(None);
        p.write("auth.json", &format!("{{{}}}", bearer(kind)));
        refused(&p, "auth.json", "auth.json");
        p.write("auth.json", &format!("{{{},{basic}}}", bearer(kind)));
        accepted(&p);
        let mut p = project(Some(("COMPOSER_AUTH", format!("{{{}}}", bearer(kind)))));
        // COMPOSER_AUTH comes before auth.json, so `http-basic` there would not be sent.
        p.write("auth.json", &format!("{{{basic}}}"));
        refused(&p, "came from COMPOSER_AUTH", "in COMPOSER_AUTH");
        p.env.last_mut().unwrap().1 = format!("{{{},{basic}}}", bearer(kind));
        accepted(&p);
    }
}

#[test]
fn a_404_from_the_host_of_a_redirect_names_no_token() {
    let (a, b) = (Server::start(), Server::start());
    let mut p = Project::new(&a);
    trust_both(&mut p, &a, &b);
    p.manifest(&a, "");
    for own_login in [false, true] {
        if own_login {
            keychain(&p);
        }
        a.redirect("/packages.json", &b.url("/gone"));
        let out = p.expect(&["add", "acme/x"], 1);
        assert!(out.contains("packages.json not found\n"), "{out}");
        b.redirect("/back", &a.url("/gone"));
        for location in ["/gone".to_string(), b.url("/back")] {
            a.redirect("/packages.json", &location);
            let out = p.expect(&["add", "acme/x"], 1);
            assert!(out.contains(&format!("`skillcask auth set {}`", host_of(&a))), "{out}");
        }
    }

    p.env.push(("SKILLCASK_GITHUB_API".into(), a.base.clone()));
    p.env.push(("SKILLCASK_GIT_CREDENTIALS".into(), "0".into()));
    for (location, named) in [("/gone".to_string(), true), (b.url("/gone"), false)] {
        a.redirect("/repos/acme/x/tags", &location);
        let out = p.expect(&["add", "github:acme/x"], 1);
        assert!(out.contains("not found") && out.contains("GITHUB_TOKEN") == named, "{out}");
    }
}

/// GitLab's git takes a personal access token as HTTP Basic only (D74); other servers take Bearer.
#[test]
fn a_bearer_token_refused_by_a_git_server_may_need_http_basic() {
    let s = Server::start();
    s.require_auth(Some("Basic b2F1dGgyOm4zdw==")); // oauth2:n3w
    let host = host_of(&s);
    let git = format!("git:{}/acme/x.git", s.base);
    let basic = format!(r#""http-basic":{{"{host}":{{"username":"oauth2","password":"n3w"}}}}"#);
    let said =
        format!(", or, if this git server takes no Bearer token, add `http-basic` for {host} there with the token as its password; ");
    for kind in ["bearer", "gitlab-oauth", "github-oauth"] {
        let bearer = format!(r#""{kind}":{{"{host}":"n3w"}}"#);
        for variable in [false, true] {
            let mut p = Project::new(&s);
            p.manifest(&s, "");
            let set = |p: &mut Project, auth: String| {
                if variable { p.env = vec![("COMPOSER_AUTH".into(), auth)] } else { p.write("auth.json", &auth) }
            };
            set(&mut p, format!("{{{bearer}}}"));
            let out = p.expect(&["add", &git], 2);
            assert_eq!(last_header(&s, "authorization").as_deref(), Some("Bearer n3w"));
            let source = if variable { "COMPOSER_AUTH" } else { "auth.json" };
            assert!(out.contains("  hint: replace it in ") && out.contains(&format!("{source}{said}")), "{out}");
            hides_secrets(&out);
            // Followed with the Bearer entry still there.
            set(&mut p, format!("{{{bearer},{basic}}}"));
            let out = p.expect(&["add", &git], 1);
            assert!(!out.contains("HTTP 401"), "{out}");
            assert_eq!(last_header(&s, "authorization").as_deref(), Some("Basic b2F1dGgyOm4zdw=="));
        }
    }
}
