//! D76: no command replaces a skill edited in place unless told to.
mod common;

use common::*;

const ONE: &str = ".agents/skills/one/SKILL.md";

fn two_packages(s: &Server) -> Project {
    s.simple("acme/one", "1.0.0", "one");
    s.simple("acme/two", "1.0.0", "two");
    let p = Project::new(s);
    p.manifest(s, "\"acme/one\" = \"^1.0\"\n\"acme/two\" = \"^1.0\"\n");
    p.ok(&["install"]);
    p
}

fn commit(p: &Project, msg: &str) {
    git(p.path(), &["add", "-f", "skills.toml", "skills.lock", ".gitignore"]);
    git(p.path(), &["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", "commit", "-q", "-m", msg]);
}

fn release_one_1_1(s: &Server) {
    s.package(
        "acme/one",
        vec![
            Ver { version: "1.1.0", time: Some(ago(240)), zip: zipball(&[("SKILL.md", &(skill_md("one") + "v2"))]), extra: None },
            Ver { version: "1.0.0", time: Some(ago(300)), zip: zipball(&[("SKILL.md", &skill_md("one"))]), extra: None },
        ],
    );
}

/// The lock another clone moved to 1.1.0, committed here with 1.0.0 still installed.
fn pulled_a_newer_lock(s: &Server, commit_first: bool) -> Project {
    let p = two_packages(s);
    if commit_first {
        commit(&p, "1.0.0");
    }
    release_one_1_1(s);
    let other = clone_of(&p, s);
    other.ok(&["update"]);
    p.write("skills.lock", &other.read("skills.lock"));
    if commit_first {
        commit(&p, "1.1.0");
    }
    p
}

#[test]
fn install_refuses_an_edited_skill_until_forced() {
    let s = Server::start();
    let mut p = two_packages(&s);
    p.write(ONE, "edited");
    let (manifest, lock) = (p.read("skills.toml"), p.read("skills.lock"));
    for args in [&["install"][..], &["install", "--frozen"], &["install", "--force=two"], &["install", "--force="]] {
        let out = p.expect(args, 6);
        assert!(
            out.contains(
                "error: 1 skill(s) modified after skillcask installed them; nothing was changed:\n  .agents/skills/one (acme/one 1.0.0)"
            ),
            "{args:?}: {out}"
        );
        assert!(out.contains("hint: copy what you want to keep, then run again with --force"), "{args:?}: {out}");
        assert_eq!(p.read(ONE), "edited", "{args:?}");
    }
    assert_eq!((p.read("skills.toml"), p.read("skills.lock")), (manifest, lock));

    p.env.push(("SKILLCASK_AGENT".into(), "1".into()));
    let out = p.expect(&["install"], 6);
    assert!(out.contains("hint: ask the user before running again with --force"), "{out}");
    p.env.pop();

    p.ok(&["install", "--force=two,one"]);
    assert_eq!(p.read(ONE), skill_md("one"));
    p.ok(&["status"]);
}

#[test]
fn a_skill_the_lock_pinned_before_is_out_of_date_not_edited() {
    let s = Server::start();
    let p = pulled_a_newer_lock(&s, true);
    let out = p.ok(&["install", "--frozen"]);
    assert!(out.contains("installed one (acme/one 1.1.0)"), "{out}");
    assert!(p.read(ONE).ends_with("v2"));

    // The same pull over an edit is refused: no version of the lock had that tree.
    let p = pulled_a_newer_lock(&s, true);
    p.write(ONE, "edited");
    let out = p.expect(&["install"], 6);
    assert!(out.contains(".agents/skills/one (acme/one 1.1.0)"), "{out}");
    assert_eq!(p.read(ONE), "edited");
}

/// Without the lock's history nothing tells an older version from an edit: refused, never lost.
#[test]
fn without_history_an_older_version_is_refused() {
    let s = Server::start();
    let p = pulled_a_newer_lock(&s, false);
    p.expect(&["install"], 6);
    assert_eq!(p.read(ONE), skill_md("one"));
    p.ok(&["install", "--force"]);
    assert!(p.read(ONE).ends_with("v2"));
}

/// Before D76 this was refused as "modified": the folder is 1.0.0, the lock entry before the
/// command 1.1.0, the one after it 1.2.0.
#[test]
fn update_replaces_a_version_from_the_history() {
    let s = Server::start();
    let p = pulled_a_newer_lock(&s, true);
    s.package(
        "acme/one",
        vec![
            Ver { version: "1.2.0", time: Some(ago(200)), zip: zipball(&[("SKILL.md", &(skill_md("one") + "v3"))]), extra: None },
            Ver { version: "1.1.0", time: Some(ago(240)), zip: zipball(&[("SKILL.md", &(skill_md("one") + "v2"))]), extra: None },
        ],
    );
    p.ok(&["update"]);
    assert!(p.read(ONE).ends_with("v3"));
}

#[test]
fn other_commands_leave_an_edited_skill_they_do_not_change() {
    let s = Server::start();
    s.simple("acme/three", "1.0.0", "three");
    let p = two_packages(&s);
    p.write(ONE, "edited");
    let kept = "warning: kept .agents/skills/one: modified; `skillcask install --force` replaces it";
    for args in [&["add", "acme/three"][..], &["update", "acme/two"], &["update"], &["remove", "acme/three"]] {
        let out = p.ok(args);
        assert!(out.contains(kept), "{args:?}: {out}");
        assert_eq!(p.read(ONE), "edited", "{args:?}");
    }
    assert!(p.exists(".claude/skills/one/SKILL.md"), "its links stay");
    assert!(p.expect(&["status"], 1).contains("modified"));

    // Named, the same commands put it back.
    p.ok(&["update", "--force=one", "acme/two"]);
    assert_eq!(p.read(ONE), skill_md("one"));
    p.ok(&["status"]);
}

#[test]
fn a_command_that_changes_the_edited_skill_refuses() {
    let s = Server::start();
    let p = two_packages(&s);
    p.write(ONE, "edited");
    release_one_1_1(&s);
    let lock = p.read("skills.lock");
    // Another package's update leaves it; its own does not.
    p.ok(&["update", "acme/two"]);
    let out = p.expect(&["update", "acme/one"], 6);
    assert!(out.contains(".agents/skills/one (acme/one 1.1.0)"), "{out}");
    assert_eq!((p.read(ONE), p.read("skills.lock")), ("edited".to_string(), lock));
    p.ok(&["update", "--force", "acme/one"]);
    assert!(p.read(ONE).ends_with("v2"));
}

#[test]
fn file_manager_files_are_not_an_edit() {
    let s = Server::start();
    let p = two_packages(&s);
    for f in [".DS_Store", "Thumbs.db", "desktop.ini"] {
        p.write(&format!(".agents/skills/one/{f}"), "x");
    }
    assert!(p.expect(&["status"], 1).contains("modified"), "the folder is still not the locked tree");
    p.ok(&["install"]);
    assert!(!p.exists(".agents/skills/one/.DS_Store"));
    p.ok(&["status"]);

    // Next to a real edit they change nothing, and a directory that holds only them is empty.
    p.write(".agents/skills/one/.DS_Store", "x");
    p.write(ONE, "edited");
    p.expect(&["install"], 6);
    p.write(ONE, &skill_md("one"));
    p.write(".agents/skills/one/notes/.DS_Store", "x");
    p.expect(&["install"], 6);
    assert!(p.exists(".agents/skills/one/notes/.DS_Store"));
}

#[test]
fn a_folder_that_cannot_be_hashed_is_modified_not_foreign() {
    let s = Server::start();
    let p = two_packages(&s);
    std::fs::create_dir(p.path().join(".agents/skills/one/empty")).unwrap();
    let out = p.expect(&["install"], 6);
    assert!(out.contains(".agents/skills/one (acme/one 1.0.0)") && !out.contains("not managed"), "{out}");
    p.ok(&["install", "--force=one"]);
    assert!(!p.exists(".agents/skills/one/empty"));
}

/// Exit 6 says that `--force` lets the command through, so any other conflict comes first.
#[test]
fn another_conflict_wins_over_the_modified_skill() {
    let s = Server::start();
    let p = two_packages(&s);
    p.write(ONE, "edited");
    std::fs::remove_file(p.path().join(".claude/skills/two"))
        .or_else(|_| std::fs::remove_dir_all(p.path().join(".claude/skills/two")))
        .unwrap();
    p.write(".claude/skills/two/SKILL.md", "mine");
    for args in [&["install"][..], &["install", "--force"]] {
        let out = p.expect(args, 1);
        assert!(
            out.contains(".claude/skills/two exists and was not created by skillcask") && !out.contains("modified after"),
            "{args:?}: {out}"
        );
    }
    assert_eq!(p.read(ONE), "edited", "nothing is replaced while the command fails");
}

#[test]
fn remove_keeps_an_edited_skill_unless_forced() {
    let s = Server::start();
    let p = two_packages(&s);
    p.write(ONE, "edited");
    p.write(".agents/skills/two/notes.md", "mine");
    let out = p.ok(&["remove", "--force=two", "acme/one", "acme/two"]);
    assert!(out.contains("warning: kept .agents/skills/one: modified or not installed by skillcask"), "{out}");
    assert_eq!(p.read(ONE), "edited");
    assert!(!p.exists(".agents/skills/two"));
}

#[test]
fn the_global_scope_has_no_history() {
    let s = Server::start();
    s.simple("acme/one", "1.0.0", "one");
    let p = Project::new(&s);
    p.global_manifest(&s, "\"acme/one\" = \"^1.0\"\n");
    p.global(&["install"], 0);
    let skill = p.home().join(ONE);
    std::fs::write(&skill, "edited").unwrap();
    let out = p.global(&["install"], 6);
    assert!(out.contains("~/.agents/skills/one (acme/one 1.0.0)"), "{out}");
    assert_eq!(std::fs::read_to_string(&skill).unwrap(), "edited");
    p.global(&["install", "--force"], 0);
    assert_eq!(std::fs::read_to_string(&skill).unwrap(), skill_md("one"));
}
