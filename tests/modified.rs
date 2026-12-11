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

/// `install` refuses an edited skill, so what `status`, `doctor` and `audit` say about one names `--force`.
#[test]
fn status_doctor_and_audit_name_force_for_a_modified_skill() {
    let s = Server::start();
    let mut p = two_packages(&s);
    p.write(ONE, "edited");
    let run = "`skillcask install --force=one` replaces it";
    let status = "hint: run skillcask install; a skill edited in place is replaced only with --force=<skill>";
    assert!(p.expect(&["status"], 1).contains(status));
    assert!(p.expect(&["status", "--json"], 1).contains(status));
    let out = p.expect(&["doctor"], 1);
    assert!(out.contains(&format!(".agents/skills/one: modified (acme/one); {run}")), "{out}");
    let out = p.expect(&["audit", "--json"], 1);
    assert!(out.contains(&format!("\"message\":\"modified after skillcask installed it; {run}\"")), "{out}");

    p.env.push(("SKILLCASK_AGENT".into(), "1".into()));
    let ask = "ask the user before `skillcask install --force=one` replaces it";
    assert!(p.expect(&["doctor"], 1).contains(&format!(".agents/skills/one: modified (acme/one); {ask}")));
    assert!(p.expect(&["status"], 1).contains("hint: run skillcask install; ask the user before adding --force=<skill>"));
    p.env.pop();

    // A skill that is only missing keeps the plain hint: `install` puts it back.
    p.ok(&["install", "--force=one"]);
    std::fs::remove_dir_all(p.path().join(".agents/skills/one")).unwrap();
    let out = p.expect(&["status"], 1);
    assert!(out.contains("hint: run skillcask install\n") || out.ends_with("hint: run skillcask install"), "{out}");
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

/// `install --force=one` refuses while `two` is edited as well, so each line's command names both, and
/// that command is the one that works.
#[test]
fn the_hint_names_every_modified_skill() {
    let s = Server::start();
    let p = two_packages(&s);
    p.write(ONE, "edited");
    p.write(".agents/skills/two/SKILL.md", "edited");
    let run = "`skillcask install --force=one,two` replaces it and 1 other modified skill";
    let out = p.expect(&["doctor"], 1);
    assert!(out.contains(&format!(".agents/skills/one: modified (acme/one); {run}")), "{out}");
    assert!(out.contains(&format!(".agents/skills/two: modified (acme/two); {run}")), "{out}");
    let out = p.expect(&["audit", "--json"], 1);
    assert_eq!(out.matches(&format!("\"message\":\"modified after skillcask installed it; {run}\"")).count(), 2, "{out}");

    p.expect(&["install", "--force=one"], 6);
    p.ok(&["install", "--force=one,two"]);
    assert_eq!(p.read(ONE), skill_md("one"));
    p.ok(&["doctor"]);
}

/// An agent gets the same command with every name, behind the request to ask first: in `doctor`, in `audit`
/// and in the warning for skills left in place.
#[test]
fn an_agent_is_told_to_ask_before_it_forces_several_skills() {
    let s = Server::start();
    let mut p = two_packages(&s);
    p.write(ONE, "edited");
    p.write(".agents/skills/two/SKILL.md", "edited");
    p.env.push(("SKILLCASK_AGENT".into(), "1".into()));
    let ask = "ask the user before `skillcask install --force=one,two` replaces it and 1 other modified skill";
    let out = p.expect(&["doctor"], 1);
    assert!(out.contains(&format!(".agents/skills/one: modified (acme/one); {ask}")), "{out}");
    assert!(out.contains(&format!(".agents/skills/two: modified (acme/two); {ask}")), "{out}");
    let out = p.expect(&["audit", "--json"], 1);
    assert_eq!(out.matches(&format!("\"message\":\"modified after skillcask installed it; {ask}\"")).count(), 2, "{out}");
    let out = p.ok(&["update"]);
    assert!(out.contains(&format!("kept .agents/skills/one: modified; {ask}")), "{out}");
    assert!(out.contains(&format!("kept .agents/skills/two: modified; {ask}")), "{out}");
}

/// `--force` never reaches a folder skillcask did not install on this machine, so the hint's command leaves
/// it out and does not count it, and its own line says what does work.
#[test]
fn the_hint_leaves_out_a_folder_skillcask_did_not_install_here() {
    let s = Server::start();
    let p = two_packages(&s);
    p.write(ONE, "edited");
    p.write(".agents/skills/two/SKILL.md", "edited");
    let record = p.read(".agents/skills/.skillcask-installed");
    assert!(record.contains("/.agents/skills/two/"), "{record}");
    p.write(".agents/skills/.skillcask-installed", &record.replace("/.agents/skills/two/\n", ""));
    let away = "move it away (or delete it), then run `skillcask install`";

    let out = p.expect(&["doctor"], 1);
    assert!(out.contains(".agents/skills/one: modified (acme/one); `skillcask install --force=one` replaces it\n"), "{out}");
    assert!(out.contains(&format!(".agents/skills/two: modified (acme/two); not installed by skillcask on this machine: {away}")), "{out}");
    let out = p.expect(&["audit", "--json"], 1);
    assert!(out.contains("\"message\":\"modified after skillcask installed it; `skillcask install --force=one` replaces it\""), "{out}");
    assert!(out.contains(&format!("differs from skills.lock and was not installed by skillcask on this machine; {away}")), "{out}");

    // What the lines say is what happens: the forced run stops at the other folder with exit 1, and once that
    // is moved away the command the first line names goes through.
    let out = p.expect(&["install", "--force=one,two"], 1);
    assert!(out.contains(".agents/skills/two exists and was not installed by skillcask on this machine"), "{out}");
    std::fs::remove_dir_all(p.path().join(".agents/skills/two")).unwrap();
    p.ok(&["install", "--force=one"]);
    p.ok(&["doctor"]);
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
    let out = p.global(&["doctor"], 1);
    assert!(out.contains("~/.agents/skills/one: modified (acme/one); `skillcask --global install --force=one` replaces it"), "{out}");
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

/// A version pinned only on a branch whose lock change the merge discarded (`-s ours`, the branch
/// deleted after) is still one the lock pinned, whatever `log.diffMerges` the user set.
#[test]
fn a_version_pinned_on_a_discarded_branch_is_out_of_date() {
    for diff_merges in [None, Some("dense-combined")] {
        let s = Server::start();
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
        g(&p, &["checkout", "-q", "-b", "side"]);
        p.ok(&["update"]);
        commit(&p, "1.1.0");
        g(&p, &["checkout", "-q", &main]);
        g(&p, &["merge", "-q", "-s", "ours", "side", "-m", "merge"]);
        g(&p, &["branch", "-q", "-D", "side"]);
        if let Some(v) = diff_merges {
            g(&p, &["config", "log.diffMerges", v]);
        }
        assert!(p.read(ONE).ends_with("v2") && p.read("skills.lock").contains("1.0.0"));
        p.ok(&["install", "--frozen"]);
        assert_eq!(p.read(ONE), skill_md("one"), "{diff_merges:?}");
    }
}

#[test]
fn in_a_shallow_clone_the_refusal_says_the_history_is_short() {
    let s = Server::start();
    let p = pulled_a_newer_lock(&s, true);
    let origin = tempfile::tempdir().unwrap();
    git(origin.path(), &["clone", "-q", "--bare", &p.path().to_string_lossy(), "o.git"]);
    std::fs::remove_dir_all(p.path().join(".git")).unwrap();
    git(p.path(), &["init", "-q"]);
    git(p.path(), &["fetch", "-q", "--depth", "1", &origin.path().join("o.git").to_string_lossy(), "HEAD"]);
    git(p.path(), &["reset", "-q", "--hard", "FETCH_HEAD"]);
    let out = p.expect(&["install"], 6);
    assert!(out.contains(".agents/skills/one (acme/one 1.1.0)"), "{out}");
    assert!(out.contains("\n  the git history of skills.lock could not be read in full (a shallow clone)"), "{out}");
}

/// The folder `remove` keeps is no longer skillcask's: the warning says so and what `--force` does.
#[test]
fn remove_says_an_edited_folder_it_keeps_is_no_longer_managed() {
    let s = Server::start();
    let p = two_packages(&s);
    p.write(ONE, "edited");
    let out = p.ok(&["remove", "acme/one"]);
    assert!(
        out.contains(
            "warning: kept .agents/skills/one: modified or not installed by skillcask\n  skillcask no longer manages it; --force=one would have deleted it"
        ),
        "{out}"
    );
    assert_eq!(p.read(ONE), "edited");
    // It is a hand-written skill now: linked, not ignored, no name `--force` knows.
    assert!(p.exists(".claude/skills/one") && !p.read(".gitignore").contains("/.agents/skills/one/"));
    assert!(p.ok(&["install", "--force=one"]).contains("--force=one: no installed skill has that name"));
}

/// A pulled lock without a package: its untouched folder holds a tree the lock pinned, so it goes
/// like any other, and a refusal for another skill does not list it.
#[test]
fn an_untouched_folder_that_left_the_lock_is_deleted() {
    let s = Server::start();
    let p = two_packages(&s);
    commit(&p, "both");
    let other = clone_of(&p, &s);
    other.ok(&["remove", "acme/two"]);
    p.write("skills.toml", &other.read("skills.toml"));
    p.write("skills.lock", &other.read("skills.lock"));
    commit(&p, "without two");
    p.write(ONE, "edited");
    let out = p.expect(&["install"], 6);
    assert!(out.contains("1 skill(s) modified") && !out.contains("skills/two"), "{out}");
    p.write(ONE, &skill_md("one"));
    let out = p.ok(&["install"]);
    assert!(!out.contains("kept") && out.contains("removed two"), "{out}");
    assert!(!p.exists(".agents/skills/two"));
}

/// An agent's log must show every edit `--force` overwrote, also of a skill the command does not change.
#[test]
fn force_names_each_modified_folder_it_replaces_or_deletes() {
    let s = Server::start();
    let p = two_packages(&s);
    p.write(ONE, "edited");
    p.write(".agents/skills/two/SKILL.md", "edited too");
    let out = p.ok(&["remove", "--force", "acme/one"]);
    assert!(out.contains("replaced modified .agents/skills/two\n") && out.contains("deleted modified .agents/skills/one\n"), "{out}");
    assert_eq!(p.read(".agents/skills/two/SKILL.md"), skill_md("two"));
    assert!(!p.exists(".agents/skills/one"));
}

/// git stops at the first version of the lock a partial clone does not hold; what it printed
/// before that is kept, and those are the versions this machine had checked out.
#[cfg(unix)]
#[test]
fn a_partial_clone_keeps_the_history_it_holds() {
    let s = Server::start();
    s.simple("acme/one", "1.0.0", "one");
    s.simple("acme/two", "1.0.0", "two");
    let p = Project::new(&s);
    p.manifest(&s, "\"acme/two\" = \"^1.0\"\n");
    p.ok(&["install"]);
    commit(&p, "two");
    p.manifest(&s, "\"acme/one\" = \"^1.0\"\n\"acme/two\" = \"^1.0\"\n");
    p.ok(&["install"]);
    commit(&p, "one 1.0.0");
    g(&p, &["tag", "before"]);
    release_one_1_1(&s);
    let other = clone_of(&p, &s);
    other.ok(&["update"]);
    p.write("skills.lock", &other.read("skills.lock"));
    commit(&p, "one 1.1.0");
    g(&p, &["tag", "now"]);
    // A blobless clone that checked out the last two commits: the first lock's blob is missing.
    let origin = tempfile::tempdir().unwrap();
    git(origin.path(), &["clone", "-q", "--bare", &p.path().to_string_lossy(), "o.git"]);
    git(&origin.path().join("o.git"), &["config", "uploadpack.allowFilter", "true"]);
    std::fs::remove_dir_all(p.path().join(".git")).unwrap();
    git(p.path(), &["init", "-q"]);
    git(p.path(), &["remote", "add", "origin", &format!("file://{}", origin.path().join("o.git").display())]);
    git(p.path(), &["fetch", "-q", "--filter=blob:none", "origin", "refs/tags/*:refs/tags/*"]);
    git(p.path(), &["reset", "-q", "--hard", "before"]);
    git(p.path(), &["reset", "-q", "--hard", "now"]);

    p.write(ONE, "edited");
    let out = p.expect(&["install"], 6);
    assert!(out.contains("\n  the git history of skills.lock could not be read in full (a partial clone?)"), "{out}");
    p.write(ONE, &skill_md("one"));
    let out = p.ok(&["install", "--frozen"]);
    assert!(out.contains("installed one (acme/one 1.1.0)"), "{out}");
}

const PENDING: &str = ".agents/skills/.skillcask-pending";

fn tree_of(lock: &str) -> String {
    lock.split("tree-sha256 = \"").nth(1).unwrap()[..64].to_string()
}

/// A command wrote the lock and died before the store followed. No history holds the old tree
/// (the lock was never committed), so its note is what tells the folder from an edit.
#[test]
fn the_trees_of_an_unfinished_command_are_out_of_date_not_edited() {
    let s = Server::start();
    s.simple("acme/one", "1.0.0", "one");
    let p = Project::new(&s);
    p.manifest(&s, "\"acme/one\" = \"^1.0\"\n");
    p.ok(&["install"]);
    assert!(!p.exists(PENDING));
    let old = tree_of(&p.read("skills.lock"));
    release_one_1_1(&s);
    let other = clone_of(&p, &s);
    other.ok(&["update"]);
    p.write("skills.lock", &other.read("skills.lock"));
    p.write(PENDING, &format!("not a hash\n{old}\n"));

    // An edit is still an edit.
    p.write(ONE, "edited");
    p.expect(&["install"], 6);
    assert_eq!(p.read(ONE), "edited");
    p.write(ONE, &skill_md("one"));
    let out = p.ok(&["install"]);
    assert!(out.contains("installed one (acme/one 1.1.0)"), "{out}");
    assert!(!p.exists(PENDING), "cleared once the store follows the lock");
}

/// The whole path, where a folder can be made immovable: `update` fails after it wrote the lock,
/// and running again installs instead of calling the untouched folder modified.
#[cfg(target_os = "macos")]
#[test]
fn an_update_that_fails_after_writing_the_lock_can_be_run_again() {
    let s = Server::start();
    s.simple("acme/one", "1.0.0", "one");
    let p = Project::new(&s);
    p.global_manifest(&s, "\"acme/one\" = \"^1.0\"\n");
    p.global(&["install"], 0);
    release_one_1_1(&s);
    let dir = p.home().join(".agents/skills/one");
    let flag = |f: &str| assert!(std::process::Command::new("chflags").arg(f).arg(&dir).status().unwrap().success());
    flag("uchg");
    let failed = p.run(&["--global", "update"]);
    flag("nouchg");
    assert_eq!(failed.status.code(), Some(5), "{}", String::from_utf8_lossy(&failed.stderr));
    assert!(p.home().join(PENDING).exists());
    let out = p.global(&["update"], 0);
    assert!(out.contains("installed one (acme/one 1.1.0)") && !out.contains("modified"), "{out}");
    assert!(!p.home().join(PENDING).exists());
}

#[test]
fn the_warning_for_a_skill_left_in_place_names_the_global_scope() {
    let s = Server::start();
    s.simple("acme/one", "1.0.0", "one");
    let p = Project::new(&s);
    p.global_manifest(&s, "\"acme/one\" = \"^1.0\"\n");
    p.global(&["install"], 0);
    std::fs::write(p.home().join(ONE), "edited").unwrap();
    let out = p.global(&["update"], 0);
    assert!(out.contains("warning: kept ~/.agents/skills/one: modified; `skillcask --global install --force=one` replaces it"), "{out}");
}
