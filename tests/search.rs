//! `search` outside Packagist.
mod common;

use common::*;
use serde_json::json;

#[test]
fn search_lists_gitlab_skill_packages_and_survives_a_broken_repository() {
    let s = Server::start();
    // GitLab's Composer registry lists names only through `provider-includes`.
    s.put(
        "/gl/packages.json",
        json!({ "packages": [], "metadata-url": "/gl/p2/%package%.json", "provider-includes": { "p/%hash%.json": { "sha256": "abc" } } })
            .to_string(),
    );
    s.put(
        "/gl/p/abc.json",
        json!({ "providers": { "acme/beta-skill": { "sha256": "1" }, "acme/beta-lib": { "sha256": "2" } } }).to_string(),
    );
    let meta = |name: &str, kind: &str| {
        json!({ "packages": { name: [{ "name": name, "version": "1.0.0", "type": kind, "description": format!("{name} desc"),
            "dist": { "type": "zip", "url": "/x.zip" } }] } })
        .to_string()
    };
    s.put("/gl/p2/acme/beta-skill.json", meta("acme/beta-skill", "ai-agent-skill"));
    s.put("/gl/p2/acme/beta-lib.json", meta("acme/beta-lib", "library"));
    let p = Project::new(&s);
    p.write(
        "skills.toml",
        &format!(
            "[repositories]\nbroken = {{ type = \"composer\", url = \"{}\" }}\ngl = {{ type = \"composer\", url = \"{}\" }}\n[policy]\npackagist = false\n",
            s.url("/nope"),
            s.url("/gl")
        ),
    );
    let out = p.ok(&["search", "beta"]);
    assert!(out.contains("acme/beta-skill  acme/beta-skill desc"), "{out}");
    assert!(!out.contains("acme/beta-lib"), "{out}");
    assert!(out.contains("warning: repository broken:"), "{out}");

    p.write(
        "skills.toml",
        &format!("[repositories]\nbroken = {{ type = \"composer\", url = \"{}\" }}\n[policy]\npackagist = false\n", s.url("/nope")),
    );
    p.expect(&["search", "beta"], 1);
}

/// A project whose only registry has `acme/beta`, with skills.sh served by `s`.
fn beta_project(s: &Server) -> Project {
    s.put(
        "/gl/packages.json",
        json!({ "packages": [], "metadata-url": "/gl/p2/%package%.json", "available-packages": ["acme/beta"] }).to_string(),
    );
    s.put(
        "/gl/p2/acme/beta.json",
        json!({ "packages": { "acme/beta": [{ "name": "acme/beta", "version": "1.0.0", "type": "ai-agent-skill",
            "description": "beta desc", "dist": { "type": "zip", "url": "/x.zip" } }] } })
        .to_string(),
    );
    s.put(
        "/api/search",
        json!({ "query": "beta", "skills": [
            { "id": "owner/repo/beta", "source": "owner/repo", "skillId": "beta", "name": "beta", "installs": 42 },
            { "id": "x", "source": "not a repo", "skillId": "beta" },
        ] })
        .to_string(),
    );
    let mut p = Project::new(s);
    p.env.push(("SKILLCASK_SKILLS_SH".into(), s.base.clone()));
    p.write(
        "skills.toml",
        &format!("[repositories]\ngl = {{ type = \"composer\", url = \"{}\" }}\n[policy]\npackagist = false\n", s.url("/gl")),
    );
    p
}

fn asked(s: &Server) -> bool {
    s.log().iter().any(|l| l.starts_with("/api/search"))
}

fn json_of(p: &Project, args: &[&str]) -> serde_json::Value {
    let o = p.run(args);
    assert_eq!(o.status.code(), Some(0), "{}", String::from_utf8_lossy(&o.stderr));
    serde_json::from_slice(&o.stdout).unwrap()
}

#[test]
fn skills_sh_is_off_until_asked_for() {
    let s = Server::start();
    let p = beta_project(&s);
    let out = p.ok(&["search", "beta"]);
    assert!(out.contains("acme/beta  beta desc") && !out.contains("skills.sh"), "{out}");
    assert_eq!(
        json_of(&p, &["search", "beta", "--json"]),
        json!({ "results": [{ "name": "acme/beta", "description": "beta desc", "source": "gl", "installs": null, "skills": 1, "requires": {} }], "skills-sh": null })
    );
    assert!(!asked(&s));

    let out = p.ok(&["search", "beta", "--skills-sh"]);
    assert!(out.contains("acme/beta               beta desc"), "{out}");
    assert!(out.contains("github:owner/repo/beta  42 installs, from skills.sh"), "{out}");
    assert!(s.log().iter().any(|l| l.starts_with("/api/search?q=beta&limit=20")), "{:?}", s.log());
    assert!(!p.home().join(".config/skillcask/config.toml").exists());
    let d = json_of(&p, &["search", "beta", "--json", "--skills-sh"]);
    assert_eq!(
        d["results"][1],
        json!({ "name": "github:owner/repo/beta", "description": null, "source": "skills.sh", "installs": 42, "skills": null, "requires": {} })
    );
    assert_eq!((d["results"].as_array().unwrap().len(), &d["skills-sh"]), (2, &json!(null)));
    p.expect(&["search", "beta", "--skills-sh", "--no-skills-sh"], 1);
    p.expect(&["search", "beta", "--remember"], 1);
}

#[test]
fn remember_writes_config_toml_and_keeps_the_rest() {
    let s = Server::start();
    let p = beta_project(&s);
    let dir = p.home().join(".config/skillcask");
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(dir.join("config.toml"), "# mine\n[agents]\ntargets = [\"claude\"]\n").unwrap();
    let out = p.ok(&["search", "beta", "--skills-sh", "--remember"]);
    assert!(out.contains("github:owner/repo/beta") && out.contains("saved [search] skills-sh = true"), "{out}");
    let cfg = std::fs::read_to_string(dir.join("config.toml")).unwrap();
    assert_eq!(cfg, "# mine\n[agents]\ntargets = [\"claude\"]\n\n[search]\nskills-sh = true\n");
    assert_eq!(json_of(&p, &["search", "beta", "--json"])["results"][1]["source"], "skills.sh");
    assert_eq!(json_of(&p, &["search", "beta", "--json", "--no-skills-sh"])["skills-sh"], true);

    p.ok(&["search", "beta", "--no-skills-sh", "--remember"]);
    assert!(std::fs::read_to_string(dir.join("config.toml")).unwrap().contains("skills-sh = false"));
    assert_eq!(
        json_of(&p, &["search", "beta", "--json"]),
        json!({ "results": [{ "name": "acme/beta", "description": "beta desc", "source": "gl", "installs": null, "skills": 1, "requires": {} }], "skills-sh": false })
    );

    // No config dir yet: created.
    std::fs::remove_dir_all(&dir).unwrap();
    p.ok(&["search", "beta", "--no-skills-sh", "--remember"]);
    assert!(std::fs::read_to_string(dir.join("config.toml")).unwrap().contains("[search]\nskills-sh = false"));
}

#[test]
fn search_leaves_out_denied_packages_without_asking_for_them() {
    let s = Server::start();
    let p = beta_project(&s);
    p.write(
        "skills.toml",
        &p.read("skills.toml").replace("packagist = false", "packagist = false\ndeny-packages = [\"acme/beta\", \"owner/*\"]"),
    );
    let d = json_of(&p, &["search", "beta", "--json", "--skills-sh"]);
    assert_eq!(d["results"], json!([]), "{d}");
    assert!(!s.log().iter().any(|l| l.contains("acme/beta")), "{:?}", s.log());
}

#[test]
fn skills_sh_is_skipped_without_github_and_its_failure_only_warns() {
    let s = Server::start();
    let p = beta_project(&s);
    p.write(
        "skills.toml",
        &format!(
            "[repositories]\ngl = {{ type = \"composer\", url = \"{}\" }}\n[policy]\npackagist = false\nallow-sources = [\"gl\"]\n",
            s.url("/gl")
        ),
    );
    let out = p.ok(&["search", "beta", "--skills-sh"]);
    assert!(out.contains("acme/beta") && out.contains("skills.sh not searched"), "{out}");
    assert!(!asked(&s));

    p.write(
        "skills.toml",
        &format!("[repositories]\ngl = {{ type = \"composer\", url = \"{}\" }}\n[policy]\npackagist = false\n", s.url("/gl")),
    );
    s.put("/api/search", "<html>not json");
    let out = p.ok(&["search", "beta", "--skills-sh"]);
    assert!(out.contains("acme/beta  beta desc") && out.contains("warning: skills.sh:"), "{out}");
    let o = p.run(&["search", "beta", "--skills-sh", "--json"]);
    assert_eq!(serde_json::from_slice::<serde_json::Value>(&o.stdout).unwrap()["results"].as_array().unwrap().len(), 1);
}

#[test]
fn search_marks_collections_shortens_descriptions_and_ranks_by_short_name() {
    let s = Server::start();
    let v = |name: &str, extra: serde_json::Value, desc: &str| {
        json!({ "1.0.0": { "name": name, "version": "1.0.0", "type": "ai-agent-skill", "description": desc,
            "extra": extra, "dist": { "type": "zip", "url": "/x.zip" } } })
    };
    let long = format!("Use the PHP set. {}", "More words here. ".repeat(20));
    let mut packages = serde_json::Map::new();
    packages.insert(
        "acme/php".into(),
        v("acme/php", json!({ "ai-agent-skill": "SKILL.md", "ai-agent-skill-requires": { "acme/a": "^1.0", "acme/b": "^1.0" } }), &long),
    );
    packages.insert(
        "acme/tools".into(),
        v("acme/tools", json!({ "ai-agent-skill": ["a/SKILL.md", "b/SKILL.md", "c/SKILL.md"] }), "Three tools."),
    );
    packages.insert("acme/zzz".into(), v("acme/zzz", json!({ "ai-agent-skill": "SKILL.md" }), "Has acme only in the vendor."));
    // Inline metadata costs no request, so more than 30 matches are all listed.
    for i in 0..40 {
        let n = format!("acme/inline-{i:02}");
        packages.insert(n.clone(), v(&n, json!({ "ai-agent-skill": "SKILL.md" }), "x"));
    }
    s.put("/r/packages.json", json!({ "packages": packages }).to_string());
    let p = Project::new(&s);
    p.write(
        "skills.toml",
        &format!("[repositories]\nr = {{ type = \"composer\", url = \"{}\" }}\n[policy]\npackagist = false\n", s.url("/r")),
    );

    let out = p.ok(&["search", "php"]);
    assert!(out.contains("acme/php  [+2 packages] Use the PHP set."), "{out}");
    assert!(!out.contains("More words"), "a person sees the first sentence: {out}");
    let out = p.ok(&["search", "acme"]);
    assert!(out.contains("[3 skills] Three tools.") && out.contains("acme/inline-39"), "{out}");
    assert!(!out.contains("only the first"), "{out}");

    let mut agent = Project::new(&s);
    agent.write("skills.toml", &p.read("skills.toml"));
    agent.env.push(("SKILLCASK_AGENT".into(), "1".into()));
    assert!(agent.ok(&["search", "php"]).contains(&format!("acme/php\t[+2 packages] {long}")), "an agent gets the whole description");

    let d = json_of(&p, &["search", "php", "--json"]);
    assert_eq!(d["results"][0]["requires"], json!({ "acme/a": "^1.0", "acme/b": "^1.0" }));
    assert_eq!(d["results"][0]["skills"], 1);
    let d = json_of(&p, &["search", "tools", "--json"]);
    assert_eq!(d["results"][0]["skills"], 3);

    // `php` in the name after the vendor ranks before a match on the vendor alone.
    let d = json_of(&p, &["search", "a", "--json"]);
    let names: Vec<&str> = d["results"].as_array().unwrap().iter().map(|r| r["name"].as_str().unwrap()).collect();
    assert!(names.iter().position(|n| *n == "acme/php") < names.iter().position(|n| *n == "acme/zzz"), "{names:?}");
}

#[test]
fn search_caps_fetched_metadata_and_says_how_to_narrow() {
    let s = Server::start();
    let names: Vec<String> = (0..35).map(|i| format!("acme/x-{i:02}")).collect();
    s.put("/gl/packages.json", json!({ "packages": [], "metadata-url": "/gl/p2/%package%.json", "available-packages": names }).to_string());
    for n in &names {
        s.put(
            &format!("/gl/p2/{n}.json"),
            json!({ "packages": { n: [{ "name": n, "version": "1.0.0", "type": "ai-agent-skill", "dist": { "type": "zip", "url": "/x.zip" } }] } }).to_string(),
        );
    }
    let p = Project::new(&s);
    p.write(
        "skills.toml",
        &format!("[repositories]\ngl = {{ type = \"composer\", url = \"{}\" }}\n[policy]\npackagist = false\n", s.url("/gl")),
    );
    let out = p.ok(&["search", "x"]);
    assert!(out.contains("35 packages match; only the first 30 are checked; narrow the query"), "{out}");
}

/// Regression: a project without `skills.toml` searched only Packagist and GitHub, not the
/// registry of the global manifest that `init` would have copied (D58), and `add` of a name taken
/// from the registry's source path said only "not found".
#[test]
fn a_project_without_a_manifest_uses_the_global_repositories() {
    let s = Server::start();
    let p = beta_project(&s);
    std::fs::remove_file(p.path().join("skills.toml")).unwrap();
    let dir = p.home().join(".config/skillcask");
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(
        dir.join("skills.toml"),
        format!("[repositories]\ngl = {{ type = \"composer\", url = \"{}\" }}\npackagist = false\ngithub = false\n", s.url("/gl")),
    )
    .unwrap();

    let out = p.ok(&["search", "--no-skills-sh", "beta"]);
    assert!(out.contains("acme/beta  beta desc"), "{out}");

    let out = p.expect(&["add", "skills/beta"], 1);
    assert!(out.contains("package skills/beta not found in repositories gl"), "{out}");
    assert!(out.contains("did you mean acme/beta?"), "{out}");
    assert!(!p.exists("skills.toml"));
}

#[test]
fn add_without_a_manifest_writes_the_global_repositories() {
    let s = Server::start();
    s.simple("acme/one", "1.0.0", "one");
    let p = Project::new(&s);
    p.global_manifest(&s, "");
    p.ok(&["add", "acme/one"]);
    let text = p.read("skills.toml");
    assert!(text.contains(&format!("fix = {{ type = \"composer\", url = \"{}\" }}", s.url("/packages.json"))), "{text}");
    assert!(text.contains("\"acme/one\""), "{text}");
}

/// Regression: the hint went through `search`, which read the metadata of every name containing
/// the segment and stopped at 30, so on a larger registry it lost the suggestion and warned about a
/// query nobody typed.
#[test]
fn add_suggests_by_the_exact_last_segment_without_reading_every_match() {
    let s = Server::start();
    let mut names: Vec<String> = (0..36).map(|i| format!("acme/a-task-{i:02}")).collect();
    names.push("acme/task".into());
    s.put("/gl/packages.json", json!({ "packages": [], "metadata-url": "/gl/p2/%package%.json", "available-packages": names }).to_string());
    for n in &names {
        s.put(
            &format!("/gl/p2/{n}.json"),
            json!({ "packages": { n: [{ "name": n, "version": "1.0.0", "type": "ai-agent-skill", "dist": { "type": "zip", "url": "/x.zip" } }] } })
                .to_string(),
        );
    }
    let p = Project::new(&s);
    p.write("skills.toml", &format!("[repositories]\ngl = {{ type = \"composer\", url = \"{}\" }}\npackagist = false\n", s.url("/gl")));
    let out = p.expect(&["add", "tasks/task"], 1);
    assert!(out.contains("did you mean acme/task?") && !out.contains("narrow the query"), "{out}");
    assert!(!s.log().iter().any(|l| l.contains("a-task-")), "{:?}", s.log());
}

#[test]
fn when_every_repository_fails_the_error_names_a_request_that_was_sent() {
    let (s, other) = (Server::start(), Server::start());
    let mut p = Project::new(&s);
    trust(&mut p, &[&s, &other]);
    let repo =
        |name: &str, server: &Server| format!("{name} = {{ type = \"composer\", url = \"{}\" }}\n", server.url(&format!("/{name}.json")));
    let manifest = |repos: &str| format!("[repositories]\n{repos}\n[skills]\n\n[policy]\npackagist = false\n");
    s.respond("/a.json", 429, &[("Retry-After", "3600")], "");
    other.respond("/b.json", 403, &[], "");
    let ends = |out: &str| out.lines().find(|l| l.starts_with("error: ")).unwrap().to_string();

    p.write("skills.toml", &manifest(&(repo("a", &s) + &repo("c", &s))));
    let e = ends(&p.expect(&["search", "x"], 3));
    assert!(e.contains("/a.json: HTTP 429") && !e.contains("not asked again"), "{e}");
    assert_eq!(s.log().len(), 1, "c is on the same server: {:?}", s.log());

    // The exit code stays that of the last failure.
    p.write("skills.toml", &manifest(&(repo("a", &s) + &repo("b", &other) + &repo("c", &s))));
    let e = ends(&p.expect(&["search", "x"], 3));
    assert!(e.contains("/a.json: HTTP 429") && !e.contains("not asked again"), "{e}");
    p.write("skills.toml", &manifest(&(repo("a", &s) + &repo("b", &other))));
    assert!(ends(&p.expect(&["search", "x"], 2)).contains("/b.json: HTTP 403"));
}
