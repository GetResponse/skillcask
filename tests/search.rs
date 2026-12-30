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
    packages.insert("other/acme-kit".into(), v("other/acme-kit", json!({ "ai-agent-skill": "SKILL.md" }), "A kit."));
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

    // `acme` in the name after the vendor ranks before a match on the vendor alone.
    let names = found(&p, "acme");
    assert_eq!((names[0].as_str(), names[1].as_str()), ("other/acme-kit", "acme/inline-00"), "{names:?}");
}

/// `packages` of a repository's `packages.json`: name and description, one skill version each.
fn skills(packages: &[(&str, &str)]) -> serde_json::Value {
    let version = |name: &str, desc: &str| {
        json!({ "name": name, "version": "1.0.0", "type": "ai-agent-skill", "description": desc,
            "dist": { "type": "zip", "url": "/x.zip" } })
    };
    packages.iter().map(|(name, desc)| (name.to_string(), json!({ "1.0.0": version(name, desc) }))).collect()
}

/// A project with only these repositories, in this order: name and `packages.json` of each.
fn project_with(s: &Server, repositories: &[(&str, serde_json::Value)]) -> Project {
    let mut toml = String::from("[repositories]\n");
    for (name, root) in repositories {
        s.put(&format!("/{name}/packages.json"), root.to_string());
        toml += &format!("{name} = {{ type = \"composer\", url = \"{}\" }}\n", s.url(&format!("/{name}")));
    }
    let p = Project::new(s);
    p.write("skills.toml", &format!("{toml}[policy]\npackagist = false\n"));
    p
}

/// A project whose only repository, `r`, has `inline` packages and `names` whose metadata needs a request.
fn mixed_project(s: &Server, inline: &[(&str, &str)], names: &[String]) -> Project {
    for n in names {
        s.put(&format!("/r/p2/{n}.json"), json!({ "packages": { n: [skills(&[(n, "Beta notes.")])[n]["1.0.0"]] } }).to_string());
    }
    let root = json!({ "packages": skills(inline), "metadata-url": "/r/p2/%package%.json", "available-packages": names });
    project_with(s, &[("r", root)])
}

fn inline_project(s: &Server, packages: &[(&str, &str)]) -> Project {
    mixed_project(s, packages, &[])
}

/// `acme/x-00` to `acme/x-34`, more than the 30 whose metadata `search` asks for.
fn past_the_cap() -> Vec<String> {
    (0..35).map(|i| format!("acme/x-{i:02}")).collect()
}

/// The names `search` lists for `query`, in order.
fn found(p: &Project, query: &str) -> Vec<String> {
    let d = json_of(p, &["search", query, "--json"]);
    d["results"].as_array().unwrap().iter().map(|r| r["name"].as_str().unwrap().to_string()).collect()
}

#[test]
fn search_matches_every_word_in_the_name_or_the_description() {
    let s = Server::start();
    let p = inline_project(
        &s,
        &[
            ("acme/a-helper", "Reviews your code before a merge."),
            ("acme/b-helper", "Writes code."),
            ("acme/code", "Runs a REVIEW of what changed."),
            ("acme/x-code-review", "Looks at a diff."),
            ("review/code", "Looks at a diff."),
        ],
    );
    // Name after the vendor, full name, then the description, `acme/code` with one word in its name before one with none.
    let all = ["acme/x-code-review", "review/code", "acme/code", "acme/a-helper"];
    assert_eq!(found(&p, "code review"), all);
    assert_eq!(found(&p, "  Review\tCODE review "), all, "neither order, case nor a repeated word matters");
    assert_eq!(found(&p, " ").len(), 5, "no word leaves nothing out");
}

#[test]
fn search_matches_any_part_of_a_name_but_only_the_start_of_a_description_word() {
    let s = Server::start();
    let p =
        inline_project(&s, &[("acme/latest", "Shows a version."), ("acme/a", "The latest one."), ("acme/z-suite", "Testing made easy.")]);
    assert_eq!(found(&p, "test"), ["acme/latest", "acme/z-suite"]);
    assert_eq!(found(&p, "ersion"), [""; 0]);
}

#[test]
fn search_takes_a_separator_literally_in_a_name_but_not_in_a_description() {
    let s = Server::start();
    let p = inline_project(&s, &[("acme/a", "Reviews your code."), ("acme/code_review", ""), ("acme/x-code-review", "")]);
    assert_eq!(found(&p, "code-review"), ["acme/x-code-review"]);
    assert_eq!(found(&p, "your-code"), ["acme/a"]);
}

#[test]
fn search_ignores_the_case_of_a_name() {
    let s = Server::start();
    let p = inline_project(&s, &[("Acme/PHP-Tools", "Some tools."), ("acme/a", "Uses PHP.")]);
    assert_eq!(found(&p, "php"), ["Acme/PHP-Tools", "acme/a"]);
    assert_eq!(found(&p, "acme/php-tools"), ["Acme/PHP-Tools"]);
}

#[test]
fn search_matches_a_description_without_another_request_or_json_key() {
    let s = Server::start();
    let p = inline_project(&s, &[("acme/a", "Reviews code."), ("acme/b", "Writes code.")]);
    let before = s.log().len();
    assert_eq!(
        json_of(&p, &["search", "review", "--json"]),
        json!({ "results": [{ "name": "acme/a", "description": "Reviews code.", "source": "r", "installs": null, "skills": 1, "requires": {} }], "skills-sh": null })
    );
    assert_eq!(s.log()[before..], ["/r/packages.json auth=false"]);
}

/// `add` takes `acme/x` from `z`, the first repository that has it, so its description in `a` finds nothing.
#[test]
fn search_lists_a_package_of_two_repositories_as_the_first_has_it() {
    let s = Server::start();
    let p = project_with(
        &s,
        &[
            ("z", json!({ "packages": skills(&[("acme/x", "Formats tables."), ("acme/z", "Formats.")]) })),
            ("a", json!({ "packages": skills(&[("acme/a", "Reviews."), ("acme/x", "Reviews.")]) })),
        ],
    );
    assert_eq!(found(&p, "acme"), ["acme/x", "acme/z", "acme/a"]);
    assert_eq!(json_of(&p, &["search", "acme/x", "--json"])["results"][0]["source"], "z");
    assert_eq!(found(&p, "tables"), ["acme/x"]);
    assert_eq!(found(&p, "reviews"), ["acme/a"]);
}

/// The first repository has `acme/x` without a description to match: by name only, or not as a skill.
#[test]
fn search_does_not_match_a_description_when_an_earlier_repository_lists_the_name() {
    for first in [
        json!({ "packages": [], "metadata-url": "/z/p2/%package%.json", "available-packages": ["acme/x"] }),
        json!({ "packages": { "acme/x": { "1.0.0": { "version": "1.0.0", "type": "library" } } } }),
    ] {
        let s = Server::start();
        let p = project_with(&s, &[("z", first.clone()), ("a", json!({ "packages": skills(&[("acme/x", "Reviews.")]) }))]);
        assert_eq!(found(&p, "reviews"), [""; 0], "{first}");
    }
}

#[test]
fn search_matches_a_description_when_an_earlier_repository_that_lists_the_name_fails() {
    let s = Server::start();
    s.put("/z/p2/acme/reviews.json", "not json");
    let root =
        json!({ "packages": skills(&[("acme/x", "")]), "metadata-url": "/z/p2/%package%.json", "available-packages": ["acme/reviews"] });
    let p = project_with(&s, &[("z", root), ("a", json!({ "packages": skills(&[("acme/x", "Reviews.")]) }))]);
    let out = p.ok(&["search", "reviews"]);
    assert!(out.contains("warning: repository z") && out.contains("acme/x  Reviews.\n"), "{out}");
}

#[test]
fn search_lists_one_repository_after_another() {
    let s = Server::start();
    let p = project_with(
        &s,
        &[
            ("z", json!({ "packages": skills(&[("acme/x", "Reviews code.")]) })),
            ("a", json!({ "packages": skills(&[("acme/review", "")]) })),
        ],
    );
    assert_eq!(found(&p, "review"), ["acme/x", "acme/review"], "a name match of a later repository does not move up");
}

#[test]
fn search_reads_the_description_of_the_newest_skill_version_only() {
    let s = Server::start();
    let p = inline_project(&s, &[]);
    let v = |version: &str, kind: &str, desc: &str| json!({ "name": "acme/x", "version": version, "type": kind, "description": desc, "dist": { "type": "zip", "url": "/x.zip" } });
    let versions = json!({
        "1.9.0": v("1.9.0", "ai-agent-skill", "Old words."),
        "1.10.0": v("1.10.0", "ai-agent-skill", "Current words."),
        "2.0.0": v("2.0.0", "library", "Library words."),
    });
    s.put("/r/packages.json", json!({ "packages": { "acme/x": versions } }).to_string());
    assert_eq!(found(&p, "current"), ["acme/x"]);
    assert_eq!(found(&p, "old"), [""; 0]);
    assert_eq!(found(&p, "library"), [""; 0]);

    let versions =
        json!({ "1.0.0": v("1.0.0", "ai-agent-skill", "Old words."), "2.0.0": { "version": "2.0.0", "type": "ai-agent-skill" } });
    s.put("/r/packages.json", json!({ "packages": { "acme/x": versions } }).to_string());
    assert_eq!(found(&p, "old"), [""; 0], "no fallback when the newest has no description");
    assert_eq!(found(&p, "x"), ["acme/x"]);
}

#[test]
fn search_lists_an_exact_name_first_and_descriptions_by_words_in_the_name() {
    let s = Server::start();
    let p = inline_project(
        &s,
        &[
            ("acme/a", "PHP lint and fix."),
            ("acme/a-php", ""),
            ("acme/m-php", "Lint and fix."),
            ("acme/php", ""),
            ("acme/z-php-lint", "Can fix."),
            ("zeta/php", ""),
        ],
    );
    let ranked = ["acme/php", "zeta/php", "acme/a-php", "acme/m-php", "acme/z-php-lint", "acme/a"];
    assert_eq!(found(&p, "php"), ranked);
    assert_eq!(found(&p, " php PHP"), ranked, "one word");
    assert_eq!(found(&p, "zeta/php"), ["zeta/php"]);
    assert_eq!(found(&p, "php lint fix"), ["acme/z-php-lint", "acme/m-php", "acme/a"]);
}

/// The exact name is among the first 30 whatever its place in the alphabet.
#[test]
fn search_checks_an_exact_name_past_the_cap() {
    let s = Server::start();
    let p = mixed_project(&s, &[], &[past_the_cap(), vec!["zeta/x".into()]].concat());
    let names = found(&p, "x");
    assert_eq!((names.len(), names[0].as_str()), (30, "zeta/x"));
}

#[test]
fn search_does_not_show_a_denied_package_its_description_matches() {
    let s = Server::start();
    let p = inline_project(&s, &[("acme/one", "Reviews code."), ("acme/two", "Reviews code.")]);
    p.write("skills.toml", &p.read("skills.toml").replace("packagist = false", "packagist = false\ndeny-packages = [\"acme/one\"]"));
    assert_eq!(found(&p, "code"), ["acme/two"]);
}

/// The first 100 characters, all that a person's row holds, do not name Terraform. The line break takes two bytes.
const LATE: &str = "Short intro.\u{85}Still İ intro, with enough words to fill the whole of the row that a person sees in the list. Reviews Terraform plans. More.";

#[test]
fn search_shows_a_person_the_text_that_matched() {
    let s = Server::start();
    let p = inline_project(&s, &[("acme/a", "Terraform first. More."), ("acme/b", LATE)]);
    let out = p.ok(&["search", "terraform"]);
    assert!(out.contains("acme/a  Terraform first.\n") && out.contains("acme/b  …Reviews Terraform plans.\n"), "{out}");
}

#[test]
fn search_shows_the_first_sentence_when_the_name_has_every_word() {
    let s = Server::start();
    let p = inline_project(&s, &[("acme/terraform", "Short intro. Terraform later.")]);
    let out = p.ok(&["search", "terraform"]);
    assert!(out.contains("acme/terraform  Short intro.\n"), "{out}");
}

#[test]
fn search_gives_json_and_an_agent_the_whole_description() {
    let s = Server::start();
    let mut p = inline_project(&s, &[("acme/b", LATE)]);
    assert_eq!(
        json_of(&p, &["search", "plans", "--json"]),
        json!({ "results": [{ "name": "acme/b", "description": LATE.replace('\u{85}', "<U+0085>"), "source": "r", "installs": null, "skills": 1, "requires": {} }], "skills-sh": null })
    );
    p.env.push(("SKILLCASK_AGENT".into(), "1".into()));
    assert!(p.ok(&["search", "plans"]).contains(&format!("acme/b\t{}\n", LATE.replace('\u{85}', " "))));
}

const FEWER_WORDS: &str = "note: outside Packagist a package must match every word; try fewer words\n";

#[test]
fn search_suggests_fewer_words_when_several_find_nothing() {
    let s = Server::start();
    let mut p = inline_project(&s, &[("acme/a", "Reviews code.")]);
    let o = p.run(&["search", "review slides"]);
    assert_eq!(String::from_utf8_lossy(&o.stdout), "no skill packages match \"review slides\"\n");
    assert_eq!(String::from_utf8_lossy(&o.stderr), FEWER_WORDS);
    p.env.push(("SKILLCASK_AGENT".into(), "1".into()));
    assert!(p.ok(&["search", "review slides"]).contains(FEWER_WORDS), "an agent too");
}

#[test]
fn search_does_not_suggest_fewer_words_for_one_word() {
    let s = Server::start();
    let p = inline_project(&s, &[("acme/a", "Reviews code.")]);
    for one in ["slides", "slides SLIDES"] {
        assert_eq!(p.ok(&["search", one]), format!("no skill packages match {one:?}\n"));
    }
}

#[test]
fn search_does_not_suggest_fewer_words_with_json() {
    let s = Server::start();
    let p = inline_project(&s, &[("acme/a", "Reviews code.")]);
    assert_eq!(p.ok(&["search", "review slides", "--json"]), "{\"results\":[],\"skills-sh\":null}\n");
}

#[test]
fn search_does_not_suggest_fewer_words_when_skills_sh_finds_something() {
    let s = Server::start();
    let p = beta_project(&s);
    let out = p.ok(&["search", "beta slides", "--skills-sh"]);
    assert!(out.contains("github:owner/repo/beta") && !out.contains(FEWER_WORDS), "{out}");
}

/// The note is about repositories other than Packagist.
#[test]
fn search_does_not_suggest_fewer_words_without_a_repository_that_wants_every_word() {
    let s = Server::start();
    let p = Project::new(&s);
    p.write("skills.toml", "[policy]\npackagist = false\n");
    assert_eq!(p.ok(&["search", "review slides"]), "no skill packages match \"review slides\"\n");
}

#[test]
fn search_ranks_inline_and_fetched_matches_together() {
    let s = Server::start();
    let p = mixed_project(&s, &[("acme/a", "Uses php."), ("acme/zphp", "")], &["acme/bphp".into()]);
    assert_eq!(found(&p, "php"), ["acme/bphp", "acme/zphp", "acme/a"]);
}

#[test]
fn search_shows_the_newest_version_of_a_fetched_package() {
    let s = Server::start();
    let p = mixed_project(&s, &[], &["acme/x".into()]);
    let v = |version: &str, desc: &str, requires: serde_json::Value| {
        json!({ "name": "acme/x", "version": version, "type": "ai-agent-skill", "description": desc,
            "extra": { "ai-agent-skill": "SKILL.md", "ai-agent-skill-requires": requires } })
    };
    let versions = [v("1.9.0", "Old.", json!({ "acme/old": "^1.0" })), v("1.10.0", "Current.", json!({ "acme/a": "^2.0" }))];
    s.put("/r/p2/acme/x.json", json!({ "packages": { "acme/x": versions } }).to_string());
    let d = json_of(&p, &["search", "x", "--json"]);
    assert_eq!((&d["results"][0]["description"], &d["results"][0]["requires"]), (&json!("Current."), &json!({ "acme/a": "^2.0" })));
}

/// Without inline metadata a description costs a request, so only the name is matched.
#[test]
fn search_matches_separate_words_in_names_that_need_a_request() {
    let s = Server::start();
    let p = mixed_project(&s, &[], &["acme/beta-notes", "acme/notes-of-beta", "acme/other"].map(String::from));
    assert_eq!(found(&p, "notes beta"), ["acme/beta-notes", "acme/notes-of-beta"]);
    assert!(!s.log().iter().any(|l| l.contains("acme/other")), "{:?}", s.log());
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

#[test]
fn search_does_not_count_inline_matches_for_the_cap() {
    let s = Server::start();
    let p = mixed_project(&s, &[("acme/a-x", ""), ("acme/described", "About x.")], &past_the_cap());
    let out = p.ok(&["search", "x"]);
    assert!(out.contains("35 packages match; only the first 30 are checked; narrow the query"), "{out}");
    assert_eq!(out.matches("acme/x-").count(), 30, "{out}");
    assert!(out.contains("acme/a-x") && out.contains("acme/described"), "{out}");
}

#[test]
fn search_does_not_count_denied_packages_for_the_cap() {
    let s = Server::start();
    let names: Vec<String> = past_the_cap().into_iter().take(30).chain((0..5).map(|i| format!("denied/x-{i}"))).collect();
    let p = mixed_project(&s, &[], &names);
    p.write("skills.toml", &p.read("skills.toml").replace("packagist = false", "packagist = false\ndeny-packages = [\"denied/*\"]"));
    let out = p.ok(&["search", "x"]);
    assert_eq!(out.matches("acme/x-").count(), 30, "{out}");
    assert!(!out.contains("narrow the query"), "{out}");
}

#[test]
fn search_does_not_count_inline_packages_without_a_skill_for_the_cap() {
    let s = Server::start();
    let p = inline_project(&s, &[]);
    let mut packages = skills(&[("acme/skill-x", "")]);
    for n in past_the_cap() {
        packages[n] = json!({ "1.0.0": { "version": "1.0.0", "type": "library" } });
    }
    s.put("/r/packages.json", json!({ "packages": packages }).to_string());
    let out = p.ok(&["search", "x"]);
    assert!(out.contains("acme/skill-x") && !out.contains("acme/x-") && !out.contains("narrow the query"), "{out}");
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
    assert!(e.contains("/a.json: HTTP 429") && !e.contains("not asked"), "{e}");
    assert_eq!(s.log().len(), 1, "c is on the same server: {:?}", s.log());

    // The exit code stays that of the last failure.
    p.write("skills.toml", &manifest(&(repo("a", &s) + &repo("b", &other) + &repo("c", &s))));
    let e = ends(&p.expect(&["search", "x"], 3));
    assert!(e.contains("/a.json: HTTP 429") && !e.contains("not asked"), "{e}");
    p.write("skills.toml", &manifest(&(repo("a", &s) + &repo("b", &other))));
    assert!(ends(&p.expect(&["search", "x"], 2)).contains("/b.json: HTTP 403"));
}
