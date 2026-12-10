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
    let kept = "warning: kept .agents/skills/one: modified; `skillcask install --force=one` replaces it";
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

/// `--force` must delete nothing the refusal did not show: a modified folder that leaves the
/// lock in the same command is listed too.
#[test]
fn the_refusal_lists_what_force_would_delete() {
    let s = Server::start();
    let p = two_packages(&s);
    p.write(ONE, "edited");
    p.write(".agents/skills/two/SKILL.md", "edited too");
    p.manifest(&s, "\"acme/one\" = \"^1.0\"\n");
    let out = p.expect(&["install"], 6);
    assert!(
        out.contains("2 skill(s) modified")
            && out.contains("\n  .agents/skills/one (acme/one 1.0.0)")
            && out.contains("\n  .agents/skills/two (no longer in skills.lock)"),
        "{out}"
    );
    let out = p.ok(&["install", "--force=one"]);
    assert!(out.contains("warning: kept .agents/skills/two: modified or not installed by skillcask"), "{out}");
    assert_eq!(p.read(".agents/skills/two/SKILL.md"), "edited too");
}

#[test]
fn a_directory_named_like_a_file_manager_file_is_an_edit() {
    let s = Server::start();
    let p = two_packages(&s);
    p.write(".agents/skills/one/desktop.ini/notes.md", "mine");
    p.expect(&["install"], 6);
    assert_eq!(p.read(".agents/skills/one/desktop.ini/notes.md"), "mine");
}

#[cfg(unix)]
#[test]
fn a_symlink_inside_an_installed_skill_is_an_edit() {
    let s = Server::start();
    let p = two_packages(&s);
    std::os::unix::fs::symlink("SKILL.md", p.path().join(".agents/skills/one/link.md")).unwrap();
    let out = p.expect(&["install"], 6);
    assert!(out.contains(".agents/skills/one (acme/one 1.0.0)"), "{out}");
    p.ok(&["install", "--force"]);
    assert!(!p.exists(".agents/skills/one/link.md"));
}

#[test]
fn force_does_not_reach_a_folder_skillcask_did_not_install_here() {
    let s = Server::start();
    let p = two_packages(&s);
    std::fs::remove_file(p.path().join(".agents/skills/.skillcask-installed")).unwrap();
    p.write(ONE, "edited");
    let out = p.expect(&["install", "--force"], 1);
    assert!(out.contains("was not installed by skillcask on this machine"), "{out}");
    assert_eq!(p.read(ONE), "edited");
}

#[test]
fn add_refuses_for_the_skill_it_changes_and_other_conflicts_come_first() {
    let s = Server::start();
    let p = two_packages(&s);
    p.write(ONE, "edited");
    release_one_1_1(&s);
    let (manifest, lock) = (p.read("skills.toml"), p.read("skills.lock"));
    let out = p.expect(&["add", "acme/one@^1.1"], 6);
    assert!(out.contains(".agents/skills/one (acme/one 1.1.0)"), "{out}");
    assert_eq!((p.read("skills.toml"), p.read("skills.lock"), p.read(ONE)), (manifest, lock, "edited".to_string()));

    // With a foreign target entry in the way as well, that is the error, forced or not.
    s.simple("acme/three", "1.0.0", "three");
    p.write(".claude/skills/three/SKILL.md", "mine");
    for args in [&["add", "acme/one@^1.1", "acme/three"][..], &["add", "--force", "acme/one@^1.1", "acme/three"]] {
        let out = p.expect(args, 1);
        assert!(
            out.contains(".claude/skills/three exists and was not created by skillcask") && !out.contains("modified after"),
            "{args:?}: {out}"
        );
    }
    assert_eq!(p.read(ONE), "edited");

    let out = p.ok(&["add", "--force=one,typo", "acme/one@^1.1"]);
    assert!(out.contains("warning: --force=typo: no installed skill has that name"), "{out}");
    assert!(p.read(ONE).ends_with("v2"));
}

#[test]
fn an_agent_is_told_to_ask_before_it_forces_a_skill_left_in_place() {
    let s = Server::start();
    let mut p = two_packages(&s);
    p.write(ONE, "edited");
    p.env.push(("SKILLCASK_AGENT".into(), "1".into()));
    let out = p.ok(&["update"]);
    assert!(out.contains("kept .agents/skills/one: modified; ask the user before `skillcask install --force=one` replaces it"), "{out}");
}

#[test]
fn remove_deletes_a_folder_that_only_gained_file_manager_files() {
    let s = Server::start();
    let p = two_packages(&s);
    p.write(".agents/skills/two/.DS_Store", "x");
    let out = p.ok(&["remove", "acme/two"]);
    assert!(!out.contains("kept"), "{out}");
    assert!(!p.exists(".agents/skills/two"));
}

fn g(p: &Project, args: &[&str]) {
    let mut a = vec!["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"];
    a.extend_from_slice(args);
    git(p.path(), &a);
}

/// The history is every ref's: after switching to a branch whose lock never held the installed
/// version, that version is still one the lock pinned.
#[test]
fn a_version_pinned_on_another_branch_is_out_of_date() {
    let s = Server::start();
    // The same 1.0.0 archive as after the release: this test goes back to it.
    s.package(
        "acme/one",
        vec![Ver { version: "1.0.0", time: Some(ago(300)), zip: zipball(&[("SKILL.md", &skill_md("one"))]), extra: None }],
    );
    let p = Project::new(&s);
    p.manifest(&s, "\"acme/one\" = \"^1.0\"\n");
    p.ok(&["install"]);
    commit(&p, "1.0.0");
    let main = git(p.path(), &["branch", "--show-current"]).trim().to_string();
    release_one_1_1(&s);
    g(&p, &["checkout", "-q", "-b", "feature"]);
    p.ok(&["update"]);
    commit(&p, "1.1.0");
    g(&p, &["checkout", "-q", &main]);
    assert!(p.read(ONE).ends_with("v2") && p.read("skills.lock").contains("1.0.0"));
    p.ok(&["install", "--frozen"]);
    assert_eq!(p.read(ONE), skill_md("one"));
}

/// `*.lock -diff` in .gitattributes makes a plain `git log -p` print "Binary files differ".
#[test]
fn the_history_is_read_through_a_diff_attribute() {
    let s = Server::start();
    let p = pulled_a_newer_lock(&s, true);
    p.write(".gitattributes", "*.lock -diff\n");
    p.ok(&["install"]);
    assert!(p.read(ONE).ends_with("v2"));
}

/// A tree that entered the lock in one merge's resolution and left it in another's is in no
/// ordinary commit's diff.
#[test]
fn a_version_pinned_only_in_merges_is_out_of_date() {
    let s = Server::start();
    let p = two_packages(&s);
    commit(&p, "1.0.0");
    let main = git(p.path(), &["branch", "--show-current"]).trim().to_string();
    // Merges a side branch into `main` with `lock` as the resolution of skills.lock.
    let merge = |n: &str, lock: &str| {
        g(&p, &["checkout", "-q", "-b", &format!("side{n}")]);
        p.write(&format!("side{n}.txt"), n);
        g(&p, &["add", &format!("side{n}.txt")]);
        g(&p, &["commit", "-q", "-m", "side"]);
        g(&p, &["checkout", "-q", &main]);
        p.write(&format!("main{n}.txt"), n);
        g(&p, &["add", &format!("main{n}.txt")]);
        g(&p, &["commit", "-q", "-m", "main"]);
        g(&p, &["merge", "-q", "--no-ff", "--no-commit", &format!("side{n}")]);
        p.write("skills.lock", lock);
        g(&p, &["add", "-f", "skills.lock"]);
        g(&p, &["commit", "-q", "-m", "merge"]);
        g(&p, &["branch", "-q", "-D", &format!("side{n}")]);
    };
    release_one_1_1(&s);
    let other = clone_of(&p, &s);
    other.ok(&["update"]);
    merge("1", &other.read("skills.lock"));
    p.ok(&["install"]);
    assert!(p.read(ONE).ends_with("v2"));
    s.package(
        "acme/one",
        vec![
            Ver { version: "1.2.0", time: Some(ago(200)), zip: zipball(&[("SKILL.md", &(skill_md("one") + "v3"))]), extra: None },
            Ver { version: "1.1.0", time: Some(ago(240)), zip: zipball(&[("SKILL.md", &(skill_md("one") + "v2"))]), extra: None },
        ],
    );
    other.ok(&["update"]);
    merge("2", &other.read("skills.lock"));
    p.ok(&["install", "--frozen"]);
    assert!(p.read(ONE).ends_with("v3"));
}

#[test]
fn outside_a_repository_the_refusal_says_the_history_is_missing() {
    let s = Server::start();
    let p = pulled_a_newer_lock(&s, false);
    std::fs::remove_dir_all(p.path().join(".git")).unwrap();
    let out = p.expect(&["install"], 6);
    assert!(out.contains("the git history of skills.lock could not be read"), "{out}");
}
