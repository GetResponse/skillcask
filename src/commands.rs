use std::cell::OnceCell;
use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::ops::Range;
use std::path::{Component, Path, PathBuf};

use jiff::{SignedDuration, Timestamp};
use serde_json::{Value, json};
use sha1::Sha1;
use sha2::{Digest, Sha256};

use crate::archive::{self, Limits};
use crate::bail;
use crate::deps;
use crate::error::{Context, Error, HASH, MANIFEST, MODIFIED, NETWORK, Result};
use crate::git;
use crate::github;
use crate::http::Http;
use crate::lock::{Dist, Lock, LockedSkill, Package};
use crate::manifest::{self, GitHub, Manifest, Repository, SkillReq};
use crate::project::{self, LinkState, STORE};
use crate::registry::{self, Candidate, Registry};
use crate::scope::Scope;
use crate::skill::{self, FileEntry};
use crate::ui;
use crate::version::{self, Constraint};

pub struct Ctx {
    pub s: Scope,
    pub verbose: bool,
    pub limits: Limits,
    /// stdin and stderr are terminals and CI is unset: conflicts may prompt for a rename.
    pub interactive: bool,
    /// The command installs nothing: dists unpack in the system temp dir, not in the store.
    pub read_only: bool,
    /// `add --adopt`: replace an unmanaged global skill of the same name (D38).
    pub adopt: bool,
    /// `--force` (D76): replace skills modified after skillcask installed them; the named ones,
    /// or all of them when the list is empty.
    pub force: Option<Vec<String>>,
    /// `install`: its job is to put back every locked skill, so a modified one stops it (D76).
    pub restore: bool,
    /// One per run: it holds the HTTP client and what the registries answered.
    registry: OnceCell<Registry>,
    /// Every `tree-sha256` skills.lock had in git or before an unfinished command, read once and
    /// only when a store dir differs; and how much of the history git could read.
    history: OnceCell<(BTreeSet<String>, project::HistoryRead)>,
    /// `--force` names were checked: `preflight` runs twice.
    force_checked: std::cell::Cell<bool>,
}

/// A downloaded, verified and unpacked dist, kept so `add`/`update` do not download twice.
struct Fetched {
    dir: tempfile::TempDir,
    entries: Vec<FileEntry>,
    links: Vec<archive::Link>,
    skipped: Vec<archive::Skipped>,
}

impl Fetched {
    fn skill_files(&self, package: &str, skill: &str, dir: &str) -> Result<Vec<FileEntry>> {
        let prefix = if dir.is_empty() { String::new() } else { format!("{}/", dir.trim_end_matches('/')) };
        if let Some(x) = self.skipped.iter().find(|x| x.path.starts_with(&prefix)) {
            bail!(crate::error::IO, "{package}: {}", x.why);
        }
        if let Some(l) = archive::bad_link_in(&self.links, dir) {
            bail!(
                crate::error::IO,
                "archive: {package}: skill {skill} contains a symlink {} that does not point to a file inside the skill",
                l.path
            );
        }
        Ok(archive::subtree(&self.entries, dir))
    }

    /// The skill's files as installed under `to`, and the renamed SKILL.md if it has one. The
    /// extracted dir is left alone: nested skills and skills sharing a dir read the same files.
    fn renamed_files(&self, mut files: Vec<FileEntry>, dir: &str, to: &str) -> Result<(Vec<FileEntry>, Option<String>)> {
        let Some(e) = files.iter_mut().find(|e| e.path == skill::SKILL_MD) else {
            return Ok((files, None));
        };
        let new = skill::rename_frontmatter(&std::fs::read_to_string(self.dir.path().join(dir).join(skill::SKILL_MD))?, to);
        *e = FileEntry::new(e.path.clone(), e.exec, new.as_bytes());
        Ok((files, Some(new)))
    }
}

impl Ctx {
    pub fn new(s: Scope, verbose: bool, limits: Limits, interactive: bool) -> Ctx {
        Ctx {
            s,
            verbose,
            limits,
            interactive,
            read_only: false,
            adopt: false,
            force: None,
            restore: false,
            registry: OnceCell::new(),
            history: OnceCell::new(),
            force_checked: std::cell::Cell::new(false),
        }
    }

    fn forced(&self, skill: &str) -> bool {
        self.force.as_ref().is_some_and(|names| names.is_empty() || names.iter().any(|n| n == skill))
    }

    /// The global lock is not in git and changes only through commands on this machine. In both
    /// scopes the trees of a command that wrote the lock and did not finish installing count too.
    fn history(&self) -> &BTreeSet<String> {
        let read = || {
            let (mut hashes, read) =
                if self.s.global { (BTreeSet::new(), project::HistoryRead::Full) } else { project::lock_history_hashes(&self.s) };
            hashes.extend(project::pending_trees(&self.s));
            (hashes, read)
        };
        &self.history.get_or_init(read).0
    }

    /// Writes skills.lock, first noting the trees it pinned until now (D76): the store follows only
    /// after this, and when the command dies in between (a failed move, a kill), the next one must
    /// still take those folders for out of date, not for edited. `materialize` clears the note.
    fn save_lock(&self, lock: &Lock, old: &Lock) -> Result<()> {
        let new: BTreeSet<&str> = lock.skills().map(|(_, sk)| sk.tree_sha256.as_str()).collect();
        let mut trees = project::pending_trees(&self.s);
        trees.extend(old.skills().map(|(_, sk)| &sk.tree_sha256).filter(|h| !new.contains(h.as_str())).cloned());
        project::write_pending_trees(&self.s, &trees)?;
        lock.save(&self.s.config)
    }

    fn registry(&self) -> Result<&Registry> {
        if let Some(r) = self.registry.get() {
            return Ok(r);
        }
        let h = Http::new(&self.s.config, self.verbose)?;
        Ok(self.registry.get_or_init(|| Registry::new(h)))
    }

    fn http(&self) -> Result<&Http> {
        Ok(self.registry()?.http())
    }

    fn manifest_or_default(&self) -> Result<Manifest> {
        if self.s.config.join(manifest::FILE).exists() {
            Manifest::load(&self.s.config, self.s.global)
        } else {
            manifest::layered(&manifest::start(self.s.global)?, self.s.global)
        }
    }

    /// A lock entry's archive, fetched only once `m` admits the entry and its dist URL: every
    /// download of a `Package.dist` goes through here, for `info` and `diff` as for `install`.
    fn fetch_locked(&self, m: &Manifest, p: &Package) -> Result<Fetched> {
        m.check_locked(p)?;
        Ok(self.fetch(&p.name, &p.dist, Some(&p.dist_sha256), None)?.1)
    }

    fn fetch(&self, name: &str, dist: &Dist, expected: Option<&str>, shasum: Option<&str>) -> Result<(String, Fetched)> {
        let (bytes, sha) = match dist.kind.as_str() {
            "zip" => {
                let bytes = self
                    .http()?
                    .get(&dist.url, self.limits.download)?
                    .ok_or_else(|| Error::new(NETWORK, format!("{name}: dist archive not found (404)")))?;
                let sha = hex::encode(Sha256::digest(&bytes));
                (bytes, sha)
            }
            git::KIND => {
                let c = git::checkout(self.http()?, &dist.url, dist.reference.as_deref().unwrap_or(""), &self.limits).ctx(name)?;
                (c.zip, c.sha256)
            }
            k => bail!(MANIFEST, "{name}: dist type {k:?} is not supported, only zip or git"),
        };
        if let Some(exp) = expected
            && exp != sha
        {
            bail!(HASH, "{name}: downloaded archive has sha256 {sha}, skills.lock expects {exp}");
        }
        if let Some(s) = shasum {
            let sha1 = hex::encode(Sha1::digest(&bytes));
            if !s.eq_ignore_ascii_case(&sha1) {
                bail!(HASH, "{name}: downloaded archive has sha1 {sha1}, the repository metadata says {s}");
            }
        }
        let dir = if self.read_only { tempfile::tempdir()? } else { project::temp_dir(&self.s)? };
        let x = archive::extract(&bytes, dir.path(), &self.limits).ctx(name)?;
        Ok((sha, Fetched { dir, entries: x.files, links: x.links, skipped: x.skipped }))
    }

    /// `locked`: the entry's lock entry before this command, if any.
    fn resolve(&self, m: &Manifest, req: &SkillReq, locked: Option<&Package>, prepared: &mut HashMap<String, Fetched>) -> Result<Package> {
        let (repo, c) = self.candidate(m, req, locked)?;
        let p = self.lock_candidate(m, req, &repo, &c, None, prepared)?;
        // The same dist as the lock's was scanned when it was locked.
        if locked.is_none_or(|l| l.dist_sha256 != p.dist_sha256) {
            scan_new(&prepared[&p.name], &p, Some(&m.policy))?;
        }
        Ok(p)
    }

    /// The version `update` locks for `req`: same repository, policy and cooldown.
    fn candidate(&self, m: &Manifest, req: &SkillReq, locked: Option<&Package>) -> Result<(Repository, Candidate)> {
        if req.github.is_some() {
            m.check_source(req)?;
            let repo = github::repository_of(req);
            let c = github::resolve(self.http()?, req, m.min_release_age(&repo), Timestamp::now())?;
            return Ok((repo, c));
        }
        let (repo, cands) = find(self.registry()?, m, req, locked)?;
        let c = registry::select(&cands, &req.name, &req.constraint, m.min_release_age(&repo), Timestamp::now())?;
        Ok((repo, c))
    }

    /// The newest version of `req`'s package matching `v`, without the cooldown: the user named it.
    fn candidate_at(&self, m: &Manifest, req: &SkillReq, locked: Option<&Package>, v: &str) -> Result<(Repository, Candidate)> {
        if req.github.is_some() {
            m.check_source(req)?;
            let mode = if Constraint::parse(v).is_ok() { GitHub::Tags } else { GitHub::Ref };
            let r = SkillReq { constraint: v.to_string(), github: Some(mode), ..req.clone() };
            return Ok((github::repository_of(req), github::resolve(self.http()?, &r, SignedDuration::ZERO, Timestamp::now())?));
        }
        let (repo, cands) = find(self.registry()?, m, req, locked)?;
        let c = registry::select(&cands, &req.name, v, SignedDuration::ZERO, Timestamp::now())?;
        Ok((repo, c))
    }

    /// Prints a unified diff from `old`'s skills, as installed (none for a package new to the
    /// lock), to `new`'s in `f`. `scan`: warn about invisible Unicode in the files that changed.
    fn show_diff(&self, m: &Manifest, old: Option<&Package>, new: &Package, f: &Fetched, scan: bool) -> Result<()> {
        let title = match old {
            Some(o) => format!("{} {} -> {}", new.name, o.version, new.version),
            None => format!("{} {} (new)", new.name, new.version),
        };
        println!("{}", ui::out(ui::Color::Cyan, skill::shown(&title)));
        let mut old_dist: Option<Fetched> = None;
        let mut before: BTreeMap<&str, Tree> = BTreeMap::new();
        for (old, sk) in old.iter().flat_map(|o| o.skills.iter().map(move |sk| (*o, sk))) {
            let tree = if installed_ok(&self.s, sk) {
                let dir = project::store_dir(&self.s, &sk.name);
                let mut files = skill::scan_dir(&dir)?;
                if !cfg!(unix) {
                    let modes = project::read_modes(&self.s);
                    for e in &mut files {
                        e.exec = modes.contains(&format!("{}/{}", sk.name, e.path));
                    }
                }
                read_tree(&dir, files, None)?
            } else {
                if old_dist.is_none() {
                    old_dist = Some(self.fetch_locked(m, old)?);
                }
                installed_tree(old_dist.as_ref().expect("fetched above"), old, sk)?
            };
            before.insert(&sk.name, tree);
        }
        let mut after: BTreeMap<&str, Tree> = BTreeMap::new();
        for sk in &new.skills {
            after.insert(&sk.name, installed_tree(f, new, sk)?);
        }
        let none = Tree::new();
        let mut warnings = Vec::new();
        for n in before.keys().chain(after.keys()).collect::<BTreeSet<_>>() {
            let (a, b) = (before.get(n).unwrap_or(&none), after.get(n).unwrap_or(&none));
            for path in a.keys().chain(b.keys()).collect::<BTreeSet<_>>() {
                let (x, y) = (a.get(path), b.get(path));
                if x == y {
                    continue;
                }
                let label = format!("{n}/{path}");
                print_file_diff(&label, x, y);
                if let Some((_, bytes)) = y.filter(|_| scan) {
                    warnings.extend(skill::invisible_warnings(&label, bytes));
                    warnings.extend(skill::risky_warnings(&label, bytes));
                }
            }
        }
        for w in warnings {
            ui::warn(format!("{}: {w}", new.name));
        }
        Ok(())
    }

    /// The locked version again, with the entry's current selection and rename, when it still
    /// satisfies the constraint and the source and GitHub mode are unchanged; else `None`.
    fn relock(
        &self,
        m: &Manifest,
        req: &SkillReq,
        p: Option<&Package>,
        prepared: &mut HashMap<String, Fetched>,
    ) -> Result<Option<Package>> {
        let Some(p) = p.filter(|p| !source_changed(m, req, p)) else { return Ok(None) };
        m.check_locked(p)?;
        let fits = || {
            let c = Constraint::parse(&req.constraint).ok();
            c.zip(version::Version::parse(&p.version)).is_some_and(|(c, v)| c.allows(&v))
        };
        let c = match req.github {
            Some(g) => {
                let same_ref = g == GitHub::Ref && p.constraint == req.constraint;
                // A lock without `ref` (0.1.2) kept the mode as long as the constraint is unchanged, as in `drift`.
                let same_mode = p.git_ref.map_or(p.constraint == req.constraint, |r| r == (g == GitHub::Ref));
                if !same_mode || !(same_ref || g == GitHub::Tags && fits()) {
                    return Ok(None);
                }
                locked_candidate(p)
            }
            None => {
                let Some(repo) = locked_repository(m, req, Some(p)).filter(|_| fits()) else { return Ok(None) };
                let found = self.registry()?.versions(repo, &req.name)?.and_then(|cs| cs.into_iter().find(|c| c.version == p.version));
                let Some(c) = found else { return Ok(None) };
                Candidate { dist: p.dist.clone(), time: p.released, dist_shasum: None, ..c }
            }
        };
        let repo = Repository { name: String::new(), url: p.repository.clone(), ..Default::default() };
        self.lock_candidate(m, req, &repo, &c, Some(&p.dist_sha256), prepared).map(Some)
    }

    fn lock_candidate(
        &self,
        m: &Manifest,
        req: &SkillReq,
        repo: &Repository,
        c: &Candidate,
        expected: Option<&str>,
        prepared: &mut HashMap<String, Fetched>,
    ) -> Result<Package> {
        m.check_dist(&c.name, &repo.url, &c.dist, &c.version)?;
        let (sha, f) = self.fetch(&c.name, &c.dist, expected, c.dist_shasum.as_deref())?;
        // GitHub repositories declare no skill paths; any SKILL.md counts.
        let discovered = c.skill_paths.is_empty();
        let paths = if discovered { github::discover(&f.entries) } else { c.skill_paths.clone() };
        let mut found: Vec<(String, String, String)> = Vec::new();
        for p in &paths {
            let p = p.trim_start_matches("./").trim_end_matches('/');
            let rel = Path::new(p);
            if p.is_empty() || p.contains('\\') || rel.components().any(|c| !matches!(c, Component::Normal(_))) {
                bail!(MANIFEST, "{}: invalid skill path {p:?} in extra.ai-agent-skill", c.name);
            }
            let (dir, md) = if p.ends_with(".md") {
                (p.rsplit_once('/').map_or("", |(d, _)| d).to_string(), p.to_string())
            } else {
                (p.to_string(), format!("{p}/{}", skill::SKILL_MD))
            };
            let text = std::fs::read_to_string(f.dir.path().join(&md)).map_err(|_| match f.skipped.iter().find(|x| x.path == md) {
                Some(x) => Error::new(crate::error::IO, format!("{}: {}", c.name, x.why)),
                None => Error::new(MANIFEST, format!("{} {}: {md} is missing from the package", c.name, c.version)),
            })?;
            let name = skill::frontmatter(&text).remove("name").filter(|n| skill::valid_name(n));
            // Repositories written for other tools often use a display name; their directory is the id.
            let name = if discovered {
                let base = dir.rsplit('/').next().filter(|d| !d.is_empty()).unwrap_or_else(|| c.name.rsplit('/').next().unwrap_or(""));
                match name.or_else(|| skill::valid_name(base).then(|| base.to_string())) {
                    Some(n) => n,
                    None => {
                        crate::ui::warn(format!("{}: skipping {md}: no valid skill name ([a-z0-9][a-z0-9-]*)", c.name));
                        continue;
                    }
                }
            } else {
                name.ok_or_else(|| {
                    Error::new(MANIFEST, format!("{} {}: {md} has no frontmatter name matching [a-z0-9][a-z0-9-]*", c.name, c.version))
                })?
            };
            found.push((name, dir, md));
        }
        if discovered {
            // D37: a repository that also ships a plugin copy names a skill twice; the shallower
            // directory wins, an equal depth still fails below.
            let depth = |d: &str| if d.is_empty() { 0 } else { d.matches('/').count() + 1 };
            found.sort_by_key(|(_, dir, _)| depth(dir));
            let mut kept: Vec<(String, String, String)> = Vec::new();
            for (name, dir, md) in found {
                match kept.iter().find(|(n, ..)| *n == name) {
                    Some((_, first, _)) if depth(first) < depth(&dir) => {
                        if req.skills.as_ref().is_none_or(|sel| sel.contains(&name)) {
                            let msg = format!("{}: skill {name:?} is in {first} and {dir}; using {first}", c.name);
                            // A plugin bundle repeating the repository's skills is the expected layout.
                            if dir.starts_with("plugins/") { crate::ui::note(msg) } else { crate::ui::warn(msg) }
                        }
                    }
                    _ => kept.push((name, dir, md)),
                }
            }
            found = kept;
        }
        for k in req.rename.keys() {
            if !found.iter().any(|(n, ..)| n == k) {
                let have: Vec<&str> = found.iter().map(|(n, ..)| n.as_str()).collect();
                bail!(MANIFEST, "{}: rename: no skill {k:?} in {} (it has: {})", req.name, c.version, have.join(", "));
            }
            if req.skills.as_ref().is_some_and(|sel| !sel.contains(k)) {
                bail!(MANIFEST, "{}: rename: skill {k:?} is not in skills = [...]", req.name);
            }
        }
        if let Some(sel) = &req.skills {
            for s in sel {
                if !found.iter().any(|(n, ..)| n == s) {
                    let have: Vec<&str> = found.iter().map(|(n, ..)| n.as_str()).collect();
                    bail!(MANIFEST, "{}: no skill {s:?} in {} (it has: {})", req.name, c.version, have.join(", "));
                }
            }
            found.retain(|(n, ..)| sel.contains(n));
        }
        if found.is_empty() {
            bail!(MANIFEST, "{} {}: no skills found", c.name, c.version);
        }
        let mut skills: Vec<LockedSkill> = Vec::new();
        let mut requires: BTreeMap<String, String> = BTreeMap::new();
        for (from, dir, md) in found {
            deps::collect(&mut requires, &skill_md_of(&f.dir.path().join(&dir)))
                .map_err(|e| Error::new(MANIFEST, format!("{} {}: {md}: {e}", c.name, c.version)))?;
            let to = req.rename.get(&from);
            let name = to.unwrap_or(&from).clone();
            if let Some(other) = skills.iter().find(|s| s.name == name) {
                bail!(MANIFEST, "{}: skill name {name:?} appears twice in the package ({} and {dir})", c.name, other.path);
            }
            let mut files = f.skill_files(&c.name, &from, &dir)?;
            if to.is_some() {
                files = f.renamed_files(files, &dir, &name)?.0;
            }
            let tree_sha256 = skill::tree_hash(&files);
            skills.push(LockedSkill { name, from: to.map(|_| from), path: dir, tree_sha256 });
        }
        skills.sort_by(|a, b| a.name.cmp(&b.name));
        prepared.insert(c.name.clone(), f);
        Ok(Package {
            name: c.name.clone(),
            constraint: req.constraint.clone(),
            git_ref: req.github.map(|g| g == GitHub::Ref),
            version: c.version.clone(),
            repository: repo.url.clone(),
            dist: c.dist.clone(),
            dist_sha256: sha,
            released: c.time,
            selected: req.skills.clone().map(|mut v| {
                v.sort();
                v
            }),
            requires,
            skills,
        })
    }

    /// Conflicts that would stop `materialize`, checked before `add` writes skills.toml and skills.lock.
    /// `old`: the lock as it was before this command.
    fn preflight(&self, m: &Manifest, lock: &Lock, old: &Lock) -> Result<()> {
        if let Some(names) = self.force.as_ref().filter(|_| !self.force_checked.replace(true)) {
            let managed = project::block_managed(&self.s)?;
            let known = |n: &String| managed.contains(n) || lock.skills().chain(old.skills()).any(|(_, sk)| sk.name == *n);
            for n in names.iter().filter(|n| !known(n)) {
                ui::warn(format!("--force={n}: no installed skill has that name"));
            }
        }
        for p in m.targets.iter().map(String::as_str).chain([STORE, ".gitignore"]) {
            project::no_symlink(&self.s, p)?;
        }
        // A committed lock must not bring in what the policy refuses.
        for p in &lock.packages {
            m.check_locked(p)?;
        }
        // Nor a version younger than a cooldown the project cannot change: a lock written under a
        // looser one would install unchanged (D7). Its `released` is the lock's word, as at resolution.
        if let Some((_, from)) =
            m.policy.effective.get("min-release-age").filter(|_| crate::policy::fixed(&m.policy.effective, "min-release-age"))
        {
            let now = Timestamp::now();
            for p in &lock.packages {
                let repo = m.repositories.iter().find(|r| r.url == p.repository).cloned();
                let repo = repo.unwrap_or_else(|| Repository { url: p.repository.clone(), ..Default::default() });
                let age = m.min_release_age(&repo);
                let Some(t) = p.released.filter(|t| now.checked_sub(age).is_ok_and(|cutoff| *t > cutoff)) else { continue };
                let eligible = t.checked_add(age).unwrap_or(Timestamp::MAX);
                // An exception or a project's longer value is not the enforced one: naming `from` there
                // would send the reader to the wrong key.
                let what = if age == m.policy.min_release_age {
                    format!("policy.min-release-age ({}, {from})", crate::manifest::Age(age))
                } else {
                    format!("the min-release-age of its repository ({})", crate::manifest::Age(age))
                };
                return Err(Error::new(
                    MANIFEST,
                    format!("{} {} was released {} and is newer than {what}", p.name, p.version, t.round(jiff::Unit::Second).unwrap_or(t)),
                )
                .hint(format!(
                    "it becomes eligible at {}; until then lock an older version",
                    eligible.round(jiff::Unit::Second).unwrap_or(eligible)
                )));
            }
        }
        let conflicts = self.conflicts(m, lock, old, &BTreeSet::new())?;
        if let Some(c) = conflicts.iter().find(|c| !c.modified) {
            let renames = m.skill(&c.package).map(|r| &r.rename);
            bail!(MANIFEST, "{}", hint(c, &self.taken_names(m, lock)?, renames));
        }
        // Hand-written and project skills have no package to rename; without this check they
        // would fail in the middle of `materialize`.
        let s = &self.s;
        let old_managed = project::block_managed(s)?;
        let locked = locked_names(lock)?;
        let locals = project::local_names(s, &m.local)?;
        let kept = self.kept(&self.unknown(lock, old, &old_managed));
        let hand = hand_written(s, lock, &old_managed.difference(&kept).cloned().collect(), &locals)?;
        for (at, source, n) in link_plan(m, &locked, &hand, &locals) {
            let removed = old_managed.contains(&n) && !kept.contains(&n) && !locked.contains_key(&n);
            if !(at == STORE && removed) && not_ours(s, m, &at, &n, &project::link_state(s, &at, source, &n), &old_managed) {
                bail!(MANIFEST, "{} exists and was not created by skillcask; move it away", s.show(&format!("{at}/{n}")));
            }
        }
        // Last, so exit 6 means that `--force` alone lets the command through (D76).
        let mut modified: Vec<String> = conflicts.iter().filter(|c| c.modified).map(|c| c.msg.clone()).collect();
        if modified.is_empty() {
            return Ok(());
        }
        // What `--force` would delete as well, so that it removes nothing this list did not show.
        let here = project::installed_here(s)?.unwrap_or_default();
        modified.extend(kept.intersection(&here).map(|n| format!("{} (no longer in skills.lock)", s.show(&format!("{STORE}/{n}")))));
        let mut hint = if ui::agent() {
            "ask the user before running again with --force: it replaces their edits with what skills.lock pins".to_string()
        } else {
            "copy what you want to keep, then run again with --force (--force=<skill>,… for some) to replace them with what skills.lock pins"
                .to_string()
        };
        let why = "so a version it pinned before cannot be told from an edit";
        match self.history.get().map(|h| h.1).filter(|_| !s.global) {
            Some(project::HistoryRead::None) => hint += &format!("\n  the git history of skills.lock could not be read, {why}"),
            Some(project::HistoryRead::Partial) => {
                hint += &format!("\n  the git history of skills.lock could not be read in full (a partial clone?), {why}")
            }
            Some(project::HistoryRead::Full) if project::shallow(s) => {
                hint += &format!(
                    "\n  the git history of skills.lock could not be read in full (a shallow clone), {why}; `git fetch --unshallow` \
                     fetches the rest"
                )
            }
            _ => {}
        }
        Err(Error::new(
            MODIFIED,
            format!(
                "{} skill(s) modified after skillcask installed them; nothing was changed:\n  {}",
                modified.len(),
                modified.join("\n  ")
            ),
        )
        .hint(hint))
    }

    /// Skills that cannot be installed under their name. In a clash between packages the one in
    /// `newcomers` is reported, so it is the one offered a rename.
    fn conflicts(&self, m: &Manifest, lock: &Lock, old: &Lock, newcomers: &BTreeSet<String>) -> Result<Vec<Conflict>> {
        let s = &self.s;
        let mut out = Vec::new();
        let conflict = |p: &Package, sk: &LockedSkill, msg: String| Conflict {
            package: p.name.clone(),
            upstream: sk.from.clone().unwrap_or_else(|| sk.name.clone()),
            msg,
            rename: true,
            modified: false,
        };
        let mut all: Vec<(&Package, &LockedSkill)> = lock.skills().collect();
        all.sort_by_key(|(p, _)| newcomers.contains(&p.name));
        let mut locked: BTreeMap<&str, (&Package, &LockedSkill)> = BTreeMap::new();
        for (p, sk) in all {
            match locked.get(sk.name.as_str()) {
                Some((first, _)) => {
                    out.push(conflict(p, sk, format!("skill {:?} is provided by both {} and {}", sk.name, first.name, p.name)))
                }
                None => {
                    locked.insert(&sk.name, (p, sk));
                }
            }
        }
        let locals = project::local_names(s, &m.local)?;
        for (n, (p, sk)) in &locked {
            if locals.contains(*n) {
                out.push(conflict(p, sk, format!("skill {n:?} is both a project skill in {} and provided by {}", m.local, p.name)));
            }
        }
        let old_managed = project::block_managed(s)?;
        for (p, sk, state) in self.stores(m, locked.values().copied(), lock, old)? {
            match state {
                Store::Conflict(msg, rename) => out.push(Conflict { rename, ..conflict(p, sk, msg) }),
                Store::Modified if !self.forced(&sk.name) && !self.leaves(p, sk, old) => {
                    let msg = format!("{} ({} {})", s.show(&format!("{STORE}/{}", sk.name)), p.name, p.version);
                    out.push(Conflict { rename: false, modified: true, ..conflict(p, sk, msg) })
                }
                Store::Fine | Store::Modified => {}
            }
        }
        for (n, (p, sk)) in &locked {
            for t in &m.targets {
                if not_ours(s, m, t, n, &project::link_state(s, t, STORE, n), &old_managed) {
                    out.push(conflict(
                        p,
                        sk,
                        format!("{} exists and was not created by skillcask; move it away", s.show(&format!("{t}/{n}"))),
                    ));
                }
            }
        }
        Ok(out)
    }

    /// What stands in the store where each of `skills` goes.
    fn stores<'a>(
        &self,
        m: &Manifest,
        skills: impl Iterator<Item = (&'a Package, &'a LockedSkill)>,
        lock: &Lock,
        old: &Lock,
    ) -> Result<Vec<(&'a Package, &'a LockedSkill, Store)>> {
        let s = &self.s;
        let stale = project::stale_local_links(s, &m.local, &project::local_names(s, &m.local)?)?;
        let owned = match project::installed_here(s)? {
            Some(names) => Owned::Names(names),
            None => Owned::Hashes(lock.skills().chain(old.skills()).map(|(_, sk)| sk.tree_sha256.clone()).collect()),
        };
        Ok(skills
            .filter(|(_, sk)| project::store_dir(s, &sk.name).symlink_metadata().is_ok() && !stale.contains(&sk.name))
            .map(|(p, sk)| (p, sk, store_state(s, p, sk, old, &owned, &|| self.history())))
            .collect())
    }

    /// Managed names no longer locked whose store dir is neither what the old lock installed nor a
    /// tree skills.lock held before (`history`, read only then): modified, or never installed by
    /// skillcask (the block is committed and shared).
    fn unknown(&self, lock: &Lock, old: &Lock, old_managed: &BTreeSet<String>) -> BTreeSet<String> {
        let s = &self.s;
        let pinned = |disk: &StoreDir| disk.is(&self.history().iter().map(String::as_str).collect::<Vec<_>>());
        old_managed
            .iter()
            .filter(|n| locked_skill(lock, n).is_none())
            .filter(|n| project::store_dir(s, n).symlink_metadata().is_ok_and(|m| !m.file_type().is_symlink()))
            .filter(|n| {
                let disk = StoreDir::read(s, n);
                !locked_skill(old, n).is_some_and(|(_, sk)| disk.is(&[&sk.tree_sha256])) && !pinned(&disk)
            })
            .cloned()
            .collect()
    }

    /// Of `unknown`, the dirs not deleted: all but those `--force` names that skillcask installed on
    /// this machine (D76).
    fn kept(&self, unknown: &BTreeSet<String>) -> BTreeSet<String> {
        let here = self.force.as_ref().and_then(|_| project::installed_here(&self.s).ok().flatten()).unwrap_or_default();
        unknown.iter().filter(|n| !(self.forced(n) && here.contains(*n))).cloned().collect()
    }

    /// D76: a modified skill whose lock entry this command does not change stays as it is; only
    /// `install` has to put it back.
    fn leaves(&self, p: &Package, sk: &LockedSkill, old: &Lock) -> bool {
        !self.restore && locked_skill(old, &sk.name).is_some_and(|(op, os)| op.version == p.version && os.tree_sha256 == sk.tree_sha256)
    }

    /// Modified skills this command leaves in place, and those `--force` replaces.
    fn left(&self, m: &Manifest, lock: &Lock, old: &Lock) -> Result<(BTreeSet<String>, BTreeSet<String>)> {
        let (mut left, mut replaced) = (BTreeSet::new(), BTreeSet::new());
        for (p, sk, state) in self.stores(m, lock.skills(), lock, old)? {
            match state {
                Store::Modified if self.forced(&sk.name) => replaced.insert(sk.name.clone()),
                Store::Modified if self.leaves(p, sk, old) => left.insert(sk.name.clone()),
                _ => false,
            };
        }
        Ok((left, replaced))
    }

    /// Names a rename must avoid: locked, project, in the store, or present in any target.
    fn taken_names(&self, m: &Manifest, lock: &Lock) -> Result<BTreeSet<String>> {
        let s = &self.s;
        let mut out: BTreeSet<String> = lock.skills().map(|(_, sk)| sk.name.clone()).collect();
        out.extend(project::local_names(s, &m.local)?);
        out.extend(project::store_names(s)?);
        for t in &m.targets {
            if let Ok(rd) = std::fs::read_dir(s.root.join(t)) {
                out.extend(rd.flatten().map(|e| e.file_name().to_string_lossy().into_owned()));
            }
        }
        Ok(out)
    }

    /// Installs `upstream` of `pkg` as `to`: rewrites its lock entry from the prepared download.
    fn rename_locked(&self, lock: &mut Lock, prepared: &HashMap<String, Fetched>, pkg: &str, upstream: &str, to: &str) -> Result<()> {
        let f = prepared.get(pkg).expect("newcomers are prepared");
        let p = lock.packages.iter_mut().find(|p| p.name == pkg).expect("conflicts name locked packages");
        let s = p.skills.iter_mut().find(|s| s.from.as_deref().unwrap_or(&s.name) == upstream).expect("conflicts name locked skills");
        let (files, _) = f.renamed_files(f.skill_files(pkg, upstream, &s.path)?, &s.path, to)?;
        s.tree_sha256 = skill::tree_hash(&files);
        s.from = Some(upstream.to_string());
        s.name = to.to_string();
        p.skills.sort_by(|a, b| a.name.cmp(&b.name));
        Ok(())
    }

    /// Offers a rename for each conflict of a newly resolved package; returns the manifest entries
    /// that changed. Without a terminal, does nothing: `preflight` then fails with the hint.
    fn settle_conflicts(
        &self,
        m: &Manifest,
        lock: &mut Lock,
        old: &Lock,
        prepared: &HashMap<String, Fetched>,
        newcomers: &BTreeSet<String>,
        shadows_too: bool,
    ) -> Result<Vec<SkillReq>> {
        if !self.interactive {
            return Ok(Vec::new());
        }
        let mut changed: BTreeMap<String, SkillReq> = BTreeMap::new();
        let mut rename = |lock: &mut Lock, pkg: &str, upstream: &str, to: String| -> Result<()> {
            self.rename_locked(lock, prepared, pkg, upstream, &to)?;
            let req = changed.entry(pkg.to_string()).or_insert_with(|| m.skill(pkg).cloned().expect("newcomers are in the manifest"));
            req.rename.insert(upstream.to_string(), to);
            Ok(())
        };
        // A dependency has no manifest entry to hold `rename`; `preflight` names the fix.
        let offer = |c: &Conflict| c.rename && newcomers.contains(&c.package) && m.skill(&c.package).is_some();
        // `preflight` fails on a conflict no rename here solves; answers given before it would be lost.
        if self.conflicts(m, lock, old, newcomers)?.iter().any(|c| !offer(c)) {
            return Ok(Vec::new());
        }
        let mut last: Option<(String, String)> = None;
        loop {
            let taken = self.taken_names(m, lock)?;
            let Some(c) = self.conflicts(m, lock, old, newcomers)?.into_iter().find(offer) else {
                break;
            };
            // A rename to an untaken name clears the conflict; if it did not, asking again would loop.
            if last.as_ref().is_some_and(|(p, u)| *p == c.package && *u == c.upstream) {
                break;
            }
            let Some(to) = ask(&question(&c.msg, &c.package), suggest(&c.package, &c.upstream, &taken).as_deref(), &taken)? else {
                break;
            };
            rename(lock, &c.package, &c.upstream, to)?;
            last = Some((c.package, c.upstream));
        }
        if shadows_too {
            let news: Vec<(String, LockedSkill)> = lock
                .skills()
                .filter(|(p, _)| newcomers.contains(&p.name) && m.skill(&p.name).is_some())
                .map(|(p, s)| (p.name.clone(), s.clone()))
                .collect();
            for (p, s) in news {
                let Some(w) = shadows(&self.s, m, [(&s.name, Some(s.tree_sha256.as_str()))]).into_iter().next() else { continue };
                let taken = self.taken_names(m, lock)?;
                let upstream = s.from.clone().unwrap_or(s.name.clone());
                let mut suggestion = suggest(&p, &upstream, &taken);
                while let Some(to) = ask(&question(&w, &p), suggestion.as_deref(), &taken)? {
                    if let Some(why) = shadows(&self.s, m, [(&to, None)]).into_iter().next() {
                        eprintln!("{why}");
                        suggestion = None;
                        continue;
                    }
                    rename(lock, &p, &upstream, to)?;
                    break;
                }
            }
        }
        Ok(changed.into_values().collect())
    }

    /// Makes disk match the lock: store, links, gitignore block, git index.
    fn materialize(&self, m: &Manifest, lock: &Lock, old: &Lock, mut prepared: HashMap<String, Fetched>) -> Result<()> {
        self.preflight(m, lock, old)?;
        let s = &self.s;
        project::clean_leftovers(s, &prepared.values().map(|f| f.dir.path()).collect::<Vec<_>>())?;
        let old_managed = project::block_managed(s)?;
        let old_block = project::read_block(s)?;
        let locked = locked_names(lock)?;
        let locals = project::local_names(s, &m.local)?;
        for n in project::stale_local_links(s, &m.local, &locals)? {
            project::unlink(s, STORE, &n)?;
        }
        let unknown = self.unknown(lock, old, &old_managed);
        let kept = self.kept(&unknown);
        let hand = hand_written(s, lock, &old_managed.difference(&kept).cloned().collect(), &locals)?;
        let (left, replaced) = self.left(m, lock, old)?;
        for n in &left {
            crate::ui::warn(format!("kept {}: modified; {}", s.show(&format!("{STORE}/{n}")), force_hint(s, n, &left)));
        }

        // `requires` is not covered by any hash; checked before anything is placed, it cannot make
        // a lock-only edit install a package skills.toml never asked for.
        for p in &lock.packages {
            // `as_locked`: read a skill left modified from the package, not from its edited dir.
            let mut declared = |as_locked: bool| -> Result<BTreeMap<String, String>> {
                let mut declared = BTreeMap::new();
                for sk in &p.skills {
                    let text = if installed_ok(s, sk) || (!as_locked && left.contains(&sk.name)) {
                        skill_md_of(&project::store_dir(s, &sk.name))
                    } else {
                        if !prepared.contains_key(&p.name) {
                            let f = self.fetch_locked(m, p)?;
                            prepared.insert(p.name.clone(), f);
                        }
                        skill_md_of(&prepared[&p.name].dir.path().join(&sk.path))
                    };
                    deps::collect(&mut declared, &text).map_err(|e| Error::new(MANIFEST, format!("{} {}: {e}", p.name, p.version)))?;
                }
                Ok(declared)
            };
            // An edited SKILL.md that still declares what the lock lists needs no download; any
            // other one says nothing about the lock, so the package's own is read.
            let has_left = p.skills.iter().any(|sk| left.contains(&sk.name));
            let declared = match declared(false) {
                Ok(d) if d == p.requires || !has_left => d,
                Err(e) if !has_left => return Err(e),
                _ => declared(true)?,
            };
            if declared != p.requires {
                bail!(
                    HASH,
                    "{} {}: skills.lock lists requires {:?}, but its SKILL.md files declare {:?}",
                    p.name,
                    p.version,
                    p.requires,
                    declared
                );
            }
        }
        let mut modes = project::read_modes(s);
        for p in &lock.packages {
            let need: Vec<&LockedSkill> = p.skills.iter().filter(|sk| !installed_ok(s, sk) && !left.contains(&sk.name)).collect();
            if need.is_empty() {
                continue;
            }
            let f = match prepared.remove(&p.name) {
                Some(f) => f,
                None => self.fetch_locked(m, p)?,
            };
            for sk in need {
                let mut files = f.skill_files(&p.name, sk.from.as_ref().unwrap_or(&sk.name), &sk.path)?;
                let mut skill_md = None;
                if sk.from.is_some() {
                    (files, skill_md) = f.renamed_files(files, &sk.path, &sk.name)?;
                }
                let got = skill::tree_hash(&files);
                if got != sk.tree_sha256 {
                    bail!(
                        HASH,
                        "{} {}: skill {} has tree-sha256 {got}, skills.lock expects {}",
                        p.name,
                        p.version,
                        sk.name,
                        sk.tree_sha256
                    );
                }
                project::place(s, &sk.name, &f.dir.path().join(&sk.path))?;
                if let Some(md) = skill_md {
                    // Truncates in place, so the copied mode stays.
                    let shown = s.show(&format!("{STORE}/{}/{}", sk.name, skill::SKILL_MD));
                    std::fs::write(project::store_dir(s, &sk.name).join(skill::SKILL_MD), md).ctx(shown)?;
                }
                set_modes(&mut modes, &sk.name, &files);
                // D76: an agent's log shows each edit `--force` overwrote.
                if replaced.contains(&sk.name) {
                    crate::ui::done("replaced", format!("modified {}", s.show(&format!("{STORE}/{}", sk.name))));
                }
                crate::ui::done("installed", format!("{} ({} {})", sk.name, p.name, p.version));
            }
        }

        let here = if kept.is_empty() { BTreeSet::new() } else { project::installed_here(s)?.unwrap_or_default() };
        for n in old_managed.iter().filter(|n| !locked.contains_key(*n)) {
            for t in &m.targets {
                project::unlink(s, t, n)?;
            }
            set_modes(&mut modes, n, &[]);
            let shown = s.show(&format!("{STORE}/{n}"));
            if kept.contains(n) {
                // Its name leaves the block and the record: from now on the folder is the user's.
                let force = if here.contains(n) { format!("; --force={n} would have deleted it") } else { String::new() };
                crate::ui::warn(format!("kept {shown}: modified or not installed by skillcask\n  skillcask no longer manages it{force}"));
                continue;
            }
            let dir = project::store_dir(s, n);
            if dir.symlink_metadata().is_ok_and(|m| m.file_type().is_symlink()) {
                std::fs::remove_file(&dir).ctx(&shown)?;
            } else if dir.is_dir() {
                std::fs::remove_dir_all(dir).ctx(&shown)?;
            }
            if unknown.contains(n) {
                crate::ui::done("deleted", format!("modified {shown}"));
            }
            crate::ui::done("removed", n);
        }
        project::write_modes(s, &modes)?;

        let plan = link_plan(m, &locked, &hand, &locals);
        if !s.global {
            // In home skillcask links only locked skills; other links there are the user's.
            let names: BTreeSet<&String> = plan.iter().map(|(_, _, n)| n).collect();
            for t in &m.targets {
                for e in std::fs::read_dir(s.root.join(t)).into_iter().flatten().flatten() {
                    let n = e.file_name().to_string_lossy().into_owned();
                    if !names.contains(&n) && project::made_by_skillcask(s, t, STORE, &n, &old_block) {
                        project::unlink(s, t, &n)?;
                    }
                }
            }
        }
        for (d, n) in dropped_links(s, m, &old_block) {
            project::unlink(s, &d, &n)?;
        }
        let mut copies = BTreeSet::new();
        for (at, source, n) in plan {
            if project::link(s, &at, source, &n)? && !locked.contains_key(&n) {
                copies.insert(format!("/{at}/{n}"));
            }
        }
        let managed: BTreeSet<String> = locked.keys().cloned().collect();
        project::write_block(s, &project::block_lines(&managed, &m.targets, &copies))?;
        // Every locked skill is skillcask's: placed now, found intact and adopted, or left modified.
        project::write_installed_here(s, &managed)?;
        // The store has followed the lock: nothing is left from before it was written.
        project::write_pending_trees(s, &BTreeSet::new())?;

        let tracked = project::git_tracked(s, &managed_paths(&managed, &m.targets));
        if !tracked.is_empty() {
            project::git_untrack(s, &tracked)?;
            crate::ui::warn(format!("removed managed paths from the git index (files kept): {}", tracked.join(", ")));
        }
        for w in shadows(s, m, with_hashes(&locked, &hand, &locals)) {
            crate::ui::warn(w);
        }
        Ok(())
    }
}

/// Warns about invisible characters (D23) and risky patterns (D31) in the skills of a fresh
/// download; under `policy`'s deny-patterns either fails instead (D56), risky lines not for a
/// source in deny-patterns-exempt (D71). `None`: only warn.
fn scan_new(f: &Fetched, p: &Package, policy: Option<&crate::manifest::Policy>) -> Result<()> {
    let (mut invisible, mut risky) = (0, 0);
    for sk in &p.skills {
        for e in f.skill_files(&p.name, sk.from.as_ref().unwrap_or(&sk.name), &sk.path)? {
            let path = if sk.path.is_empty() { e.path } else { format!("{}/{}", sk.path, e.path) };
            let bytes = std::fs::read(f.dir.path().join(&path))?;
            let (i, r) = (skill::invisible_warnings(&path, &bytes), skill::risky_warnings(&path, &bytes));
            (invisible, risky) = (invisible + i.len(), risky + r.len());
            for w in i.into_iter().chain(r) {
                ui::warn(format!("{}: {w}", p.name));
            }
        }
    }
    let Some(policy) = policy else { return Ok(()) };
    if policy.deny_patterns && invisible > 0 || policy.refuses_patterns(&p.repository) && risky > 0 {
        let enforced = matches!(policy.effective.get("deny-patterns"), Some((_, crate::policy::ENFORCED | crate::policy::SYSTEM_ENFORCED)));
        return Err(Error::new(
            MANIFEST,
            format!("{} {}: risky patterns or invisible characters found, refused by policy.deny-patterns", p.name, p.version),
        )
        .hint(if !enforced {
            "review the lines above; if they are fine, lift deny-patterns for this run with SKILLCASK_DENY_PATTERNS=false".into()
        } else if invisible > 0 {
            let also = if policy.refuses_patterns(&p.repository) && risky > 0 {
                format!("; removing them is not enough either, as the risky lines are refused too: {}", exempt_hint(p))
            } else {
                String::new()
            };
            format!("policy.deny-patterns-exempt does not lift invisible characters: fix the files at the source, or publish the package from a fixed copy{also}")
        } else {
            format!("review the lines above; {}", exempt_hint(p))
        }));
    }
    Ok(())
}

/// How to exempt `p`'s risky lines. A Composer package's repository is its registry, and an entry
/// for that would exempt every package the registry serves, so none is printed for one.
fn exempt_hint(p: &Package) -> String {
    if p.git_ref.is_none() {
        return format!(
            "{} comes from the registry {}, and deny-patterns-exempt matches registries, not packages: an entry for it exempts every package there",
            p.name,
            crate::http::shown_url(&p.repository)
        );
    }
    format!(
        "if the source is reviewed, whoever manages the config.toml that enforces deny-patterns can add deny-patterns-exempt = [\"{}\"] under [policy]",
        p.repository
    )
}

/// A skill's files by NFC path: exec bit and content.
type Tree = BTreeMap<String, (bool, Vec<u8>)>;

fn read_tree(base: &Path, files: Vec<FileEntry>, rename: Option<&str>) -> Result<Tree> {
    let nfc = icu_normalizer::ComposingNormalizerBorrowed::new_nfc();
    let mut out = Tree::new();
    for e in files {
        let mut bytes = std::fs::read(base.join(&e.path))?;
        if let Some(to) = rename.filter(|_| e.path == skill::SKILL_MD) {
            bytes = skill::rename_frontmatter(&String::from_utf8_lossy(&bytes), to).into_bytes();
        }
        out.insert(nfc.normalize(&e.path).into_owned(), (e.exec, bytes));
    }
    Ok(out)
}

/// `sk` of `p` from its unpacked dist, as `install` would place it.
fn installed_tree(f: &Fetched, p: &Package, sk: &LockedSkill) -> Result<Tree> {
    let files = f.skill_files(&p.name, sk.from.as_ref().unwrap_or(&sk.name), &sk.path)?;
    read_tree(&f.dir.path().join(&sk.path), files, sk.from.as_ref().map(|_| sk.name.as_str()))
}

/// `None` for binary content; a missing file is empty.
fn text(f: Option<&(bool, Vec<u8>)>) -> Option<&str> {
    match f {
        None => Some(""),
        Some((_, b)) => std::str::from_utf8(b).ok().filter(|t| !t.contains('\0')),
    }
}

/// One file of a unified diff; package text is shown escaped (`skill::shown`).
fn print_file_diff(label: &str, old: Option<&(bool, Vec<u8>)>, new: Option<&(bool, Vec<u8>)>) {
    let label = skill::shown(label);
    println!("--- {}", old.map_or("/dev/null".into(), |_| format!("a/{label}")));
    println!("+++ {}", new.map_or("/dev/null".into(), |_| format!("b/{label}")));
    let mode = |x: bool| if x { "100755" } else { "100644" };
    match (old, new) {
        (Some((x, _)), Some((y, _))) if x != y => println!("old mode {}\nnew mode {}", mode(*x), mode(*y)),
        (None, Some((true, _))) => println!("new mode {}", mode(true)),
        (Some((true, _)), None) => println!("old mode {}", mode(true)),
        _ => {}
    }
    let (Some(a), Some(b)) = (text(old), text(new)) else {
        if old.map(|f| &f.1) != new.map(|f| &f.1) {
            println!("Binary files differ");
        }
        return;
    };
    let Some(lines) = crate::diff::unified(a, b, 3) else {
        println!("Files differ (too large to show)");
        return;
    };
    // CRLF files would show <U+000D> on every line; only a change of line ends needs it.
    let crlf = |t: &str| t.matches('\n').count() == t.matches("\r\n").count();
    let strip_cr = crlf(a) && crlf(b);
    for l in lines {
        let shown = skill::shown(if strip_cr { l.strip_suffix('\r').unwrap_or(&l) } else { &l });
        match l.as_bytes().first() {
            Some(b'+') => println!("{}", ui::out(ui::Color::Green, shown)),
            Some(b'-') => println!("{}", ui::out(ui::Color::Red, shown)),
            Some(b'@') => println!("{}", ui::out(ui::Color::Cyan, shown)),
            _ => println!("{shown}"),
        }
    }
}

/// The locked version of a GitHub entry, as a candidate: its skills are discovered in the archive.
fn locked_candidate(p: &Package) -> Candidate {
    Candidate {
        name: p.name.clone(),
        version: p.version.clone(),
        parsed: version::Version::parse(&p.version).or_else(|| version::Version::parse("0.0.0")).expect("valid"),
        time: p.released,
        dist: p.dist.clone(),
        dist_shasum: None,
        skill_paths: Vec::new(),
        abandoned: None,
        description: None,
        license: Vec::new(),
    }
}

/// A skill that cannot be installed under its name.
struct Conflict {
    package: String,
    /// Name inside the package (`from`, else the install name): the key for `rename`.
    upstream: String,
    msg: String,
    /// Whether installing under another name solves it; not when the dir is a local edit.
    rename: bool,
    /// D76: the store dir was modified after skillcask installed it; `msg` is its line of the list.
    modified: bool,
}

/// `<vendor>-<skill>`, unless taken or not a valid name.
fn suggest(package: &str, upstream: &str, taken: &BTreeSet<String>) -> Option<String> {
    let vendor: String = package.split('/').next().unwrap_or("").chars().map(|c| if c.is_ascii_alphanumeric() { c } else { '-' }).collect();
    let name = format!("{vendor}-{upstream}");
    (skill::valid_name(&name) && !taken.contains(&name)).then_some(name)
}

/// `renames`: the entry's current `rename`, shown merged so the line can replace it; `None` for a
/// dependency, which has no entry yet.
fn hint(c: &Conflict, taken: &BTreeSet<String>, renames: Option<&BTreeMap<String, String>>) -> String {
    if !c.rename {
        return c.msg.clone();
    }
    let to = suggest(&c.package, &c.upstream, taken).unwrap_or_else(|| "<new-name>".into());
    let mut all = renames.cloned().unwrap_or_default();
    all.insert(c.upstream.clone(), to);
    let pairs: Vec<String> = all.iter().map(|(k, v)| format!("{k} = \"{v}\"")).collect();
    let place = if renames.is_some() { "set in its entry in" } else { "it is a dependency; add an entry for it to" };
    format!("{}\n  to install it under another name, {place} {}:\n  rename = {{ {} }}", c.msg, manifest::FILE, pairs.join(", "))
}

fn question(msg: &str, package: &str) -> String {
    if msg.contains(package) { msg.to_string() } else { format!("{msg} ({package})") }
}

#[derive(Debug, PartialEq)]
enum Answer {
    Use(String),
    Decline,
    Retry(String),
}

fn answer(input: &str, suggestion: Option<&str>, taken: &BTreeSet<String>) -> Answer {
    match input.trim() {
        "" | "y" | "Y" | "yes" => match suggestion {
            Some(s) => Answer::Use(s.into()),
            None => Answer::Retry("type a name".into()),
        },
        "n" | "N" | "no" => Answer::Decline,
        n if !skill::valid_name(n) => Answer::Retry(format!("{n:?} is not a valid skill name ([a-z0-9][a-z0-9-]*)")),
        n if taken.contains(n) => Answer::Retry(format!("{n:?} is taken too")),
        n => Answer::Use(n.into()),
    }
}

/// Asks on stderr/stdin for an install name; None when declined or stdin is closed.
fn ask(question: &str, suggestion: Option<&str>, taken: &BTreeSet<String>) -> Result<Option<String>> {
    loop {
        match suggestion {
            Some(s) => eprint!("{question}\nInstall it as {s}? [Y/n/<other name>] "),
            None => eprint!("{question}\nInstall it under which name? (empty line: no) "),
        }
        let mut line = String::new();
        if std::io::stdin().read_line(&mut line)? == 0 {
            eprintln!();
            return Ok(None);
        }
        if suggestion.is_none() && line.trim().is_empty() {
            return Ok(None);
        }
        match answer(&line, suggestion, taken) {
            Answer::Use(n) => return Ok(Some(n)),
            Answer::Decline => return Ok(None),
            Answer::Retry(why) => eprintln!("{why}"),
        }
    }
}

/// Personal skills with the same name as project ones. Claude Code runs the personal one;
/// Codex lists both. Each name comes with the tree hash of the project's copy, if locked: a
/// personal copy with the same content is not reported (D45). Empty for the global scope.
fn shadows<'a>(s: &Scope, m: &Manifest, names: impl IntoIterator<Item = (&'a String, Option<&'a str>)>) -> Vec<String> {
    let Some(home) = crate::scope::home().filter(|_| !s.global) else { return Vec::new() };
    // Without exec bits on disk, the global store records them; the lock's hash includes them.
    let modes = if cfg!(unix) { BTreeSet::new() } else { project::read_modes(&Scope::project(home.clone())) };
    let mut out = Vec::new();
    for (n, want) in names {
        for d in std::iter::once(STORE).chain(m.targets.iter().map(String::as_str)) {
            let dir = home.join(d).join(n);
            let same = || {
                let Some(mut e) = skill::scan_dir(&dir).ok().filter(|_| dir.is_dir()) else { return false };
                if !cfg!(unix) {
                    e.iter_mut().for_each(|f| f.exec = modes.contains(&format!("{n}/{}", f.path)));
                }
                Some(skill::tree_hash(&e).as_str()) == want
            };
            if dir.symlink_metadata().is_ok() && !same() {
                out.push(if d == ".claude/skills" {
                    format!("{n}: ~/{d}/{n} shadows the project skill in Claude Code")
                } else {
                    format!("{n}: ~/{d}/{n} also exists; the agent may show both")
                });
            }
        }
    }
    out
}

fn with_hashes<'a>(
    locked: &'a BTreeMap<String, (&Package, &'a LockedSkill)>,
    hand: &'a BTreeSet<String>,
    locals: &'a BTreeSet<String>,
) -> impl Iterator<Item = (&'a String, Option<&'a str>)> {
    locked.iter().map(|(n, (_, sk))| (n, Some(sk.tree_sha256.as_str()))).chain(hand.iter().chain(locals).map(|n| (n, None)))
}

fn locked_names(lock: &Lock) -> Result<BTreeMap<String, (&Package, &LockedSkill)>> {
    let mut out: BTreeMap<String, (&Package, &LockedSkill)> = BTreeMap::new();
    for (p, s) in lock.skills() {
        if let Some((other, _)) = out.insert(s.name.clone(), (p, s)) {
            bail!(MANIFEST, "skill {:?} is provided by both {} and {}", s.name, other.name, p.name);
        }
    }
    Ok(out)
}

/// A target entry skillcask must neither replace nor repair. A symlink pointing elsewhere is the
/// user's or another tool's, unless the block manages the name or it leads into the store or the
/// project skills.
fn not_ours(s: &Scope, m: &Manifest, at: &str, n: &str, state: &LinkState, old_managed: &BTreeSet<String>) -> bool {
    match state {
        LinkState::Foreign => true,
        LinkState::Wrong => {
            let path = s.root.join(at).join(n);
            path.symlink_metadata().is_ok_and(|m| m.file_type().is_symlink())
                && !old_managed.contains(n)
                && !project::points_into(s, &path, STORE)
                && (s.global || !project::points_into(s, &path, &m.local))
        }
        _ => false,
    }
}

fn hand_written(s: &Scope, lock: &Lock, old_managed: &BTreeSet<String>, locals: &BTreeSet<String>) -> Result<BTreeSet<String>> {
    if s.global {
        return Ok(BTreeSet::new());
    }
    let locked: BTreeSet<&str> = lock.skills().map(|(_, sk)| sk.name.as_str()).collect();
    Ok(project::store_names(s)?
        .into_iter()
        .filter(|n| !locked.contains(n.as_str()) && !old_managed.contains(n) && !locals.contains(n))
        .collect())
}

/// D38: global skills in the store or a target that skillcask does not manage, each with the
/// `add` source `npx skills` recorded for it, if any.
fn not_managed(s: &Scope, m: &Manifest, lock: &Lock) -> Result<BTreeMap<String, Option<String>>> {
    if !s.global {
        return Ok(BTreeMap::new());
    }
    let mut names: BTreeSet<String> = project::store_names(s)?.into_iter().collect();
    for t in &m.targets {
        let dir = s.root.join(t);
        if let Ok(rd) = std::fs::read_dir(&dir) {
            names.extend(
                rd.flatten()
                    .map(|e| e.file_name().to_string_lossy().into_owned())
                    .filter(|n| !n.starts_with('.') && dir.join(n).join(skill::SKILL_MD).is_file()),
            );
        }
    }
    let managed = project::block_managed(s)?;
    let locked: BTreeSet<&str> = lock.skills().map(|(_, sk)| sk.name.as_str()).collect();
    let known = npx_sources(s);
    Ok(names
        .into_iter()
        .filter(|n| !locked.contains(n.as_str()) && !managed.contains(n))
        .map(|n| {
            let src = known.get(&n).cloned();
            (n, src)
        })
        .collect())
}

/// `github:` sources from the lock `npx skills` keeps in `~/.agents/.skill-lock.json`.
fn npx_sources(s: &Scope) -> BTreeMap<String, String> {
    let Some(v) =
        std::fs::read_to_string(s.root.join(".agents/.skill-lock.json")).ok().and_then(|t| serde_json::from_str::<Value>(&t).ok())
    else {
        return BTreeMap::new();
    };
    v["skills"]
        .as_object()
        .into_iter()
        .flatten()
        .filter(|(n, e)| skill::valid_name(n) && e["sourceType"] == "github")
        .filter_map(|(n, e)| {
            let src = e["source"].as_str()?;
            manifest::valid_package_name(&src.to_lowercase()).then(|| (n.clone(), format!("github:{src}/{n}")))
        })
        .collect()
}

/// Ends the error of an unmanaged global skill in the way; the TUI offers adopt when it sees it.
pub const ADOPT_HINT: &str = " (`add --adopt` replaces it)";

/// D38: moves what stands where `pkg`'s skills go and skillcask does not manage (a target entry
/// that is not a link into the store, then the store dir) to `<config>/adopted/<unix time>/`.
/// Returns the moves, for [`unadopt`].
fn adopt(s: &Scope, m: &Manifest, lock: &Lock, pkg: &str) -> Result<Vec<(PathBuf, PathBuf)>> {
    if !s.global {
        bail!(MANIFEST, "--adopt applies only with --global");
    }
    let managed = project::block_managed(s)?;
    let to = s.config.join("adopted").join(Timestamp::now().as_second().to_string());
    let p = lock.get(pkg).expect("the package was just locked");
    let mut moved = Vec::new();
    let mut names = BTreeSet::new();
    for sk in p.skills.iter().filter(|sk| !managed.contains(&sk.name)) {
        // A clash with another package is a conflict, not something to adopt.
        if lock.skills().any(|(o, k)| o.name != pkg && k.name == sk.name) {
            continue;
        }
        for at in m.targets.iter().map(String::as_str).chain([STORE]) {
            let rel = format!("{at}/{}", sk.name);
            let from = s.root.join(&rel);
            // Not link_state: a target link and an unmanaged store entry pointing at one foreign dir
            // canonicalize alike and would pass as a link into the store.
            if from.symlink_metadata().is_err() || (at != STORE && project::points_into(s, &from, STORE)) {
                continue;
            }
            let dest = to.join(&rel);
            std::fs::create_dir_all(dest.parent().expect("rel has a parent")).ctx(dest.display())?;
            std::fs::rename(&from, &dest).ctx(format!("moving {} to {}", s.show(&rel), dest.display()))?;
            moved.push((from, dest));
            names.insert(&sk.name);
        }
    }
    if !names.is_empty() {
        let shown = to.strip_prefix(&s.root).map_or_else(|_| to.display().to_string(), |r| s.show(&r.to_string_lossy()));
        crate::ui::done("adopted", format!("{} skill(s): copies moved to {shown}/", names.len()));
    }
    Ok(moved)
}

/// Puts back what `adopt` moved when `add` fails before installing, so a failed add loses nothing.
fn unadopt(moved: &[(PathBuf, PathBuf)]) {
    for (from, dest) in moved.iter().rev() {
        if std::fs::rename(dest, from).is_ok() {
            crate::ui::done("restored", from.display());
        }
    }
}

/// Every link as (directory, source directory, name): project skills into the store, then all
/// skills from the store into each agent target.
fn link_plan<'a>(
    m: &'a Manifest,
    locked: &BTreeMap<String, (&Package, &LockedSkill)>,
    hand: &BTreeSet<String>,
    locals: &BTreeSet<String>,
) -> Vec<(String, &'a str, String)> {
    let mut plan: Vec<(String, &str, String)> = locals.iter().map(|n| (STORE.to_string(), m.local.as_str(), n.clone())).collect();
    for n in locked.keys().chain(hand).chain(locals) {
        plan.extend(m.targets.iter().map(|t| (t.clone(), STORE, n.clone())));
    }
    plan
}

fn locked_skill<'a>(lock: &'a Lock, name: &str) -> Option<(&'a Package, &'a LockedSkill)> {
    lock.skills().find(|(_, sk)| sk.name == name)
}

/// What proves a store dir is skillcask's.
enum Owned {
    /// Names in the machine-local record (the block is committed, so a clone has it too).
    Names(BTreeSet<String>),
    /// No record yet (0.1.2 wrote none): the trees of the lock now and before the command; one of
    /// these, or one skills.lock ever locked, is skillcask's, so nothing is lost.
    Hashes(BTreeSet<String>),
}

/// How to put back skill `n` when its folder differs from the lock (D76): the same words in the
/// warning for a skill left in place and in `doctor` and `audit`. Plain `install` refuses an edited folder,
/// and so does `--force=` that leaves out another one: the command names all of `modified`, `n` among them,
/// and says that it replaces the others too.
fn force_hint(s: &Scope, n: &str, modified: &BTreeSet<String>) -> String {
    let names = modified.iter().map(String::as_str).collect::<Vec<_>>().join(",");
    let run = format!("`skillcask {}install --force={names}`", if s.global { "--global " } else { "" });
    let does = match modified.iter().filter(|m| *m != n).count() {
        0 => "replaces it".to_string(),
        1 => "replaces it and 1 other modified skill".to_string(),
        others => format!("replaces it and {others} other modified skills"),
    };
    if ui::agent() { format!("ask the user before {run} {does}") } else { format!("{run} {does}") }
}

/// The way on for a folder skillcask did not install on this machine: `--force` never reaches it (D76).
const AWAY: &str = "move it away (or delete it), then run `skillcask install`";

/// Of the skills `doctor` and `audit` call modified, those `--force` reaches: the ones skillcask installed on
/// this machine. `install` exits 1 over any other, forced or not, so the hint's command leaves those out, and
/// does not count them among the skills it replaces. A record that cannot be read names none.
fn forceable(s: &Scope, modified: &BTreeSet<String>) -> BTreeSet<String> {
    let here = project::installed_here(s).ok().flatten().unwrap_or_default();
    modified.intersection(&here).cloned().collect()
}

/// The tree hash of every locked skill's store folder, None for one that is not there, and the names of
/// those that differ from the lock: what `doctor` and `audit` call modified.
fn trees_on_disk(s: &Scope, locked: &BTreeMap<String, (&Package, &LockedSkill)>) -> (BTreeMap<String, Option<String>>, BTreeSet<String>) {
    let trees: BTreeMap<String, Option<String>> =
        locked.iter().map(|(n, (_, sk))| (n.clone(), tree_on_disk(s, n, &[&sk.tree_sha256]))).collect();
    let modified =
        trees.iter().filter(|(n, h)| h.as_ref().is_some_and(|h| *h != locked[*n].1.tree_sha256)).map(|(n, _)| n.clone()).collect();
    (trees, modified)
}

/// `status`'s hint for `bad` problems; with a modified skill among them it names `--force`, since
/// plain `install` refuses a skill edited in place (D76).
fn status_hint(modified: bool) -> &'static str {
    match (modified, ui::agent()) {
        (false, _) => "run skillcask install",
        (true, false) => "run skillcask install; a skill edited in place is replaced only with --force=<skill>",
        (true, true) => "run skillcask install; ask the user before adding --force=<skill>, which replaces a skill edited in place",
    }
}

/// What stands where a locked skill goes.
enum Store {
    /// The locked tree, or one skillcask may replace: the old lock entry's, or one skills.lock held before.
    Fine,
    /// Not skillcask's to replace: the message, and whether a rename helps.
    Conflict(String, bool),
    /// Installed by skillcask on this machine and changed since (D76).
    Modified,
}

/// Whether installing `sk` over its existing store dir would lose something. A dir matching the
/// new or the old lock entry is skillcask's. Any other dir that skillcask installed on this
/// machine is out of date when skills.lock held its tree before (`history`, read only then),
/// else a local edit.
fn store_state<'a>(
    s: &Scope,
    p: &Package,
    sk: &LockedSkill,
    old: &Lock,
    owned: &Owned,
    history: &dyn Fn() -> &'a BTreeSet<String>,
) -> Store {
    let shown = s.show(&format!("{STORE}/{}", sk.name));
    let disk = StoreDir::read(s, &sk.name);
    let is = |hashes: &BTreeSet<String>| disk.is(&hashes.iter().map(String::as_str).collect::<Vec<_>>());
    if disk.is(&[&sk.tree_sha256]) || matches!(owned, Owned::Hashes(hs) if is(hs) || is(history())) {
        return Store::Fine;
    }
    let here = matches!(owned, Owned::Names(n) if n.contains(&sk.name));
    let Some((_, os)) = locked_skill(old, &sk.name).filter(|_| here || disk.raw.is_some()) else {
        let adopt = if s.global { ADOPT_HINT } else { "" };
        return Store::Conflict(
            format!("{shown} exists and is not managed by skillcask, but {} provides a skill with that name{adopt}", p.name),
            true,
        );
    };
    if disk.is(&[&os.tree_sha256]) {
        Store::Fine
    } else if !here {
        Store::Conflict(format!("{shown} exists and was not installed by skillcask on this machine; {AWAY}"), false)
    } else if is(history()) {
        Store::Fine
    } else {
        Store::Modified
    }
}

/// A store dir's files as they are, and without the files a file manager leaves when they hold
/// any (D76): the lock's hashes are of the package's files, so either tree may be the locked one.
struct StoreDir {
    raw: Option<Vec<FileEntry>>,
    tidy: Option<Vec<FileEntry>>,
}

impl StoreDir {
    fn read(s: &Scope, name: &str) -> StoreDir {
        let raw = entries_on_disk(s, name, skill::scan_dir);
        let cluttered = |e: &FileEntry| skill::CLUTTER.contains(&e.path.rsplit('/').next().unwrap_or(&e.path));
        let tidy = raw.as_ref().filter(|r| r.iter().any(cluttered)).and_then(|_| entries_on_disk(s, name, skill::scan_dir_tidy));
        StoreDir { raw, tidy }
    }

    /// Whether the dir, with or without the clutter, has one of these tree hashes.
    fn is(&self, expect: &[&str]) -> bool {
        [&self.raw, &self.tidy].into_iter().flatten().any(|e| expect.contains(&tree_spelled(e, expect).as_str()))
    }
}

/// `<dir>/SKILL.md`, where `requires:` is read from both at lock and at install time; empty when
/// the skill names another file.
fn skill_md_of(dir: &Path) -> String {
    std::fs::read_to_string(dir.join(skill::SKILL_MD)).unwrap_or_default()
}

fn installed_ok(s: &Scope, sk: &LockedSkill) -> bool {
    tree_on_disk(s, &sk.name, &[&sk.tree_sha256]).is_some_and(|h| h == sk.tree_sha256)
}

fn tree_on_disk(s: &Scope, name: &str, expect: &[&str]) -> Option<String> {
    entries_on_disk(s, name, skill::scan_dir).map(|e| tree_spelled(&e, expect))
}

/// The files of a store dir, with the exec bits skillcask recorded where the filesystem keeps none.
fn entries_on_disk(s: &Scope, name: &str, scan: fn(&Path) -> Result<Vec<FileEntry>>) -> Option<Vec<FileEntry>> {
    let dir = project::store_dir(s, name);
    let mut entries = scan(&dir).ok().filter(|_| dir.is_dir())?;
    if !cfg!(unix) {
        let modes = project::read_modes(s);
        for e in &mut entries {
            e.exec = modes.contains(&format!("{name}/{}", e.path));
        }
    }
    Some(entries)
}

/// `expect`: hashes the caller compares with. HFS+ stores names decomposed, so with a non-ASCII
/// path the NFC and NFD spellings are tried too, and the one matching `expect` wins.
fn tree_spelled(entries: &[FileEntry], expect: &[&str]) -> String {
    let raw = skill::tree_hash(entries);
    if expect.contains(&raw.as_str()) || entries.iter().all(|e| e.path.is_ascii()) {
        return raw;
    }
    let nfc = icu_normalizer::ComposingNormalizerBorrowed::new_nfc();
    let nfd = icu_normalizer::DecomposingNormalizerBorrowed::new_nfd();
    let spelled = |f: &dyn Fn(&str) -> String| {
        skill::tree_hash(&entries.iter().map(|e| FileEntry { path: f(&e.path), ..e.clone() }).collect::<Vec<_>>())
    };
    [spelled(&|p| nfc.normalize(p).into_owned()), spelled(&|p| nfd.normalize(p).into_owned())]
        .into_iter()
        .find(|h| expect.contains(&h.as_str()))
        .unwrap_or(raw)
}

fn set_modes(modes: &mut BTreeSet<String>, name: &str, files: &[FileEntry]) {
    let prefix = format!("{name}/");
    modes.retain(|l| !l.starts_with(&prefix));
    modes.extend(files.iter().filter(|f| f.exec).map(|f| format!("{prefix}{}", f.path)));
}

/// Links into the store in directories that are no longer targets (D29): those the managed block
/// lists, and in a project the preset directories, where committed links of own skills live.
fn dropped_links(s: &Scope, m: &Manifest, block: &[String]) -> Vec<(String, String)> {
    let mut dirs: BTreeSet<String> = block
        .iter()
        .filter(|l| !l.contains('*') && !l.ends_with('/'))
        .filter_map(|l| l.strip_prefix('/')?.rsplit_once('/').map(|(d, _)| d.to_string()))
        .collect();
    if !s.global {
        dirs.extend(manifest::PRESETS.iter().filter_map(|p| p.1).map(String::from));
    }
    dirs.retain(|d| d != STORE && *d != m.local && !m.targets.contains(d) && project::no_symlink(s, d).is_ok());
    let mut out = Vec::new();
    for d in dirs {
        for e in std::fs::read_dir(s.root.join(&d)).into_iter().flatten().flatten() {
            let n = e.file_name().to_string_lossy().into_owned();
            if project::made_by_skillcask(s, &d, STORE, &n, block) {
                out.push((d.clone(), n));
            }
        }
    }
    out
}

fn managed_paths(managed: &BTreeSet<String>, targets: &[String]) -> Vec<String> {
    managed.iter().flat_map(|n| std::iter::once(format!("{STORE}/{n}")).chain(targets.iter().map(move |t| format!("{t}/{n}")))).collect()
}

/// Manifest entries that need resolving, lock entries to drop, and why.
/// `reqs`: the effective requirements, `deps::wanted`.
fn reconcile(m: &Manifest, reqs: &[SkillReq], lock: &Lock) -> (Vec<SkillReq>, Vec<String>, Vec<String>) {
    let (mut needs, mut stale, mut why) = (Vec::new(), Vec::new(), Vec::new());
    for req in reqs {
        if let Some(r) = drift(m, req, lock.get(&req.name)) {
            why.push(format!("{}: {r}", req.name));
            needs.push(req.clone());
        }
    }
    for p in &lock.packages {
        if !reqs.iter().any(|r| r.name == p.name) {
            why.push(format!("{}: in skills.lock but neither in skills.toml nor required", p.name));
            stale.push(p.name.clone());
        }
    }
    (needs, stale, why)
}

/// Manifest entries that drift from `lock`, and lock entries nobody wants: commands that do not
/// own them leave them alone.
fn drifted(m: &Manifest, lock: &Lock) -> BTreeSet<String> {
    let Ok(w) = deps::wanted(m, lock) else { return BTreeSet::new() };
    let (needs, stale, _) = reconcile(m, &w.reqs, lock);
    needs.into_iter().map(|r| r.name).filter(|n| m.skill(n).is_some()).chain(stale).collect()
}

fn required_by(w: &deps::Wanted, name: &str) -> String {
    let Some(by) = w.by.get(name) else { return String::new() };
    format!("\n  required by: {}", by.iter().map(|(r, c)| format!("{r} ({c})")).collect::<Vec<_>>().join(", "))
}

/// A requirer's new version can require more, so resolving repeats until nothing drifts.
const MAX_ROUNDS: usize = 50;

/// Resolves until the lock matches the manifest plus every dependency, and drops what nobody
/// wants. `skip`: drifted manifest entries this command leaves alone. Returns a line per new
/// dependency, printed once the command has saved.
fn settle_deps(
    ctx: &Ctx,
    m: &Manifest,
    lock: &mut Lock,
    prepared: &mut HashMap<String, Fetched>,
    newcomers: &mut BTreeSet<String>,
    skip: &BTreeSet<String>,
) -> Result<Vec<String>> {
    let mut report = Vec::new();
    for _ in 0..MAX_ROUNDS {
        let w = deps::wanted(m, lock)?;
        let (needs, stale, _) = reconcile(m, &w.reqs, lock);
        lock.packages.retain(|p| !stale.contains(&p.name) || skip.contains(&p.name));
        let needs: Vec<SkillReq> = needs.into_iter().filter(|r| !skip.contains(&r.name)).collect();
        if needs.is_empty() {
            return Ok(report);
        }
        for req in &needs {
            let current = lock.get(&req.name).cloned();
            let p = match ctx.relock(m, req, current.as_ref(), prepared)? {
                Some(p) => p,
                None => ctx.resolve(m, req, current.as_ref(), prepared).map_err(|e| e.map_msg(|m| m + &required_by(&w, &req.name)))?,
            };
            if current.is_none() && m.skill(&req.name).is_none() {
                let by: Vec<&str> = w.by.get(&req.name).into_iter().flatten().map(|(r, _)| r.as_str()).collect();
                report.push(format!("added {} {} (dependency of {})", p.name, p.version, by.join(", ")));
            }
            newcomers.insert(req.name.clone());
            lock.upsert(p);
        }
    }
    bail!(MANIFEST, "dependencies do not settle after {MAX_ROUNDS} rounds; check for requirements that keep changing each other")
}

/// Why the lock entry does not match the manifest entry. Keys a lock may lack (written by an
/// older version) count as matching: absent `selected` is all skills, absent `ref` any mode.
fn drift(m: &Manifest, req: &SkillReq, p: Option<&Package>) -> Option<String> {
    let Some(p) = p else { return Some("not in skills.lock".into()) };
    if p.constraint != req.constraint {
        return Some(format!("constraint changed from {:?} to {:?}", p.constraint, req.constraint));
    }
    if source_changed(m, req, p) {
        return Some("repository changed".into());
    }
    let mode = |r: bool| if r { "ref" } else { "version" };
    if let (Some(g), Some(r)) = (req.github, p.git_ref)
        && r != (g == GitHub::Ref)
    {
        return Some(format!("changed from {} to {}", mode(r), mode(!r)));
    }
    let upstream: BTreeSet<&String> = p.skills.iter().map(|s| s.from.as_ref().unwrap_or(&s.name)).collect();
    let selection_changed = match &req.skills {
        Some(sel) => sel.iter().collect::<BTreeSet<_>>() != upstream,
        None => p.selected.is_some(),
    };
    if selection_changed {
        return Some("skill selection changed".into());
    }
    let renamed: BTreeMap<&String, &String> = p.skills.iter().filter_map(|s| s.from.as_ref().map(|f| (f, &s.name))).collect();
    if renamed != req.rename.iter().collect() {
        return Some("rename changed".into());
    }
    None
}

/// The repository a locked entry must be resolved in, unless its source changed. Searching the
/// others would let a public package with the same name replace a private one.
fn locked_repository<'a>(m: &'a Manifest, req: &SkillReq, locked: Option<&Package>) -> Option<&'a Repository> {
    let p = locked.filter(|p| req.github.is_none() && !source_changed(m, req, p))?;
    m.repositories.iter().find(|r| r.url == p.repository)
}

fn find(reg: &Registry, m: &Manifest, req: &SkillReq, locked: Option<&Package>) -> Result<(Repository, Vec<Candidate>)> {
    m.check_name(&req.name)?;
    // A blocked repository fails here; searching the others could pick a namesake elsewhere.
    let blocked = |r: &Repository| m.refuses(&r.url).map(|why| Error::new(MANIFEST, format!("{}: {why}", req.name)));
    let Some(repo) = locked_repository(m, req, locked) else {
        if let Some(e) = req.repository.as_deref().and_then(|n| m.repository(n)).and_then(blocked) {
            return Err(e);
        }
        let found = reg.find(&m.allowed_repositories(), &req.name, req.repository.as_deref())?;
        registry::warn_abandoned(&found.1);
        return Ok(found);
    };
    if let Some(e) = blocked(repo) {
        return Err(e);
    }
    match reg.versions(repo, &req.name)? {
        Some(c) if !c.is_empty() => {
            registry::warn_abandoned(&c);
            Ok((repo.clone(), c))
        }
        Some(_) => bail!(MANIFEST, "{} in repository {} has no installable ai-agent-skill versions", req.name, repo.name),
        None => {
            let url = crate::http::shown_url(&repo.url);
            bail!(
                MANIFEST,
                "{}: not found in its locked repository {url}; if it moved on purpose, set repository = \"…\" in {}",
                req.name,
                manifest::FILE
            )
        }
    }
}

/// The constraint `add` writes when none is given.
fn default_constraint(c: &Candidate, allow_ranges: bool) -> String {
    let v = c.version.trim_start_matches(['v', 'V']);
    if allow_ranges {
        c.parsed.major_minor()
    } else if version::is_exact(v) {
        v.to_string()
    } else {
        let [a, b, p, _] = c.parsed.parts;
        format!("{a}.{b}.{p}")
    }
}

fn source_changed(m: &Manifest, req: &SkillReq, p: &Package) -> bool {
    if let Some(url) = &req.git {
        return git::repository(url).url != p.repository;
    }
    match (req.github, &req.repository) {
        // Only the path: the API base may differ between machines (GitHub Enterprise, a proxy).
        (Some(_), _) => !p.repository.ends_with(&format!("/repos/{}", req.name)),
        (None, Some(r)) => m.repository(r).is_some_and(|r| r.url != p.repository),
        (None, None) => !m.repositories.iter().any(|r| r.url == p.repository),
    }
}

pub fn init(ctx: &Ctx) -> Result<()> {
    let path = ctx.s.config.join(manifest::FILE);
    let shown = if ctx.s.global { path.display().to_string() } else { manifest::FILE.into() };
    if path.exists() {
        bail!(MANIFEST, "{shown} already exists");
    }
    let text = manifest::start(ctx.s.global)?;
    std::fs::create_dir_all(&ctx.s.config).ctx(ctx.s.config.display())?;
    std::fs::write(&path, text).ctx(&shown)?;
    crate::ui::done("created", &shown);
    Ok(())
}

/// What one spec of `add` resolves to, before anything is written.
struct Planned {
    req: SkillReq,
    repo: Repository,
    c: Candidate,
    /// Skills named on the command line, checked also when the entry selects all.
    must_have: Vec<String>,
}

/// `add` of one or more specs (D72): all resolve and pass the checks, or nothing is written.
pub fn add(ctx: &Ctx, specs: &[String], repository: Option<String>) -> Result<()> {
    let m = ctx.manifest_or_default()?;
    // Each spec is planned against the manifest holding the ones before it, so specs of one
    // repository merge as consecutive `add` runs would.
    let mut view = m.clone();
    let mut plans: Vec<Planned> = Vec::new();
    for spec in specs {
        let mut p = plan_add(ctx, &view, spec, repository.clone())?;
        view.skills.retain(|r| r.name != p.req.name);
        view.skills.push(p.req.clone());
        match plans.iter().position(|q| q.req.name == p.req.name) {
            Some(i) => {
                p.must_have.extend(std::mem::take(&mut plans[i].must_have));
                plans[i] = p;
            }
            None => plans.push(p),
        }
    }
    finish_add(ctx, &m, &plans)
}

fn plan_add(ctx: &Ctx, m: &Manifest, spec: &str, repository: Option<String>) -> Result<Planned> {
    refuse_userinfo(spec)?;
    if let Some(rest) = spec.strip_prefix("github:") {
        if repository.is_some() {
            bail!(MANIFEST, "--repository does not apply to github: sources");
        }
        return add_github(ctx, m, rest);
    }
    if let Some(rest) = spec.strip_prefix("git:") {
        if repository.is_some() {
            bail!(MANIFEST, "--repository does not apply to git: sources");
        }
        return add_git(ctx, m, rest);
    }
    let (name, constraint) = match spec.split_once('@') {
        Some((n, c)) => (n.to_string(), Some(c.to_string())),
        None => (spec.to_string(), None),
    };
    if !manifest::valid_package_name(&name) {
        let e = Error::new(MANIFEST, format!("{name:?} is not a valid package name (vendor/name, lowercase)"));
        return Err(match github_hint(m, &name, constraint.as_deref()).filter(|_| repository.is_none()) {
            Some(cmd) => e.hint(format!("for a GitHub repository, run {cmd}")),
            None => e,
        });
    }
    if let Some(r) = &repository
        && m.repository(r).is_none()
    {
        bail!(MANIFEST, "unknown repository {r:?}; declare it under [repositories] in {}", manifest::FILE);
    }
    let existing = m.skill(&name).cloned();
    // Before the constraint check: `@main` is a valid ref for a GitHub entry.
    if let Some(e) = existing.as_ref().filter(|e| e.github.is_some() && repository.is_none()) {
        return match &e.git {
            Some(url) => add_vcs(ctx, m, name.clone(), Some(url.clone()), Vec::new(), constraint),
            None => add_github(ctx, m, spec),
        };
    }
    if let Some(c) = &constraint {
        Constraint::parse(c).map_err(|e| {
            // `@main` is a ref, which only a GitHub or git entry takes.
            let e = Error::new(MANIFEST, e);
            match github_hint(m, &name, Some(c)).filter(|_| repository.is_none() && existing.is_none()) {
                Some(cmd) => e.hint(format!("if {name} is a GitHub repository, run {cmd}")),
                None => e,
            }
        })?;
        if !m.policy.allow_ranges && !version::is_exact(c) {
            bail!(MANIFEST, "policy.allow-ranges = false requires an exact version, got {c:?}");
        }
    }
    let typed = constraint.clone();
    let repository = repository.or_else(|| existing.as_ref().and_then(|e| e.repository.clone()));
    let constraint = constraint.or_else(|| existing.as_ref().map(|e| e.constraint.clone()));

    let lock = Lock::load(&ctx.s.config)?;
    let probe = SkillReq { name: name.clone(), repository: repository.clone(), ..Default::default() };
    let (repo, cands) = find(ctx.registry()?, m, &probe, lock.get(&name)).map_err(|e| {
        // A name that is not in any registry may be a GitHub repository; its form says nothing more.
        // Not for an entry of skills.toml: the hinted command would turn it into a GitHub one.
        let missing = repository.is_none()
            && existing.is_none()
            && e.hint.is_none()
            && e.msg.starts_with(&format!("package {name} not found in repositories"));
        if !missing {
            return e;
        }
        let like = same_skill_name(ctx, m, &name);
        let like = (!like.is_empty())
            .then(|| format!("did you mean {}? a package is named vendor/name, not by its path in a repository", like.join(", ")));
        let github = github_hint(m, &name, typed.as_deref()).map(|cmd| format!("if {name} is a GitHub repository, run {cmd}"));
        match [like, github].into_iter().flatten().collect::<Vec<_>>() {
            h if h.is_empty() => e,
            h => e.hint(h.join("; ")),
        }
    })?;
    let c = registry::select(&cands, &name, constraint.as_deref().unwrap_or("*"), m.min_release_age(&repo), Timestamp::now())?;
    let constraint = constraint.unwrap_or_else(|| default_constraint(&c, m.policy.allow_ranges));
    let (skills, rename) = existing.map(|e| (e.skills, e.rename)).unwrap_or_default();
    let req = SkillReq { name, constraint, repository, skills, rename, ..Default::default() };
    Ok(Planned { req, repo, c, must_have: Vec::new() })
}

/// Packages of the allowed repositories whose name ends like `name`'s: `tasks/jira-task` taken from a
/// path in a registry's source for `acme/jira-task`. Not Packagist: its search is a separate service
/// the failed lookup did not ask. Empty when searching fails.
fn same_skill_name(ctx: &Ctx, m: &Manifest, name: &str) -> Vec<String> {
    let short = name.rsplit('/').next().unwrap_or(name);
    let repos: Vec<_> = m.allowed_repositories().into_iter().filter(|r| !registry::is_packagist(r)).collect();
    let Ok(r) = ctx.registry() else { return Vec::new() };
    r.named_like(&repos, short, &m.policy.deny_packages, 3).into_iter().filter(|n| n != name && manifest::valid_package_name(n)).collect()
}

/// `skillcask add github:…` for `name` (see `github_spec_of`) when `m` takes that GitHub
/// repository and has no other entry of its name, which the command would turn into a GitHub one.
fn github_hint(m: &Manifest, name: &str, at: Option<&str>) -> Option<String> {
    let spec = github_spec_of(name, at)?;
    let repo = spec["github:".len()..].split('@').next().unwrap_or_default();
    let allowed = m.check_source(&SkillReq { name: repo.to_string(), ..Default::default() }).is_ok();
    (allowed && m.skill(repo).is_none_or(|e| e.github.is_some())).then(|| format!("skillcask add {spec}"))
}

/// The `github:` spec for a GitHub repository written as a browser shows it,
/// `[http[s]://][www.]github.com/owner/repo[.git][/tree/<ref>][/…]`, or as `owner/repo[.git]` (any
/// case; one `.git` is dropped in both); `at` (the `@` part) wins over the `/tree/` ref, and is left out when the shell could
/// read it as more than a word. `None` for anything else, other hosts included: only a hint, the
/// spec is never rewritten.
fn github_spec_of(name: &str, at: Option<&str>) -> Option<String> {
    fn strip<'s>(s: &'s str, prefix: &str) -> Option<&'s str> {
        s.get(..prefix.len()).filter(|h| h.eq_ignore_ascii_case(prefix)).map(|_| &s[prefix.len()..])
    }
    let rest = strip(name, "https://").or_else(|| strip(name, "http://")).unwrap_or(name);
    let path = strip(rest, "github.com/").or_else(|| strip(rest, "www.github.com/"));
    let url = path.is_some();
    let path = path.unwrap_or(name).split(['?', '#']).next().unwrap_or_default();
    let mut parts = path.split('/');
    let (owner, repo) = (parts.next()?, parts.next()?);
    let more: Vec<&str> = parts.filter(|p| !p.is_empty()).collect();
    if !url && !more.is_empty() {
        return None;
    }
    let repo = repo.strip_suffix(".git").unwrap_or(repo);
    // What GitHub allows, checked before lowercasing: hosts and Composer vendors (`.`, `_`) are no owners.
    let owner_ok = (1..=39).contains(&owner.len())
        && !owner.starts_with('-')
        && !owner.ends_with('-')
        && !owner.contains("--")
        && owner.chars().all(|c| c.is_ascii_alphanumeric() || c == '-');
    if !owner_ok || repo.is_empty() || !repo.chars().all(|c| c.is_ascii_alphanumeric() || "-_.".contains(c)) {
        return None;
    }
    let repo_name = format!("{owner}/{repo}").to_lowercase();
    if !manifest::valid_package_name(&repo_name) {
        return None;
    }
    let tree = match more[..] {
        ["tree", r] => Some(r),
        _ => None,
    };
    let word = |a: &&str| !a.is_empty() && a.chars().all(|c| c.is_ascii_alphanumeric() || "._/^~+-".contains(c));
    let at = at.or(tree).filter(word);
    Some(format!("github:{repo_name}{}", at.map(|a| format!("@{a}")).unwrap_or_default()))
}

/// `owner/repo[/skill][@constraint-or-ref]`, the form skills.sh shows as `owner/repo/skill`.
fn add_github(ctx: &Ctx, m: &Manifest, spec: &str) -> Result<Planned> {
    let (path, at) = match spec.split_once('@') {
        Some((p, a)) => (p, Some(a.to_string())),
        None => (spec, None),
    };
    let mut parts = path.splitn(3, '/');
    let name = format!("{}/{}", parts.next().unwrap_or(""), parts.next().unwrap_or("")).to_lowercase();
    if !manifest::valid_package_name(&name) {
        bail!(MANIFEST, "{spec:?}: expected github:owner/repo[/skill][@version-or-ref]");
    }
    let skill: Vec<String> = parts.next().map(String::from).into_iter().collect();
    if let Some(s) = skill.iter().find(|s| !skill::valid_name(s)) {
        bail!(MANIFEST, "{s:?} is not a valid skill name ([a-z0-9][a-z0-9-]*)");
    }
    add_vcs(ctx, m, name, None, skill, at)
}

/// Whether `s` is a URL with a user-info part (`user:password@host`), or may be one: a `://` before
/// its first `@` in a string that does not parse as a URL.
fn has_userinfo(s: &str) -> bool {
    match url::Url::parse(s) {
        Ok(u) => !u.username().is_empty() || u.password().is_some(),
        Err(_) => s.split_once('@').is_some_and(|(before, _)| before.contains("://")),
    }
}

/// Refuses a spec of `add` or `info` (`github:` and `git:` ones included) that is, or whose `@`
/// part is, a URL with a user-info part, before anything splits it at `@`: the error quotes that
/// URL without it (`http::shown_url`), where the split would have quoted the user info.
fn refuse_userinfo(spec: &str) -> Result<()> {
    let spec = spec.strip_prefix("github:").or_else(|| spec.strip_prefix("git:")).unwrap_or(spec);
    let mut parts = std::iter::once(spec).chain(spec.match_indices('@').map(|(i, _)| &spec[i + 1..]));
    match parts.find(|p| has_userinfo(p)) {
        Some(url) => bail!(MANIFEST, "{}: no user name or password in a URL; put tokens in auth.json", crate::http::shown_url(url)),
        None => Ok(()),
    }
}

/// `https://host/owner/repo[.git][@constraint-or-ref]` as (URL, `@` part, entry name `owner/repo`).
fn git_spec(spec: &str) -> Result<(String, Option<String>, String)> {
    // `@` cannot be userinfo: `refuse_userinfo` has refused credentials in the URL.
    let (url, at) = match spec.rsplit_once('@').filter(|(u, _)| u.len() > "https://".len()) {
        Some((u, a)) => (u, Some(a.to_string())),
        None => (spec, None),
    };
    let url = url.trim_end_matches('/');
    git::check_url(url).map_err(|e| Error::new(MANIFEST, e))?;
    let name = git::name_of(url).ok_or_else(|| {
        Error::new(MANIFEST, format!("{url:?}: owner/repo of the URL is not a valid package name (vendor/name, lowercase)"))
    })?;
    Ok((url.to_string(), at, name))
}

/// `https://host/owner/repo[.git][@constraint-or-ref]`; the entry is named `owner/repo`.
fn add_git(ctx: &Ctx, m: &Manifest, spec: &str) -> Result<Planned> {
    let (url, at, name) = git_spec(spec)?;
    let url = url.as_str();
    if let Some(e) = m.skill(&name).filter(|e| e.git.as_deref() != Some(url)) {
        let had = e.git.as_deref().map_or("another source", |_| "another git URL");
        bail!(MANIFEST, "{name} is already in {} from {had}; remove it first", manifest::FILE);
    }
    add_vcs(ctx, m, name, Some(url.to_string()), Vec::new(), at)
}

/// Adds a GitHub (`git` = `None`) or plain git entry. `skills`: the skills to select, none for
/// the entry's current selection.
fn add_vcs(ctx: &Ctx, m: &Manifest, name: String, git: Option<String>, skills: Vec<String>, at: Option<String>) -> Result<Planned> {
    let must_have = skills.clone();
    let probe = SkillReq { name: name.clone(), git: git.clone(), ..Default::default() };
    m.check_source(&probe)?;
    let existing = m.skill(&name).filter(|e| e.github.is_some()).cloned();
    let skills = match (skills.is_empty(), existing.as_ref().map(|e| e.skills.clone())) {
        (true, have) => have.flatten(),
        // Already installs every skill of the repository.
        (false, Some(None)) => None,
        (false, Some(Some(mut have))) => {
            have.extend(skills.into_iter().filter(|s| !have.contains(s)).collect::<Vec<_>>());
            Some(have)
        }
        (false, None) => Some(skills),
    };
    let (given, mode) = match (at, &existing) {
        (Some(a), _) => {
            let mode = if Constraint::parse(&a).is_ok() { GitHub::Tags } else { GitHub::Ref };
            (Some(a), mode)
        }
        (None, Some(e)) => (Some(e.constraint.clone()), e.github.expect("filtered to GitHub entries")),
        (None, None) if github::versions(ctx.http()?, &probe)?.is_empty() => (None, GitHub::Ref),
        (None, None) => (None, GitHub::Tags),
    };
    let any = if mode == GitHub::Tags { "*" } else { manifest::DEFAULT_REF };
    let rename = existing.map(|e| e.rename).unwrap_or_default();
    let mut req = SkillReq {
        name,
        constraint: given.clone().unwrap_or_else(|| any.into()),
        skills,
        github: Some(mode),
        git,
        rename,
        ..Default::default()
    };
    if given.is_some() {
        manifest::check_constraint(&req, &m.policy).map_err(|e| Error::new(MANIFEST, format!("{}: {e}", req.name)))?;
    }
    let c = github::resolve(ctx.http()?, &req, m.min_release_age(&github::repository_of(&req)), Timestamp::now())?;
    if given.is_none() {
        req.constraint = match (mode, m.policy.allow_ranges) {
            (GitHub::Tags, allow_ranges) => default_constraint(&c, allow_ranges),
            (GitHub::Ref, true) => manifest::DEFAULT_REF.into(),
            (GitHub::Ref, false) => c.dist.reference.clone().expect("GitHub candidates carry their sha"),
        };
    }
    let repo = github::repository_of(&req);
    Ok(Planned { req, repo, c, must_have })
}

/// Locks, checks and installs `plans` (of `m`) together: one failure writes nothing.
fn finish_add(ctx: &Ctx, m: &Manifest, plans: &[Planned]) -> Result<()> {
    let mut prepared = HashMap::new();
    let mut lock = Lock::load(&ctx.s.config)?;
    let old = lock.clone();
    // skills.toml is written only after the checks pass; the prompt still needs to see the entries.
    let mut view = m.clone();
    for Planned { req, repo, c, must_have } in plans {
        let pkg = ctx.lock_candidate(m, req, repo, c, None, &mut prepared)?;
        scan_new(&prepared[&pkg.name], &pkg, Some(&m.policy))?;
        let have: Vec<&str> = pkg.skills.iter().map(|k| k.from.as_deref().unwrap_or(&k.name)).collect();
        if let Some(s) = must_have.iter().find(|s| !have.contains(&s.as_str())) {
            bail!(MANIFEST, "{}: no skill {s:?} in {} (it has: {})", req.name, c.version, have.join(", "));
        }
        lock.upsert(pkg);
        view.skills.retain(|r| r.name != req.name);
        view.skills.push(req.clone());
    }
    let names: BTreeSet<String> = plans.iter().map(|p| p.req.name.clone()).collect();
    let mut moved = Vec::new();
    if ctx.adopt {
        for n in &names {
            moved.extend(adopt(&ctx.s, &view, &lock, n).inspect_err(|_| unadopt(&moved))?);
        }
    }
    let checked = (|| -> Result<_> {
        let mut skip = drifted(m, &old);
        skip.retain(|n| !names.contains(n));
        let mut newcomers = names.clone();
        let report = settle_deps(ctx, &view, &mut lock, &mut prepared, &mut newcomers, &skip)?;
        let changed = ctx.settle_conflicts(&view, &mut lock, &old, &prepared, &newcomers, true)?;
        let reqs: Vec<SkillReq> =
            plans.iter().map(|p| changed.iter().find(|r| r.name == p.req.name).cloned().unwrap_or_else(|| p.req.clone())).collect();
        ctx.preflight(&view, &lock, &old)?;
        Ok((report, reqs))
    })();
    let (report, reqs) = checked.inspect_err(|_| unadopt(&moved))?;

    for req in &reqs {
        manifest::write_skill(&ctx.s.config, ctx.s.global, req)?;
    }
    ctx.save_lock(&lock, &old)?;
    for (req, p) in reqs.iter().zip(plans) {
        let same =
            moved.is_empty() && m.skill(&req.name) == Some(req) && old.get(&req.name).is_some_and(|l| Some(l) == lock.get(&req.name));
        crate::ui::done(if same { "unchanged" } else { "added" }, format!("{} = {:?} ({})", req.name, req.constraint, p.c.version));
    }
    for r in report {
        say(&r);
    }
    ctx.materialize(&Manifest::load(&ctx.s.config, ctx.s.global)?, &lock, &old, prepared)
}

/// `add --adopt --all` (D47): adopts every `not managed` skill with a source recorded by
/// `npx skills`, one `add` per repository; a failed repository does not stop the others.
pub fn adopt_all(ctx: &Ctx) -> Result<()> {
    if !ctx.s.global {
        bail!(MANIFEST, "--adopt applies only with --global");
    }
    let m = ctx.manifest_or_default()?;
    let lock = Lock::load(&ctx.s.config)?;
    let mut repos: BTreeMap<String, Vec<String>> = BTreeMap::new();
    let mut unknown = Vec::new();
    for (n, src) in not_managed(&ctx.s, &m, &lock)? {
        // npx_sources records `github:owner/repo/skill`, the skill named as it is installed.
        match src.as_deref().and_then(|s| s.strip_prefix("github:")).and_then(|s| s.rsplit_once('/')) {
            Some((repo, skill)) => repos.entry(repo.to_lowercase()).or_default().push(skill.to_string()),
            None => unknown.push(ui::printable(&n)),
        }
    }
    let (mut failed, mut modified) = (0, 0);
    for (repo, skills) in repos {
        let one = || -> Result<()> {
            let m = ctx.manifest_or_default()?;
            let p = add_vcs(ctx, &m, repo, None, skills, None)?;
            finish_add(ctx, &m, &[p])
        };
        if let Err(e) = one() {
            // A reader pairs the first `error:` with the first `hint:` line, so only the first failure has one
            // of its own, and a refusal for modified skills (D76) while there is no other failure before it.
            if failed == 0 || (e.code == MODIFIED && modified == failed) {
                ui::error(&e.msg, e.hint.as_deref());
            } else {
                ui::error(e.line(), None);
            }
            failed += 1;
            modified += usize::from(e.code == MODIFIED);
        }
    }
    if !unknown.is_empty() {
        ui::wrapped(&format!("{} skill(s) kept, no source recorded:", unknown.len()), &unknown);
        ui::note("add one with skillcask -g add --adopt github:owner/repo/skill");
    }
    if failed > 0 {
        // Exit 6 only when `--force` alone lets every repository through (D76).
        bail!(if modified == failed { MODIFIED } else { MANIFEST }, "{failed} repository(ies) could not be adopted");
    }
    Ok(())
}

pub fn remove(ctx: &Ctx, names: &[String]) -> Result<()> {
    let m = Manifest::load(&ctx.s.config, ctx.s.global)?;
    let mut lock = Lock::load(&ctx.s.config)?;
    let old = lock.clone();
    let w = deps::wanted(&m, &lock)?;
    for n in names {
        if m.skill(n).is_none() && lock.get(n).is_none() {
            bail!(MANIFEST, "{n} is not in {} or {}", manifest::FILE, crate::lock::FILE);
        }
        if m.skill(n).is_none() && w.by.contains_key(n) {
            bail!(MANIFEST, "{n} is a dependency; remove what requires it{}", required_by(&w, n));
        }
    }
    let mut view = m.clone();
    view.skills.retain(|r| !names.contains(&r.name));
    let mut prepared = HashMap::new();
    let mut skip = drifted(&m, &old);
    skip.retain(|n| !names.contains(n));
    settle_deps(ctx, &view, &mut lock, &mut prepared, &mut BTreeSet::new(), &skip)?;
    let still = deps::wanted(&view, &lock)?;
    for n in names.iter().filter(|n| lock.get(n).is_some()) {
        crate::ui::done("kept", format!("{n} as a dependency{}", required_by(&still, n)));
    }
    ctx.preflight(&view, &lock, &old)?;
    manifest::remove_skills(&ctx.s.config, ctx.s.global, names)?;
    ctx.save_lock(&lock, &old)?;
    ctx.materialize(&Manifest::load(&ctx.s.config, ctx.s.global)?, &lock, &old, prepared)
}

pub fn install(ctx: &Ctx, frozen: bool) -> Result<()> {
    let mut m = Manifest::load(&ctx.s.config, ctx.s.global)?;
    let mut lock = Lock::load(&ctx.s.config)?;
    let old = lock.clone();
    let (_, _, why) = reconcile(&m, &deps::wanted(&m, &lock)?.reqs, &lock);
    let filled = !frozen && fill_new_keys(&m, &mut lock);
    let mut prepared = HashMap::new();
    if !why.is_empty() {
        if frozen {
            return Err(Error::new(
                MANIFEST,
                format!("skills.lock is out of date with skills.toml (frozen install):\n  {}", why.join("\n  ")),
            )
            .hint("run skillcask install locally and commit skills.lock"));
        }
        let mut newcomers = BTreeSet::new();
        let report = settle_deps(ctx, &m, &mut lock, &mut prepared, &mut newcomers, &BTreeSet::new())?;
        m = settle_and_save(ctx, m, &mut lock, &old, &prepared, &newcomers)?;
        for r in report {
            say(&r);
        }
    }
    ctx.materialize(&m, &lock, &old, prepared)?;
    if filled && why.is_empty() {
        lock.save(&ctx.s.config)?;
    }
    // D46: with nothing to install a person saw no output at all and took it for a hang or a bug.
    if !crate::ui::agent() {
        println!("{} {} skill(s) match skills.lock", ui::out(ui::Color::Green, "✓"), lock.skills().count());
    }
    Ok(())
}

/// Adds `selected` and `ref` to entries of a lock written before those keys existed.
fn fill_new_keys(m: &Manifest, lock: &mut Lock) -> bool {
    let mut filled = false;
    for p in &mut lock.packages {
        let Some(req) = m.skill(&p.name).filter(|r| drift(m, r, Some(p)).is_none()) else { continue };
        if p.selected.is_none()
            && let Some(sel) = &req.skills
        {
            let mut sel = sel.clone();
            sel.sort();
            p.selected = Some(sel);
            filled = true;
        }
        if p.git_ref.is_none()
            && let Some(g) = req.github
        {
            p.git_ref = Some(g == GitHub::Ref);
            filled = true;
        }
    }
    filled
}

/// `diff`: print what changes in each updated or added package before writing the lock.
pub fn update(ctx: &Ctx, names: &[String], diff: bool) -> Result<()> {
    let m = Manifest::load(&ctx.s.config, ctx.s.global)?;
    let mut lock = Lock::load(&ctx.s.config)?;
    let old = lock.clone();
    let w = deps::wanted(&m, &old)?;
    for n in names {
        if !w.reqs.iter().any(|r| r.name == *n) {
            bail!(MANIFEST, "{n} is not in {} and no locked package requires it", manifest::FILE);
        }
    }
    let mut prepared = HashMap::new();
    let mut newcomers = BTreeSet::new();
    let mut report = Vec::new();
    let skip: BTreeSet<String> =
        drifted(&m, &old).into_iter().filter(|n| m.skill(n).is_some() && !names.contains(n) && old.get(n).is_some()).collect();
    // Entries not locked yet are resolved too, so the lock is complete afterwards.
    for req in w.reqs.iter().filter(|r| names.is_empty() || names.contains(&r.name) || old.get(&r.name).is_none()) {
        newcomers.insert(req.name.clone());
        let new = ctx.resolve(&m, req, old.get(&req.name), &mut prepared)?;
        match old.get(&req.name) {
            Some(o) if o.version == new.version && o.dist_sha256 == new.dist_sha256 => {}
            Some(o) if o.version == new.version => crate::ui::warn(format!(
                "{} {}: same version, other content (a moved tag or a republished version); review it with `skillcask update --diff`",
                new.name, new.version
            )),
            Some(o) => report.push(format!("updated {} {} -> {}", new.name, o.version, new.version)),
            None => report.push(format!("locked {} {}", new.name, new.version)),
        }
        lock.upsert(new);
    }
    report.extend(settle_deps(ctx, &m, &mut lock, &mut prepared, &mut newcomers, &skip)?);
    for n in &skip {
        let req = deps::wanted(&m, &lock)?.reqs.into_iter().find(|r| r.name == *n).expect("skip holds manifest entries");
        if let Some(why) = drift(&m, &req, lock.get(n)) {
            crate::ui::warn(format!("{n}: {why}; `skillcask install` updates its lock entry"));
        }
    }
    // Before the lock is written, so a diff that cannot be shown changes nothing.
    for n in newcomers.iter().filter(|_| diff) {
        let o = old.get(n);
        if let (Some(p), Some(f)) = (lock.get(n), prepared.get(n))
            && o.is_none_or(|o| o.dist_sha256 != p.dist_sha256)
        {
            // Resolving already warned about invisible Unicode in every file.
            ctx.show_diff(&m, o, p, f, false)?;
        }
    }
    let m = settle_and_save(ctx, m, &mut lock, &old, &prepared, &newcomers)?;
    for r in report {
        say(&r);
    }
    ctx.materialize(&m, &lock, &old, prepared)
}

/// Prompts for renames, then saves skills.toml and skills.lock only if no conflict is left.
fn settle_and_save(
    ctx: &Ctx,
    m: Manifest,
    lock: &mut Lock,
    old: &Lock,
    prepared: &HashMap<String, Fetched>,
    newcomers: &BTreeSet<String>,
) -> Result<Manifest> {
    let changed = ctx.settle_conflicts(&m, lock, old, prepared, newcomers, false)?;
    ctx.preflight(&m, lock, old)?;
    for r in &changed {
        manifest::write_skill(&ctx.s.config, ctx.s.global, r)?;
    }
    ctx.save_lock(lock, old)?;
    if changed.is_empty() { Ok(m) } else { Manifest::load(&ctx.s.config, ctx.s.global) }
}

/// `strict`: exit 1 when `update` would lock a newer version of a manifest entry. A package that
/// cannot be checked is an error on its row and exit 1; when none could be, there is no report (D77).
pub fn outdated(ctx: &Ctx, strict: bool, json: bool) -> Result<()> {
    let m = Manifest::load(&ctx.s.config, ctx.s.global)?;
    let lock = Lock::load(&ctx.s.config)?;
    // Only --strict needs what `update` resolves, and fails as `update` would on a conflict.
    let w = if strict { deps::wanted(&m, &lock)?.reqs } else { Vec::new() };
    // An unreadable auth.json concerns no single package.
    ctx.registry()?;
    let now = Timestamp::now();
    let (mut rows, mut behind) = (Vec::new(), Vec::new());
    for req in &m.skills {
        let p = lock.get(&req.name);
        let mut row = OutdatedRow::new(req, p);
        // What `update` resolves: the constraint with those of requirers added.
        let eff = strict.then(|| w.iter().find(|r| r.name == req.name).unwrap_or(req));
        match row.check(ctx, &m, req, eff, p, now) {
            Ok(newer) => behind.extend(newer),
            Err(e) => row.error = Some(e),
        }
        rows.push(row);
    }
    let failed: Vec<(&str, &Error)> = rows.iter().filter_map(|r| Some((r.package.as_str(), r.error.as_ref()?))).collect();
    if !failed.is_empty() && failed.len() == rows.len() {
        return Err(nothing_checked(&failed));
    }
    if json {
        let opt = |s: &String| if s.is_empty() || s == "-" { Value::Null } else { Value::from(s.as_str()) };
        let error = |e: &Error| json!({ "code": e.code, "message": skill::shown(&e.msg), "hint": e.hint.as_deref().map(skill::shown) });
        let packages: Vec<Value> = rows
            .iter()
            .map(|r| {
                json!({ "package": r.package, "locked": opt(&r.locked), "within": opt(&r.within), "latest": opt(&r.latest), "note": opt(&r.note),
                    "locked-released": json_time(r.times.locked), "within-released": json_time(r.times.within), "latest-released": json_time(r.times.latest), "eligible": json_time(r.times.eligible),
                    "error": r.error.as_ref().map(error) })
            })
            .collect();
        print_json(&json!({ "packages": packages, "behind": behind }));
    } else {
        let head = ["package", "locked", "within constraint", "latest", "note"].map(String::from);
        let table: Vec<[String; 5]> = std::iter::once(head).chain(rows.iter().map(OutdatedRow::cells)).collect();
        ui::table(&table, |_, _| None);
    }
    // A reader pairs the first `error:` with the first `hint:` line, so only the first failure has one of its
    // own (D78).
    for (i, (package, e)) in failed.iter().enumerate() {
        if i == 0 {
            ui::error(led_by(package, &e.msg), e.hint.as_deref());
        } else {
            ui::error(led_by(package, &e.line()), None);
        }
    }
    let newer = (!behind.is_empty()).then(|| {
        let msg = format!("{} package(s) have a newer version within their constraint: {}", behind.len(), behind.join(", "));
        Error::new(MANIFEST, msg).hint("run skillcask update")
    });
    if failed.is_empty() {
        return newer.map_or(Ok(()), Err);
    }
    if let Some(e) = newer {
        ui::error(e.line(), None);
    }
    bail!(MANIFEST, "{} of {} package(s) could not be checked", failed.len(), rows.len())
}

/// `msg` led by the package it is about, unless it already is.
pub fn led_by(package: &str, msg: &str) -> String {
    let in_name = |c: char| c.is_ascii_alphanumeric() || "-_./".contains(c);
    match msg.strip_prefix(package) {
        Some(rest) if !rest.starts_with(in_name) => msg.to_string(),
        _ => format!("{package}: {msg}"),
    }
}

/// The error of a report in which every package failed: the first one, as if it had ended the
/// command, so an offline run stays exit 3 and a missing token exit 2; exit 1 when the codes differ.
/// Before it come, as warnings, the failures with another cause and that nothing could be checked.
fn nothing_checked(failed: &[(&str, &Error)]) -> Error {
    // Requests that fail alike at one server differ in the path of the URL that leads the message; one that
    // was not sent repeats the failure of another. The next step counts too: it depends on what was asked (D78).
    let cause = |e: &Error| {
        let msg = e.msg.split_once(crate::http::NOT_ASKED).map_or(e.msg.as_str(), |(_, failure)| failure);
        match msg.split_once(": ").and_then(|(u, why)| Some((url::Url::parse(u).ok()?, why))) {
            Some((u, why)) if u.has_host() => (Some(u.origin()), why.to_string(), e.hint.clone()),
            _ => (None, msg.to_string(), e.hint.clone()),
        }
    };
    let first = failed[0].1;
    let mut seen = vec![cause(first)];
    for (package, e) in &failed[1..] {
        let c = cause(e);
        if !seen.contains(&c) {
            ui::warn(led_by(package, &e.line()));
            seen.push(c);
        }
    }
    // The error names one package or URL, which alone reads as one bad package.
    if failed.len() > 1 {
        ui::warn(format!("none of {} package(s) could be checked", failed.len()));
    }
    let code = if failed.iter().all(|(_, e)| e.code == first.code) { first.code } else { MANIFEST };
    Error { code, ..first.clone() }
}

/// Release times of a row's versions, and when a `within` still in its cooldown becomes eligible.
#[derive(Default)]
struct Times {
    locked: Option<Timestamp>,
    within: Option<Timestamp>,
    latest: Option<Timestamp>,
    eligible: Option<Timestamp>,
}

/// One package of the `outdated` report; `-` for a version that is absent or not known.
struct OutdatedRow {
    package: String,
    locked: String,
    within: String,
    latest: String,
    note: String,
    times: Times,
    /// Why the package could not be checked; what was read before the failure stays in the row.
    error: Option<Error>,
}

impl OutdatedRow {
    fn new(req: &SkillReq, p: Option<&Package>) -> OutdatedRow {
        let dash = || "-".to_string();
        OutdatedRow {
            package: req.name.clone(),
            locked: p.map_or_else(dash, |p| p.version.clone()),
            within: dash(),
            latest: dash(),
            note: String::new(),
            times: Times { locked: p.and_then(|p| p.released), ..Default::default() },
            error: None,
        }
    }

    /// Fills the row from the package's source. `eff` is what `update` resolves, given for
    /// `--strict` only: then returns the `behind` line when `update` would lock a newer version.
    fn check(
        &mut self,
        ctx: &Ctx,
        m: &Manifest,
        req: &SkillReq,
        eff: Option<&SkillReq>,
        p: Option<&Package>,
        now: Timestamp,
    ) -> Result<Option<String>> {
        let line = |p: &Package, c: &Candidate| format!("{} {} -> {}", req.name, p.version, c.version);
        let dash = |v: Option<String>| v.unwrap_or_else(|| "-".into());
        if req.github.is_some() {
            m.check_source(req)?;
            let (within, latest) = github::newest(ctx.http()?, req)?;
            (self.within, self.latest) = (dash(within), dash(latest));
            if let Some(p) = p.filter(|_| req.github == Some(GitHub::Tags)) {
                self.note = moved_tag(&github::versions(ctx.http()?, req)?, p).unwrap_or_default();
            }
            if !self.note.is_empty() {
                ui::warn(format!("{}: {}", req.name, self.note));
            }
            let (Some(eff), Some(p)) = (eff, p) else { return Ok(None) };
            return match ctx.candidate(m, eff, Some(p)) {
                Ok((_, c)) => Ok(newer(eff, p, &c).then(|| line(p, &c))),
                // Nothing for `update` to lock; any other failure leaves open whether there is.
                Err(e) if e.no_candidate => {
                    ui::warn(e.msg);
                    Ok(None)
                }
                Err(e) => Err(e),
            };
        }
        let (repo, cands) = find(ctx.registry()?, m, req, p)?;
        let age = m.min_release_age(&repo);
        let c = Constraint::parse(&req.constraint).map_err(|e| Error::new(MANIFEST, e))?;
        let (within, latest) = (registry::newest(&cands, Some(&c)), registry::newest(&cands, None));
        if let Some((w, t)) = within.and_then(|w| w.time.map(|t| (w, t)))
            && now.checked_sub(age).ok().is_none_or(|c| t > c)
        {
            let eligible = t.checked_add(age).unwrap_or(Timestamp::MAX);
            self.note = format!("{} eligible {}", w.version, eligible.round(jiff::Unit::Second).unwrap_or(eligible));
            self.times.eligible = Some(eligible);
        }
        (self.within, self.latest) = (dash(within.map(|c| c.version.clone())), dash(latest.map(|c| c.version.clone())));
        (self.times.within, self.times.latest) = (within.and_then(|c| c.time), latest.and_then(|c| c.time));
        let (Some(eff), Some(p)) = (eff, p) else { return Ok(None) };
        match registry::select(&cands, &req.name, &eff.constraint, age, now) {
            Ok(c) => Ok(newer(eff, p, &c).then(|| line(p, &c))),
            Err(e) if e.no_candidate => Ok(None),
            Err(e) => Err(e),
        }
    }

    /// The row of the text table.
    fn cells(&self) -> [String; 5] {
        let note = match (&self.error, self.note.as_str()) {
            (None, n) => n.to_string(),
            (Some(_), "") => "not checked".into(),
            (Some(_), n) => format!("{n}; not checked"),
        };
        [self.package.clone(), self.locked.clone(), self.within.clone(), self.latest.clone(), note]
    }
}

/// Why the locked tag no longer names the locked commit: it was moved (deleted and pushed again,
/// or force-pushed), so `update` would lock other content under the same version.
fn moved_tag(tags: &[Candidate], p: &Package) -> Option<String> {
    let now = tags.iter().find(|c| c.version == p.version)?.dist.reference.as_deref()?;
    let locked = p.dist.reference.as_deref().filter(|r| *r != now)?;
    Some(format!("tag {} moved from {} to {}", p.version, &locked[..12.min(locked.len())], &now[..12.min(now.len())]))
}

/// Whether `c` is newer than the locked `p`; a branch or commit entry compares commits.
fn newer(req: &SkillReq, p: &Package, c: &Candidate) -> bool {
    if req.github == Some(GitHub::Ref) {
        return c.dist.reference != p.dist.reference;
    }
    version::Version::parse(&p.version).is_none_or(|v| c.parsed > v)
}

pub fn status(ctx: &Ctx, json: bool) -> Result<()> {
    let m = Manifest::load(&ctx.s.config, ctx.s.global)?;
    let outer = crate::policy::outer()?;
    let skills_sh = outer.skills_sh;
    let lock = Lock::load(&ctx.s.config)?;
    let mut rows = vec![["package", "version", "skill", "state"].map(String::from)];
    let mut bad = 0;
    let mut row = |rows: &mut Vec<[String; 4]>, p: &str, v: &str, s: &str, state: &str| {
        if !healthy(state) {
            bad += 1;
        }
        // An agent pays for every row; it only needs the ones to act on.
        if json || !(ui::agent() && healthy(state)) {
            rows.push([p, v, s, state].map(String::from));
        }
    };
    let w = deps::wanted(&m, &lock)?;
    let mut via: BTreeMap<&str, Vec<&str>> = BTreeMap::new();
    for req in &w.reqs {
        let by: Vec<&str> =
            w.by.get(&req.name).filter(|_| m.skill(&req.name).is_none()).into_iter().flatten().map(|(r, _)| r.as_str()).collect();
        // `package` stays a valid name for callers to pass on; the requirers go in `via`.
        let label = req.name.clone();
        if !by.is_empty() {
            via.insert(&req.name, by);
        }
        let p = lock.get(&req.name);
        if let Some(why) = drift(&m, req, p) {
            row(&mut rows, &label, p.map_or("-", |p| &p.version), "-", &why);
            continue;
        }
        let Some(p) = p else { continue };
        for sk in &p.skills {
            let state = match tree_on_disk(&ctx.s, &sk.name, &[&sk.tree_sha256]) {
                None => "not installed",
                Some(h) if h != sk.tree_sha256 => "modified",
                Some(_) => "ok",
            };
            row(&mut rows, &label, &p.version, &sk.name, state);
        }
    }
    let mut providers: BTreeMap<&str, Vec<&str>> = BTreeMap::new();
    for (p, sk) in lock.skills() {
        providers.entry(&sk.name).or_default().push(&p.name);
    }
    for (n, ps) in providers.iter().filter(|(_, ps)| ps.len() > 1) {
        row(&mut rows, "-", "-", n, &format!("skill {n:?} is provided by both {}", ps.join(" and ")));
    }
    for p in lock.packages.iter().filter(|p| !w.reqs.iter().any(|r| r.name == p.name)) {
        row(&mut rows, &p.name, &p.version, "-", "not in skills.toml");
    }
    let locals = project::local_names(&ctx.s, &m.local)?;
    for h in hand_written(&ctx.s, &lock, &project::block_managed(&ctx.s)?, &locals)? {
        row(&mut rows, "-", "-", &h, "hand-written");
    }
    for l in &locals {
        let state = if project::link_state(&ctx.s, STORE, &m.local, l) == LinkState::Ok { "project" } else { "not linked" };
        row(&mut rows, "-", "-", l, state);
    }
    let unmanaged = not_managed(&ctx.s, &m, &lock)?;
    for n in unmanaged.keys() {
        row(&mut rows, "-", "-", n, "not managed");
    }
    let skills = rows.iter().skip(1).filter(|r| r[3] == "ok").count();
    let modified = rows.iter().skip(1).any(|r| r[3] == "modified");
    if json {
        let opt = |s: &String| if s == "-" { Value::Null } else { Value::from(s.as_str()) };
        let entries: Vec<Value> = rows[1..]
            .iter()
            .map(|r| {
                let adopt = if r[3] == "not managed" { unmanaged.get(&r[2]).cloned().flatten() } else { None };
                json!({ "package": opt(&r[0]), "version": opt(&r[1]), "skill": opt(&r[2]), "state": r[3], "ok": healthy(&r[3]), "adopt": adopt, "via": via.get(r[0].as_str()), "released": json_time(lock.get(&r[0]).and_then(|p| p.released)) })
            })
            .collect();
        let policy: serde_json::Map<String, Value> =
            m.policy.effective.iter().map(|(k, (v, from))| (k.to_string(), json!({ "value": policy_value(v), "from": from }))).collect();
        let repositories: Vec<Value> = repositories(&m)
            .into_iter()
            .map(|(name, kind, url, allowed)| json!({ "name": name, "type": kind, "url": url, "allowed": allowed }))
            .collect();
        print_json(&json!({
            "ok": bad == 0,
            "entries": entries,
            "policy": policy,
            "targets": {
                "entries": m.target_entries,
                "from": m.targets_from,
                "dirs": m.targets,
                "local": (!ctx.s.global).then_some(&m.local),
                "agents": m.target_agents.iter().map(|a| json!({ "entry": a.entry, "dir": a.dir })).collect::<Vec<_>>(),
            },
            "repositories": repositories,
            "skills-sh": skills_sh,
        }));
        if bad > 0 {
            return Err(Error::new(MANIFEST, format!("{bad} problem(s)")).hint(status_hint(modified)));
        }
        return Ok(());
    }
    // A person gets the skills skillcask does not manage as one wrapped list after the table: as
    // rows they outnumbered the managed ones.
    let shown: Vec<[String; 5]> = rows
        .iter()
        .enumerate()
        .filter(|(i, r)| *i == 0 || r[3] != "not managed")
        .map(|(i, r)| {
            let by = via.get(r[0].as_str()).filter(|_| i > 0).map_or(String::new(), |b| format!("via {}", b.join(", ")));
            [r[0].clone(), r[1].clone(), r[2].clone(), r[3].clone(), by]
        })
        .collect();
    if shown.len() > 1 {
        // Only `ok` is green, so a column of other healthy states does not read as installed.
        ui::table(&shown, |i, c| match (i, c, healthy(c)) {
            (3, "ok", _) => Some(ui::Color::Green),
            (3, _, false) => Some(ui::Color::Red),
            _ => None,
        });
    }
    if !unmanaged.is_empty() && !ui::agent() {
        let names: Vec<String> = unmanaged.keys().map(|n| ui::printable(n)).collect();
        ui::wrapped(&format!("{} skill(s) not managed:", names.len()), &names);
        let dim = |s: &str| println!("{}", ui::out(ui::Color::Dim, s));
        dim("not managed: skillcask -g add --adopt <source> installs a package's skill in its place");
        dim("             skillcask -g add --adopt --all adopts every one with a recorded source");
    }
    // An agent learns the policy's origin from the error a blocked source raises, and the
    // sources from --json.
    if !ui::agent() {
        let dim = |s: String| println!("{}", ui::out(ui::Color::Dim, s));
        for (name, kind, url, allowed) in repositories(&m) {
            dim(format!("repository {name}: {kind} {url}{}", if allowed { "" } else { ", not in policy.allow-sources" }));
        }
        if !m.policy.packagist {
            dim("repository packagist: off (policy.packagist = false)".into());
        }
        if m.github.is_none() {
            dim(format!("repository github: off (github = false in {})", manifest::FILE));
        }
    }
    for (k, (v, from)) in m.policy.effective.iter().filter(|_| !ui::agent()) {
        println!("{}", ui::out(ui::Color::Dim, format!("policy.{k} = {v} ({from})")));
    }
    if !ui::agent() {
        let dirs = if m.targets.is_empty() { format!("{STORE} only") } else { m.targets.join(", ") };
        println!("{}", ui::out(ui::Color::Dim, format!("agents.targets = {:?} ({}): {dirs}", m.target_entries, m.targets_from)));
        let sh = skills_sh.map_or("not set".to_string(), |on| format!("= {on} ({})", outer.label(crate::policy::SKILLS_SH, false)));
        println!("{}", ui::out(ui::Color::Dim, format!("search.skills-sh {sh}")));
    }
    if bad > 0 {
        return Err(Error::new(MANIFEST, format!("{bad} problem(s)")).hint(status_hint(modified)));
    }
    if ui::agent() {
        println!("status: ok");
    } else {
        println!("{} {skills} skill(s) match skills.lock", ui::out(ui::Color::Green, "✓"));
    }
    Ok(())
}

/// (name, type, URL without credentials, allowed by `allow-sources`) of every source `m` may
/// resolve in: `[repositories]` with Packagist, GitHub, and the plain git entries.
fn repositories(m: &Manifest) -> Vec<(String, &'static str, String, bool)> {
    let shown = crate::http::shown_url;
    let mut out: Vec<_> = m.repositories.iter().map(|r| (r.name.clone(), "composer", shown(&r.url), m.allows(&r.url))).collect();
    if let Some(api) = &m.github {
        out.push(("github".into(), "github", shown(api), m.github_allowed()));
    }
    for (name, url) in m.skills.iter().filter_map(|r| Some((&r.name, r.git.as_ref()?))) {
        out.push((name.clone(), git::KIND, shown(url), m.allows(url)));
    }
    out
}

pub fn doctor(ctx: &Ctx, fix: bool, json: bool) -> Result<()> {
    let s = &ctx.s;
    let m = Manifest::load(&s.config, s.global)?;
    let lock = Lock::load(&s.config)?;
    for p in m.targets.iter().map(String::as_str).chain([STORE, ".gitignore"]) {
        project::no_symlink(s, p)?;
    }
    let locked = locked_names(&lock)?;
    let locals = project::local_names(s, &m.local)?;
    let old_managed = project::block_managed(s)?;
    let hand = hand_written(s, &lock, &old_managed, &locals)?;
    let mut open = Vec::new();
    let mut fixed = Vec::new();
    let mut passed = Vec::new();

    let mut copies = BTreeSet::new();
    let (mut links, before) = (0, open.len());
    for (at, source, n) in link_plan(&m, &locked, &hand, &locals) {
        links += 1;
        let state = project::link_state(s, &at, source, &n);
        let what = format!("{}: link {}", s.show(&format!("{at}/{n}")), format!("{state:?}").to_lowercase());
        if state != LinkState::Foreign && not_ours(s, &m, &at, &n, &state, &old_managed) {
            open.push(format!("{} exists and was not created by skillcask; move it away", s.show(&format!("{at}/{n}"))));
        } else if state != LinkState::Ok {
            if fix && s.root.join(source).join(&n).is_dir() && state != LinkState::Foreign {
                project::link(s, &at, source, &n)?;
                fixed.push(what);
            } else {
                open.push(what);
            }
        }
        let p = s.root.join(&at).join(&n);
        let is_copy = p.symlink_metadata().is_ok_and(|m| m.is_dir()) && p.join(project::COPY_MARKER).is_file();
        if !locked.contains_key(&n) && project::link_state(s, &at, source, &n) == LinkState::Ok && is_copy {
            copies.insert(format!("/{at}/{n}"));
        }
    }
    if open.len() == before {
        passed.push(format!("links: {links} ok"));
    }

    let dropped = dropped_links(s, &m, &project::read_block(s)?);
    if dropped.is_empty() {
        passed.push("targets: no links left in former target directories".to_string());
    } else {
        let what = format!(
            "links in directories that are no longer targets: {}",
            dropped.iter().map(|(d, n)| s.show(&format!("{d}/{n}"))).collect::<Vec<_>>().join(", ")
        );
        if fix {
            for (d, n) in &dropped {
                project::unlink(s, d, n)?;
            }
            fixed.push(what);
        } else {
            open.push(what);
        }
    }

    let managed: BTreeSet<String> = locked.keys().cloned().collect();
    let tracked = project::git_tracked(s, &managed_paths(&managed, &m.targets));
    if !tracked.is_empty() {
        let what = format!("managed paths committed to git: {}", tracked.join(", "));
        if fix {
            project::git_untrack(s, &tracked)?;
            fixed.push(what);
        } else {
            open.push(what);
        }
    } else {
        passed.push("git index: no managed paths committed".to_string());
    }

    let block_file = project::block_file(s);
    let lines = project::block_lines(&managed, &m.targets, &copies);
    if project::read_block(s)? != lines {
        let what = format!("{block_file}: stale managed block");
        if fix {
            project::write_block(s, &lines)?;
            fixed.push(what);
        } else {
            open.push(what);
        }
    } else {
        passed.push(format!("{block_file}: managed block up to date"));
    }

    let before = open.len();
    let (trees, modified) = trees_on_disk(s, &locked);
    let forceable = forceable(s, &modified);
    // The app reads these lines by their start (`"{}: modified ({}); {}"` and the one for `not installed`): a
    // test on its side holds the format strings to this spelling.
    for (n, (p, _)) in &locked {
        let shown = s.show(&format!("{STORE}/{n}"));
        if trees[n].is_none() {
            open.push(format!("{}: not installed ({}); run `skillcask install`", shown, p.name));
        } else if forceable.contains(n) {
            open.push(format!("{}: modified ({}); {}", shown, p.name, force_hint(s, n, &forceable)));
        } else if modified.contains(n) {
            let away = format!("not installed by skillcask on this machine: {AWAY}");
            open.push(format!("{}: modified ({}); {}", shown, p.name, away));
        }
    }
    if open.len() == before {
        passed.push(format!("installed: {} skill(s) match skills.lock", locked.len()));
    }

    let warnings = shadows(s, &m, with_hashes(&locked, &hand, &locals));
    if json {
        print_json(&json!({ "ok": open.is_empty(), "passed": passed, "problems": open, "fixed": fixed, "warnings": warnings }));
        if !open.is_empty() {
            return Err(Error::new(MANIFEST, format!("{} problem(s)", open.len())));
        }
        return Ok(());
    }
    // An agent gets the same items with a word instead of a symbol and no blank lines.
    let section = |items: &[String], mark: &str, word: &str, c: ui::Color| {
        for i in items {
            if ui::agent() {
                println!("{word}: {i}");
            } else {
                println!("  {} {i}", ui::out(c, mark));
            }
        }
    };
    // An agent pays for every `ok` line in tokens (D19), so only a person sees what passed.
    if !ui::agent() {
        section(&passed, "✓", "", ui::Color::Green);
    }
    section(&open, "✗", "problem", ui::Color::Red);
    section(&fixed, "✓", "fixed", ui::Color::Green);
    section(&warnings, "!", "warning", ui::Color::Yellow);
    if !open.is_empty() {
        let e = Error::new(MANIFEST, format!("{} problem(s)", open.len()));
        return Err(match (fix, s.global) {
            (true, _) => e,
            (false, true) => e.hint(format!("skillcask --global doctor --fix repairs links and {block_file}")),
            (false, false) => e.hint("skillcask doctor --fix repairs links and the gitignore block"),
        });
    }
    let summary = if fixed.is_empty() { "no problems found".to_string() } else { format!("fixed {} problem(s)", fixed.len()) };
    if ui::agent() {
        println!("doctor: {summary}");
    } else {
        println!("{} {summary}", ui::out(ui::Color::Green, "✓"));
    }
    Ok(())
}

struct Finding {
    rule: &'static str,
    /// Relative to the project root (the home directory with `--global`), `/`-separated.
    path: String,
    line: Option<usize>,
    message: String,
}

/// `(rule id, SARIF level, description)`; the rule ids are part of the output (D34).
const AUDIT_RULES: [(&str, &str, &str); 5] = [
    ("modified", "error", "Installed skill differs from skills.lock"),
    ("advisory", "error", "Locked version has a published security advisory (D55)"),
    ("abandoned", "warning", "Package is marked abandoned in its repository (D55)"),
    ("risky-pattern", "warning", "Line matches a risky pattern (D31)"),
    ("invisible-character", "warning", "Invisible or bidi control character (D23)"),
];

/// A skill directory `audit` reads: name, package and locked skill if locked, kind, path.
type OnDisk<'a> = (String, Option<&'a Package>, Option<&'a LockedSkill>, &'static str, String);

pub fn audit(ctx: &Ctx, json: bool, sarif: bool, advisories: bool) -> Result<()> {
    let s = &ctx.s;
    let m = Manifest::load(&s.config, s.global)?;
    let lock = Lock::load(&s.config)?;
    let locked = locked_names(&lock)?;
    let locals = project::local_names(s, &m.local)?;
    let hand = hand_written(s, &lock, &project::block_managed(s)?, &locals)?;
    let mut skills: Vec<OnDisk> =
        locked.iter().map(|(n, (p, sk))| (n.clone(), Some(*p), Some(*sk), "package", format!("{STORE}/{n}"))).collect();
    skills.extend(hand.iter().map(|n| (n.clone(), None, None, "hand-written", format!("{STORE}/{n}"))));
    skills.extend(locals.iter().map(|n| (n.clone(), None, None, "project", format!("{}/{n}", m.local))));

    let (trees, modified) = trees_on_disk(s, &locked);
    let forceable = forceable(s, &modified);
    let mut report = Vec::new();
    let mut findings = Vec::new();
    for (name, p, sk, kind, dir) in &skills {
        let mut found = Vec::new();
        let mut reach = skill::Reach::default();
        let abs = s.root.join(dir);
        if sk.is_some() {
            if trees[name].is_none() {
                found.push(Finding { rule: "modified", path: dir.clone(), line: None, message: "not installed".into() });
            } else if forceable.contains(name) {
                found.push(Finding {
                    rule: "modified",
                    path: dir.clone(),
                    line: None,
                    message: format!("modified after skillcask installed it; {}", force_hint(s, name, &forceable)),
                });
            } else if modified.contains(name) {
                found.push(Finding {
                    rule: "modified",
                    path: dir.clone(),
                    line: None,
                    message: format!("differs from skills.lock and was not installed by skillcask on this machine; {AWAY}"),
                });
            }
        }
        for e in skill::scan_dir(&abs).unwrap_or_default() {
            let path = format!("{dir}/{}", e.path);
            let bytes = std::fs::read(abs.join(&e.path)).ctx(&path)?;
            reach.add(&e.path, e.exec, &bytes);
            let Ok(text) = std::str::from_utf8(&bytes) else { continue };
            for (line, why) in skill::risky(&e.path, text) {
                found.push(Finding { rule: "risky-pattern", path: path.clone(), line: Some(line), message: why.into() });
            }
            for i in skill::invisible(text) {
                let message = format!("U+{:04X} {}", u32::from(i.ch), i.name);
                found.push(Finding { rule: "invisible-character", path: path.clone(), line: Some(i.line), message });
            }
        }
        report.push((name, *p, *kind, dir, reach, found.len()));
        findings.extend(found.into_iter().map(|f| (name.clone(), f)));
    }
    let checked = if advisories { advisory_findings(ctx, &m, &lock)? } else { AdvisoryCheck::default() };
    for (package, rule, message) in &checked.found {
        for (n, _) in locked.iter().filter(|(_, (p, _))| p.name == *package) {
            let path = format!("{STORE}/{n}");
            findings.push((n.clone(), Finding { rule, path, line: None, message: message.clone() }));
        }
    }
    for f in &checked.failed {
        ui::warn(format!("advisories could not be read: {f}"));
    }
    if !checked.unchecked.is_empty() && !json && !sarif {
        ui::note(format!("advisories not checked: {}", checked.unchecked.join(", ")));
    }

    let problems = findings.len() + checked.failed.len();
    if sarif {
        print_json(&sarif_log(&findings, &checked.failed));
    } else if json {
        let set = |b: &BTreeSet<String>| b.iter().map(|x| skill::shown(x)).collect::<Vec<_>>();
        let entries: Vec<Value> = report
            .iter()
            .map(|(name, p, kind, dir, r, _)| {
                let f: Vec<Value> = findings
                    .iter()
                    .filter(|(n, _)| n == *name)
                    .map(|(_, f)| json!({ "rule": f.rule, "path": skill::shown(&f.path), "line": f.line, "message": f.message }))
                    .collect();
                json!({
                    "skill": name, "kind": kind, "package": p.map(|p| &p.name), "version": p.map(|p| &p.version),
                    "path": skill::shown(dir), "findings": f, "commands": set(&r.commands), "network": set(&r.network),
                    "paths": set(&r.paths), "env": set(&r.env), "scripts": set(&r.scripts),
                })
            })
            .collect();
        let shown = advisories.then(|| json!({ "unchecked": checked.unchecked, "failed": checked.failed }));
        print_json(&json!({ "ok": problems == 0, "skills": entries, "advisories": shown }));
    } else {
        for (name, p, kind, _, r, _) in &report {
            let from = p.map_or(kind.to_string(), |p| format!("{} {}", p.name, p.version));
            let head = format!("{} ({from})", skill::shown(name));
            if ui::agent() && r.is_empty() && !findings.iter().any(|(n, _)| n == *name) {
                continue;
            }
            println!("{}", if ui::agent() { head } else { ui::out(ui::Color::Cyan, head) });
            for (_, f) in findings.iter().filter(|(n, _)| n == *name) {
                let at = f.line.map_or(s.show(&f.path), |l| format!("{}:{l}", s.show(&f.path)));
                let error = AUDIT_RULES.iter().any(|r| r.0 == f.rule && r.1 == "error");
                let (mark, c) = if error { ("✗", ui::Color::Red) } else { ("!", ui::Color::Yellow) };
                println!("  {} {}: {}", ui::out(c, mark), skill::shown(&at), f.message);
            }
            for (label, set) in
                [("commands", &r.commands), ("network", &r.network), ("paths", &r.paths), ("env", &r.env), ("scripts", &r.scripts)]
            {
                if !set.is_empty() {
                    let list = set.iter().map(|x| skill::shown(x)).collect::<Vec<_>>().join(", ");
                    println!("  {label}: {list}");
                }
            }
        }
        let summary = format!("{} skill(s), {problems} finding(s)", report.len());
        if ui::agent() {
            println!("audit: {summary}");
        } else {
            let (mark, c) = if problems == 0 { ("✓", ui::Color::Green) } else { ("✗", ui::Color::Red) };
            println!("{} {summary}", ui::out(c, mark));
        }
    }
    if problems > 0 {
        return Err(Error::new(MANIFEST, format!("{problems} finding(s)")));
    }
    Ok(())
}

/// What `audit --advisories` found (D55). `found`: `(package, rule, message)` for each advisory that
/// affects a locked version and each package its repository marks abandoned; `unchecked`: packages
/// no source publishes advisories for, or whose repository no longer serves them; `failed`: sources
/// that could not be read.
#[derive(Default)]
struct AdvisoryCheck {
    found: Vec<(String, &'static str, String)>,
    unchecked: Vec<String>,
    failed: Vec<String>,
}

fn advisory_findings(ctx: &Ctx, m: &Manifest, lock: &Lock) -> Result<AdvisoryCheck> {
    let (http, reg) = (ctx.http()?, ctx.registry()?);
    let repos = m.allowed_repositories();
    let github_repos = format!("{}/repos/", github::api());
    let mut out = AdvisoryCheck::default();
    let found = |list: &[registry::Advisory], p: &Package, out: &mut AdvisoryCheck| {
        let pinned = (p.git_ref == Some(true)).then_some(p.released);
        for a in list.iter().filter(|a| a.package == p.name && a.affects(&p.version, pinned)) {
            out.found.push((p.name.clone(), "advisory", format!("{} {}: {}", p.name, p.version, a.describe())));
        }
    };
    let mut composer: Vec<(&Repository, Vec<&Package>)> = Vec::new();
    for p in &lock.packages {
        if m.refuses(&p.repository).is_some() || p.dist.kind == git::KIND || m.check_name(&p.name).is_err() {
            out.unchecked.push(p.name.clone());
        } else if p.repository.starts_with(&github_repos) {
            if !m.github_allowed() {
                out.unchecked.push(p.name.clone());
                continue;
            }
            match github::advisories(http, &p.repository, &p.name) {
                Ok(Some(list)) => found(&list, p, &mut out),
                Ok(None) => out.unchecked.push(p.name.clone()),
                Err(e) => out.failed.push(format!("{}: {}", p.name, e.line())),
            }
        } else if let Some(r) = repos.iter().find(|r| r.url == p.repository) {
            match composer.iter_mut().find(|(x, _)| x.url == r.url) {
                Some((_, ps)) => ps.push(p),
                None => composer.push((r, vec![p])),
            }
        } else {
            out.unchecked.push(p.name.clone());
        }
    }
    for (r, ps) in composer {
        let names: Vec<&str> = ps.iter().map(|p| p.name.as_str()).collect();
        match reg.advisories(r, &names) {
            Ok(Some(list)) => ps.iter().for_each(|p| found(&list, p, &mut out)),
            Ok(None) => out.unchecked.extend(names.iter().map(|n| n.to_string())),
            Err(e) => {
                // An unreadable root would fail every package again.
                let prefix = format!("repository {}: ", r.name);
                let line = e.line();
                out.failed.push(format!("{prefix}{}", line.strip_prefix(&prefix).unwrap_or(&line)));
                continue;
            }
        }
        for p in ps {
            match reg.versions(r, &p.name) {
                Ok(Some(c)) => out.found.extend(registry::abandoned(&c).map(|msg| (p.name.clone(), "abandoned", msg))),
                Ok(None) => {
                    ui::note(format!("{}: no longer in repository {}", p.name, r.name));
                    out.unchecked.push(p.name.clone());
                }
                Err(e) => out.failed.push(format!("{}: {}", p.name, e.line())),
            }
        }
    }
    Ok(out)
}

/// `text` with a path under `home` written as `~`: a SARIF log is uploaded, and the home directory
/// names the user. A path in a message follows a space, unlike the path of a URL.
fn without_home(text: &str, home: Option<&Path>) -> String {
    let home = home.map(|h| h.display().to_string()).unwrap_or_default();
    let home = home.trim_end_matches(['/', '\\']);
    if home.is_empty() {
        return text.to_string();
    }
    ['/', '\\'].iter().fold(text.to_string(), |t, sep| t.replace(&format!(" {home}{sep}"), &format!(" ~{sep}")))
}

/// SARIF 2.1.0, which GitHub code scanning and GitLab read; one result per finding.
/// `failed`: sources `--advisories` could not read, as tool execution notifications.
fn sarif_log(findings: &[(String, Finding)], failed: &[String]) -> Value {
    let home = crate::scope::home();
    let shown = |f: &String| format!("advisories could not be read: {}", without_home(f, home.as_deref()));
    let rules: Vec<Value> = AUDIT_RULES
        .iter()
        .map(|(id, level, text)| json!({ "id": id, "shortDescription": { "text": text }, "defaultConfiguration": { "level": level } }))
        .collect();
    let results: Vec<Value> = findings
        .iter()
        .map(|(name, f)| {
            let level = AUDIT_RULES.iter().find(|r| r.0 == f.rule).map_or("warning", |r| r.1);
            let mut location = json!({ "artifactLocation": { "uri": f.path } });
            if let Some(l) = f.line {
                location["region"] = json!({ "startLine": l });
            }
            json!({
                "ruleId": f.rule,
                "level": level,
                "message": { "text": format!("{}: {}", skill::shown(name), f.message) },
                "locations": [{ "physicalLocation": location }],
            })
        })
        .collect();
    json!({
        "$schema": "https://json.schemastore.org/sarif-2.1.0.json",
        "version": "2.1.0",
        "runs": [{
            "tool": { "driver": {
                "name": "skillcask",
                "version": env!("CARGO_PKG_VERSION"),
                "informationUri": "https://github.com/GetResponse/skillcask",
                "rules": rules,
            } },
            "results": results,
            "invocations": [{
                "executionSuccessful": failed.is_empty(),
                "toolExecutionNotifications": failed.iter().map(|f| json!({ "level": "error", "message": { "text": shown(f) } })).collect::<Vec<_>>(),
            }],
        }],
    })
}

/// `skills_sh`: `--skills-sh` / `--no-skills-sh`, else `[search] skills-sh` of `config.toml`,
/// else asked once in a terminal (D42). Without a query it only saves the choice.
pub fn search(ctx: &Ctx, query: Option<&str>, json: bool, skills_sh: Option<bool>, remember: bool) -> Result<()> {
    let mut setting = crate::policy::outer()?.skills_sh;
    if let Some(on) = skills_sh.filter(|_| remember) {
        let path = crate::policy::remember_skills_sh(on)?;
        ui::note(format!("saved [search] skills-sh = {on} in {}", path.display()));
        setting = Some(on);
    }
    let Some(query) = query else { return Ok(()) };
    let m = ctx.manifest_or_default()?;
    if setting.is_none() && skills_sh.is_none() && ctx.interactive && !json && !ui::agent() {
        eprint!("Also search skills.sh? It receives your query. [y/N] ");
        let mut line = String::new();
        if std::io::stdin().read_line(&mut line)? == 0 {
            eprintln!();
        } else {
            let on = matches!(line.trim(), "y" | "Y" | "yes");
            let path = crate::policy::remember_skills_sh(on)?;
            ui::note(format!(
                "saved [search] skills-sh = {on} in {}; change it with --skills-sh/--no-skills-sh --remember",
                path.display()
            ));
            setting = Some(on);
        }
    }
    let results = ctx.registry()?.search(&m.allowed_repositories(), query, &m.policy.deny_packages)?;
    let mut found = Vec::new();
    if skills_sh.or(setting).unwrap_or(false) {
        if !m.github_allowed() {
            if skills_sh == Some(true) {
                ui::note("skills.sh not searched: its skills are on GitHub, which this project's policy or [repositories] does not allow");
            }
        } else {
            match registry::search_skills_sh(ctx.http()?, query) {
                Ok(f) => found = f,
                Err(e) => ui::warn(format!("skills.sh: {}", e.line())),
            }
            // A GitHub URL prefix in allow-sources admits only some owners.
            found.retain(|(n, _)| {
                let repo = n["github:".len()..].rsplit_once('/').map_or("", |(r, _)| r);
                m.check_github(repo).is_ok() && m.check_name(repo).is_ok()
            });
        }
    }
    if json {
        let mut list: Vec<Value> = results
            .iter()
            .map(|h| {
                let requires: serde_json::Map<String, Value> =
                    h.requires.iter().map(|(k, v)| (skill::shown(k), Value::String(skill::shown(v)))).collect();
                json!({ "name": skill::shown(&h.name), "description": skill::shown(&h.description), "source": skill::shown(&h.source),
                    "installs": null, "skills": h.skills, "requires": requires })
            })
            .collect();
        list.extend(
            found.iter().map(
                |(n, i)| json!({ "name": n, "description": null, "source": "skills.sh", "installs": i, "skills": null, "requires": {} }),
            ),
        );
        print_json(&json!({ "results": list, "skills-sh": setting }));
        return Ok(());
    }
    if results.is_empty() && found.is_empty() {
        println!("no skill packages match {query:?}");
        if registry::fewer_words_may_match(query, &m.allowed_repositories()) {
            ui::note("outside Packagist a package must match every word; try fewer words");
        }
    }
    let agent = ui::agent();
    let mut rows: Vec<(String, String)> = results
        .iter()
        .map(|h| {
            let mut marks = Vec::new();
            if let Some(n) = h.skills.filter(|n| *n > 1) {
                marks.push(format!("[{n} skills]"));
            }
            if !h.requires.is_empty() {
                marks.push(format!("[+{} packages]", h.requires.len()));
            }
            // An agent picks a skill by its "Use when…", a person scans a list.
            let d = match &h.matched {
                _ if agent => h.description.clone(),
                Some(at) => excerpt(&h.description, at),
                None => first_sentence(&h.description),
            };
            (ui::printable(&h.name), ui::printable(&marks.into_iter().chain([d]).filter(|s| !s.is_empty()).collect::<Vec<_>>().join(" ")))
        })
        .collect();
    rows.extend(found.iter().map(|(n, i)| {
        let installs = i.map_or(String::new(), |i| format!("{i} installs, "));
        (n.clone(), format!("{installs}from skills.sh"))
    }));
    let width = rows.iter().map(|(n, _)| n.chars().count()).max().unwrap_or(0);
    for (n, d) in rows {
        if agent {
            println!("{n}\t{d}");
        } else {
            println!("{n:width$}  {}", ui::out(ui::Color::Dim, d));
        }
    }
    Ok(())
}

/// Where each sentence ends, its period included: at a period before whitespace, unless the word before it
/// has another one inside ("e.g.", "SKILL.md").
fn sentence_ends(d: &str) -> impl Iterator<Item = usize> {
    let word = |i: usize| d[..i].rsplit(char::is_whitespace).next().unwrap_or("");
    d.match_indices('.').filter(move |&(i, _)| d[i + 1..].starts_with(char::is_whitespace) && !word(i).contains('.')).map(|(i, _)| i + 1)
}

/// Trimmed, at most `max` characters.
fn shorten(d: &str, max: usize) -> String {
    let d = d.trim();
    if d.chars().count() > max { format!("{}…", d.chars().take(max - 1).collect::<String>()) } else { d.to_string() }
}

fn first_sentence(d: &str) -> String {
    shorten(&d[..sentence_ends(d).next().unwrap_or(d.len())], 100)
}

/// The most characters from the start of an excerpt that begins inside a sentence to the end of its match.
const LEAD: usize = 60;

/// Up to the end of the sentence that has `matched`, from the first place that shows it whole: the start,
/// its sentence, the earliest word within `LEAD` of its end, itself, cut if it is longer than the row.
/// At most 100 characters, the leading `…` included (D79).
fn excerpt(d: &str, matched: &Range<usize>) -> String {
    let end = sentence_ends(d).find(|end| *end >= matched.end).unwrap_or(d.len());
    let from = |at: usize| if d[..at].trim().is_empty() { shorten(&d[..end], 100) } else { format!("…{}", shorten(&d[at..end], 99)) };
    let sentence = sentence_ends(d).take_while(|end| *end <= matched.start).last().unwrap_or(0);
    let whole = |at: &usize| from(*at).contains(d[*at..matched.end].trim_start());
    let near = |at: &usize| d[*at..matched.end].chars().count() <= LEAD;
    let words = d[..matched.start].rmatch_indices(char::is_whitespace).map(|(i, space)| i + space.len());
    from([0, sentence].into_iter().find(whole).or_else(|| words.take_while(near).last()).unwrap_or(matched.start))
}

/// `package`: one locked package, else every manifest entry `update` would move. `to`: the newest
/// version matching it instead, with no cooldown.
pub fn diff(ctx: &Ctx, package: Option<&str>, to: Option<&str>) -> Result<()> {
    if to.is_some() && package.is_none() {
        bail!(MANIFEST, "--to needs a package");
    }
    let m = Manifest::load(&ctx.s.config, ctx.s.global)?;
    let lock = Lock::load(&ctx.s.config)?;
    let w = deps::wanted(&m, &lock)?;
    let mut queue: std::collections::VecDeque<SkillReq> = match package {
        Some(n) => [w
            .reqs
            .iter()
            .find(|r| r.name == n)
            .cloned()
            .ok_or_else(|| Error::new(MANIFEST, format!("{n} is not in {} and no locked package requires it", manifest::FILE)))?]
        .into(),
        None => w.reqs.iter().filter(|r| m.skill(&r.name).is_some()).cloned().collect(),
    };
    let mut seen: BTreeSet<String> = queue.iter().map(|r| r.name.clone()).collect();
    // The lock as `update` would leave it, to find the dependencies new versions add.
    let mut after = lock.clone();
    let mut shown = 0;
    while let Some(req) = queue.pop_front() {
        let old = lock.get(&req.name);
        let named = package == Some(req.name.as_str());
        let found = match to.filter(|_| named) {
            Some(v) => ctx.candidate_at(&m, &req, old, v),
            None => ctx.candidate(&m, &req, old),
        };
        let (repo, c) = match found {
            Ok(x) => x,
            Err(e) if !named && e.code == MANIFEST => {
                ui::warn(e.msg);
                continue;
            }
            Err(e) => return Err(e),
        };
        if !(named && to.is_some()) && old.is_some_and(|o| !newer(&req, o, &c)) {
            continue;
        }
        let mut prepared = HashMap::new();
        let new = ctx.lock_candidate(&m, &req, &repo, &c, None, &mut prepared)?;
        ctx.show_diff(&m, old, &new, &prepared[&new.name], true)?;
        shown += 1;
        after.upsert(new);
        for r in deps::wanted(&m, &after)?.reqs {
            if after.get(&r.name).is_none() && seen.insert(r.name.clone()) {
                queue.push_back(r);
            }
        }
    }
    if shown == 0 {
        println!("no newer versions within the constraints");
    }
    Ok(())
}

/// D39: what `install` changes when `base` (an older lock) becomes skills.lock, for review.
pub fn diff_from(ctx: &Ctx, base: &Path, package: Option<&str>) -> Result<()> {
    let m = Manifest::load(&ctx.s.config, ctx.s.global)?;
    let lock = Lock::load(&ctx.s.config)?;
    // `-`: `git show origin/main:skills.lock | skillcask diff --from -`, with no temp file.
    let text = if base == Path::new("-") {
        std::io::read_to_string(std::io::stdin()).ctx("stdin")?
    } else {
        std::fs::read_to_string(base).ctx(base.display())?
    };
    let old = crate::lock::parse(&text).ctx(base.display())?;
    if let Some(n) = package
        && lock.get(n).is_none()
        && old.get(n).is_none()
    {
        bail!(MANIFEST, "{n} is in neither {} nor {}", crate::lock::FILE, base.display());
    }
    let wanted = |n: &str| package.is_none_or(|p| p == n);
    let mut shown = 0;
    for new in lock.packages.iter().filter(|p| wanted(&p.name)) {
        let before = old.get(&new.name);
        if before.is_some_and(|b| b.dist_sha256 == new.dist_sha256 && b.skills == new.skills) {
            continue;
        }
        // The lock under review chooses the URL; the policy decides whether it is fetched at all.
        let f = ctx.fetch_locked(&m, new)?;
        // Shows what `install` would place, or fails where `install` would.
        for sk in &new.skills {
            let mut files = f.skill_files(&new.name, sk.from.as_ref().unwrap_or(&sk.name), &sk.path)?;
            if sk.from.is_some() {
                files = f.renamed_files(files, &sk.path, &sk.name)?.0;
            }
            let got = skill::tree_hash(&files);
            if got != sk.tree_sha256 {
                bail!(
                    HASH,
                    "{} {}: skill {} has tree-sha256 {got}, skills.lock expects {}",
                    new.name,
                    new.version,
                    sk.name,
                    sk.tree_sha256
                );
            }
        }
        ctx.show_diff(&m, before, new, &f, true)?;
        shown += 1;
    }
    for gone in old.packages.iter().filter(|p| wanted(&p.name) && lock.get(&p.name).is_none()) {
        println!("{}", ui::out(ui::Color::Cyan, skill::shown(&format!("{} {} (removed)", gone.name, gone.version))));
        shown += 1;
    }
    if shown == 0 {
        println!("no changes between the locks");
    }
    Ok(())
}

/// A package's skills, versions and registry metadata (`vendor/name[@constraint]` or
/// `github:owner/repo[@version-or-ref]`), or which package installs a skill (its name).
pub fn info(ctx: &Ctx, target: &str, json: bool) -> Result<()> {
    refuse_userinfo(target)?;
    let m = ctx.manifest_or_default()?;
    let lock = Lock::load(&ctx.s.config)?;
    let url = target.strip_prefix("git:").map(git_spec).transpose()?;
    let (spec, gh) = target.strip_prefix("github:").map_or((target, false), |r| (r, true));
    let (name, at) = match &url {
        Some((_, at, name)) => (name.as_str(), at.as_deref()),
        None => spec.split_once('@').map_or((spec, None), |(n, a)| (n, Some(a))),
    };
    if url.is_none() && !gh && !name.contains('/') {
        return why_skill(ctx, &m, &lock, name, json);
    }
    let name = if gh { name.to_lowercase() } else { name.to_string() };
    if !manifest::valid_package_name(&name) {
        bail!(MANIFEST, "{name:?} is not a valid package name (vendor/name, lowercase)");
    }
    // An entry of that name from another source says nothing about this URL.
    let existing = m.skill(&name).filter(|e| url.as_ref().is_none_or(|(u, ..)| e.git.as_ref() == Some(u)));
    let gh = gh || url.is_some() || existing.is_some_and(|e| e.github.is_some());
    let locked = lock.get(&name).filter(|_| at.is_none() && (url.is_none() || existing.is_some()));
    let (repo, c, versions, released, abandoned) = if gh {
        let git = url.as_ref().map(|(u, ..)| u.clone()).or_else(|| existing.and_then(|e| e.git.clone()));
        let probe = SkillReq { name: name.clone(), git: git.clone(), ..Default::default() };
        m.check_source(&probe)?;
        let tags = github::versions(ctx.http()?, &probe)?;
        let versions: Vec<String> = tags.iter().map(|t| t.version.clone()).collect();
        let req = match (at, existing) {
            (Some(_), _) => SkillReq { name: name.clone(), github: Some(GitHub::Tags), git, ..Default::default() },
            (None, Some(e)) => e.clone(),
            (None, None) if tags.is_empty() => SkillReq {
                name: name.clone(),
                constraint: manifest::DEFAULT_REF.into(),
                github: Some(GitHub::Ref),
                git: probe.git.clone(),
                ..Default::default()
            },
            (None, None) => SkillReq { name: name.clone(), constraint: "*".into(), github: Some(GitHub::Tags), git, ..Default::default() },
        };
        let (repo, c) = match (at, locked) {
            (Some(a), _) => ctx.candidate_at(&m, &req, None, a)?,
            (None, Some(p)) => (github::repository_of(&req), locked_candidate(p)),
            (None, None) => ctx.candidate(&m, &req, None)?,
        };
        // Dating any other tag costs a request (D67); a ref resolves to a sha, not in `versions`.
        let released = c.time.filter(|_| versions.contains(&c.version)).map(|t| (c.version.clone(), json_time(Some(t))));
        (repo, c, versions, released.into_iter().collect(), None)
    } else {
        let probe = existing.cloned().unwrap_or_else(|| SkillReq { name: name.clone(), ..Default::default() });
        let (repo, cands) = find(ctx.registry()?, &m, &probe, locked)?;
        let now = Timestamp::now();
        let c = match (at, locked) {
            (Some(a), _) => registry::select(&cands, &name, a, SignedDuration::ZERO, now)?,
            (None, Some(p)) => match cands.iter().find(|c| c.version == p.version) {
                Some(c) => Candidate { dist: p.dist.clone(), dist_shasum: None, ..c.clone() },
                None => locked_candidate(p),
            },
            (None, None) => registry::select(&cands, &name, existing.map_or("*", |e| &e.constraint), m.min_release_age(&repo), now)?,
        };
        let versions = cands.iter().map(|c| c.version.clone()).collect();
        let released = cands.iter().filter_map(|c| c.time.map(|t| (c.version.clone(), json_time(Some(t))))).collect();
        (repo, c, versions, released, cands.first().and_then(|c| c.abandoned.clone()))
    };
    let req = SkillReq { name: name.clone(), github: gh.then_some(GitHub::Tags), ..Default::default() };
    // The locked version's skills are the lock's, whatever its metadata says now.
    let (pkg, f) = match locked {
        Some(p) => (p.clone(), ctx.fetch_locked(&m, p)?),
        None => {
            let mut prepared = HashMap::new();
            let pkg = ctx.lock_candidate(&m, &req, &repo, &c, None, &mut prepared)?;
            let f = prepared.remove(&name).expect("lock_candidate prepares it");
            // `info` writes nothing, so it only warns.
            scan_new(&f, &pkg, None)?;
            (pkg, f)
        }
    };

    if json {
        let source = match url.as_ref().map(|(u, ..)| u).or(existing.and_then(|e| e.git.as_ref())) {
            Some(_) => "git",
            None if gh => "github",
            None => "composer",
        };
        let abandoned = match abandoned {
            Some(Some(r)) if manifest::valid_package_name(&r) => Value::from(r),
            Some(_) => Value::Bool(true),
            None => Value::Null,
        };
        let skills: Vec<Value> = pkg
            .skills
            .iter()
            .map(|sk| {
                let d = skill::frontmatter(&skill_md_of(&f.dir.path().join(&sk.path))).remove("description");
                json!({ "name": sk.name, "description": d.map(|d| skill::shown(&d)) })
            })
            .collect();
        print_json(&json!({
            "package": name,
            "source": source,
            "repository": crate::http::shown_url(&repo.url),
            "version": c.version,
            "locked": locked.is_some(),
            "description": c.description.as_deref().map(skill::shown),
            "license": c.license,
            "abandoned": abandoned,
            "versions": versions,
            "versions-released": Value::Object(released),
            "requires": pkg.requires,
            "skills": skills,
            "why": why(&m, &deps::wanted(&m, &lock)?, &lock, &name),
        }));
        return Ok(());
    }
    let line = |s: String| println!("{}", skill::shown(&s));
    let title = format!("{}{name} {}", if gh { "github:" } else { "" }, c.version);
    line(if locked.is_some() { format!("{title} (locked)") } else { title });
    if let Some(d) = &c.description {
        line(format!("description: {d}"));
    }
    if !c.license.is_empty() {
        line(format!("license: {}", c.license.join(", ")));
    }
    match abandoned {
        Some(Some(r)) if manifest::valid_package_name(&r) => line(format!("abandoned: use {r} instead")),
        Some(_) => line("abandoned: yes".into()),
        None => {}
    }
    const SHOWN: usize = 20;
    if !versions.is_empty() {
        let more = if versions.len() > SHOWN { format!(" and {} more", versions.len() - SHOWN) } else { String::new() };
        line(format!("versions: {}{more}", versions.iter().take(SHOWN).cloned().collect::<Vec<_>>().join(", ")));
    }
    if !pkg.requires.is_empty() {
        line(format!("requires: {}", pkg.requires.iter().map(|(k, v)| format!("{k} {v}")).collect::<Vec<_>>().join(", ")));
    }
    line("skills:".into());
    for sk in &pkg.skills {
        match skill::frontmatter(&skill_md_of(&f.dir.path().join(&sk.path))).remove("description") {
            Some(d) => line(format!("  {}: {d}", sk.name)),
            None => line(format!("  {}", sk.name)),
        }
    }
    for l in why(&m, &deps::wanted(&m, &lock)?, &lock, &name) {
        line(l);
    }
    Ok(())
}

/// Which package installs skill `name`, and the manifest entries that bring that package in.
fn why_skill(ctx: &Ctx, m: &Manifest, lock: &Lock, name: &str, json: bool) -> Result<()> {
    let line = |s: String| println!("{}", skill::shown(&s));
    if json {
        let locals = project::local_names(&ctx.s, &m.local)?;
        let doc = if let Some((p, sk)) = lock.skills().find(|(_, sk)| sk.name == name) {
            json!({ "skill": name, "kind": "package", "package": p.name, "version": p.version, "released": json_time(p.released), "from": sk.from, "path": format!("{STORE}/{name}"), "why": why(m, &deps::wanted(m, lock)?, lock, &p.name) })
        } else if locals.contains(name) {
            json!({ "skill": name, "kind": "project", "path": format!("{}/{name}", m.local), "released": null })
        } else if hand_written(&ctx.s, lock, &project::block_managed(&ctx.s)?, &locals)?.contains(name) {
            json!({ "skill": name, "kind": "hand-written", "path": format!("{STORE}/{name}"), "released": null })
        } else {
            bail!(MANIFEST, "no installed skill {name:?}; info takes an installed skill name, vendor/name or github:owner/repo");
        };
        print_json(&doc);
        return Ok(());
    }
    if let Some((p, sk)) = lock.skills().find(|(_, sk)| sk.name == name) {
        line(match &sk.from {
            Some(from) => format!("{name}: skill {from} of {} {}, renamed", p.name, p.version),
            None => format!("{name}: skill of {} {}", p.name, p.version),
        });
        for l in why(m, &deps::wanted(m, lock)?, lock, &p.name) {
            line(l);
        }
        return Ok(());
    }
    let locals = project::local_names(&ctx.s, &m.local)?;
    if locals.contains(name) {
        line(format!("{name}: project skill in {}/{name}", m.local));
    } else if hand_written(&ctx.s, lock, &project::block_managed(&ctx.s)?, &locals)?.contains(name) {
        line(format!("{name}: in {}, not installed by skillcask", ctx.s.show(&format!("{STORE}/{name}"))));
    } else {
        bail!(MANIFEST, "no installed skill {name:?}; info takes an installed skill name, vendor/name or github:owner/repo");
    }
    Ok(())
}

/// Why `pkg` is locked: its manifest entry, or the packages requiring it, up to their entries.
fn why(m: &Manifest, w: &deps::Wanted, lock: &Lock, pkg: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut queue = std::collections::VecDeque::from([pkg.to_string()]);
    let mut seen = BTreeSet::new();
    while let Some(n) = queue.pop_front() {
        if !seen.insert(n.clone()) {
            continue;
        }
        if let Some(r) = m.skill(&n) {
            out.push(format!("{n}: in {} as {:?}", manifest::FILE, r.constraint));
        }
        match w.by.get(&n) {
            Some(by) => {
                out.push(format!("{n}: required by {}", by.iter().map(|(r, c)| format!("{r} ({c})")).collect::<Vec<_>>().join(", ")));
                queue.extend(by.iter().map(|(r, _)| r.clone()));
            }
            None if m.skill(&n).is_none() && lock.get(&n).is_some() => {
                out.push(format!("{n}: in {} only; nothing in {} requires it", crate::lock::FILE, manifest::FILE))
            }
            None => {}
        }
    }
    out
}

/// `--json` output (D32): one compact document per command on stdout; warnings stay on stderr.
/// Levels below each given directory `projects` looks at: deep enough for `~/src/org/repo`
/// layouts, shallow enough that a scan of a home directory ends in seconds.
const PROJECT_DEPTH: usize = 6;

pub fn projects(dirs: &[std::path::PathBuf], json: bool) -> Result<()> {
    let roots = if dirs.is_empty() { vec![std::path::PathBuf::from(".")] } else { dirs.to_vec() };
    let mut found = Vec::new();
    for r in &roots {
        // Not canonicalize: on Windows it returns \\?\ paths nobody can paste.
        let root = std::path::absolute(r).ctx(r.display())?;
        if !root.is_dir() {
            bail!(crate::error::IO, "{}: not a directory", r.display());
        }
        project::find_projects(&root, PROJECT_DEPTH, &mut found);
    }
    found.sort();
    found.dedup();
    if json {
        print_json(&json!({ "projects": found.iter().map(|p| json!({ "path": p })).collect::<Vec<_>>() }));
    } else if found.is_empty() {
        ui::note("no skills.toml found");
    } else {
        found.iter().for_each(|p| println!("{}", p.display()));
    }
    Ok(())
}

fn print_json(v: &Value) {
    println!("{v}");
}

/// A release time as `--json` prints it (D67): RFC 3339 UTC to the second, `null` when unknown.
fn json_time(t: Option<Timestamp>) -> Value {
    t.map_or(Value::Null, |t| Value::from(t.round(jiff::Unit::Second).unwrap_or(t).to_string()))
}

pub fn policy_value(v: &crate::policy::Value) -> Value {
    match v {
        crate::policy::Value::Age(a) => Value::from(crate::manifest::Age(*a).to_string()),
        crate::policy::Value::Bool(b) => Value::Bool(*b),
        crate::policy::Value::List(l) => Value::from(l.iter().map(|s| crate::http::shown_url(s)).collect::<Vec<_>>()),
    }
}

/// A report line such as `updated a/b 1.0.0 -> 1.1.0`, its first word as the verb.
fn say(line: &str) {
    let (verb, rest) = line.split_once(' ').unwrap_or((line, ""));
    ui::done(verb, rest);
}

/// `status` states that are not problems.
fn healthy(state: &str) -> bool {
    matches!(state, "ok" | "hand-written" | "project" | "not managed")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_sarif_text_does_not_name_the_home_directory() {
        let home = |t: &str, h: &str| without_home(t, Some(Path::new(h)));
        assert_eq!(home("from /Users/al/x/auth.json; in /Users/al/y", "/Users/al"), "from ~/x/auth.json; in ~/y");
        assert_eq!(home(r"from C:\Users\al\auth.json", r"C:\Users\al"), r"from ~\auth.json");
        for (text, h) in [("in /Users/alice/x", "/Users/al"), ("https://h/root/x", "/root"), ("in /x", "/"), ("in /x", "")] {
            assert_eq!(home(text, h), text);
        }
    }

    #[test]
    fn first_sentence_skips_abbreviations_and_caps_length() {
        assert_eq!(first_sentence("Upgrade React (e.g. 18 to 19). Then more."), "Upgrade React (e.g. 18 to 19).");
        assert_eq!(first_sentence("No period"), "No period");
        assert_eq!(first_sentence("Reviews code.\nUse when…"), "Reviews code.");
        assert_eq!(first_sentence("Reads\nSKILL.md (e.g.\tyours).\r\nThen more."), "Reads\nSKILL.md (e.g.\tyours).");
        assert_eq!(first_sentence(&"x".repeat(150)).chars().count(), 100);
    }

    fn excerpt_of(d: &str, word: &str) -> String {
        let start = d.find(word).unwrap();
        excerpt(d, &(start..start + word.len()))
    }

    #[test]
    fn an_excerpt_shows_the_whole_match_in_100_characters() {
        let of = excerpt_of;
        let fill = |n: usize| "é".repeat(n);
        // From the start while the match is visible, to the end of the sentence the match ends in.
        assert_eq!(of("  Uses tf. More.", "tf"), "Uses tf.");
        assert_eq!(of("Intro. Upgrades (e.g. tf) safely. More.", "tf"), "Intro. Upgrades (e.g. tf) safely.");
        assert_eq!(
            of("Fetch, then pull. Request a review from a colleague. More.", "pull. Request"),
            "Fetch, then pull. Request a review from a colleague."
        );
        // A line break ends a sentence as a space does.
        assert_eq!(of("Uses tf.\nMore.", "tf"), "Uses tf.");
        assert_eq!(of(&format!("{}.\nIntro.\n\nUses tf.\tMore.", fill(100)), "tf"), "…Uses tf.");
        // Nothing is cut at exactly 100 characters.
        let d = format!("{} tf", fill(97));
        assert_eq!(of(&d, "tf"), d);
        // `…` and 98 characters and `…`: from its sentence as long as the match fits.
        let d = |n: usize| format!("{}. {} tf {}", fill(100), fill(n), fill(100));
        assert_eq!(of(&d(95), "tf"), format!("…{} tf…", fill(95)));
        assert_eq!(of(&d(96), "tf"), format!("…tf {}…", fill(95)));
        // Else with the words before it, 60 characters to the end of the match.
        assert_eq!(
            of(
                "Writes, formats, validates and documents the modules of your infrastructure so that it works with every provider that is supported by Terraform. More.",
                "Terraform"
            ),
            "…it works with every provider that is supported by Terraform."
        );
        assert_eq!(of(&format!("{} {} tf", fill(99), fill(57)), "tf"), format!("…{} tf", fill(57)));
        assert_eq!(of(&format!("{} {} tf", fill(99), fill(58)), "tf"), "…tf");
        assert_eq!(of(&format!("{} (tf) and more", fill(97)), "tf"), "…(tf) and more");
    }

    #[test]
    fn an_excerpt_cuts_a_match_longer_than_the_row() {
        let long = "é".repeat(150);
        assert_eq!(excerpt_of(&long, &long), format!("{}…", "é".repeat(99)));
        assert_eq!(excerpt_of(&format!("Intro. {long}"), &long), format!("…{}…", "é".repeat(98)));
    }

    #[test]
    fn specs_with_user_info_are_refused_without_quoting_it() {
        for spec in [
            "https://placeholder-user:placeholder-pass@github.com/acme/tools",
            "https://placeholder-user:placeholder-pass@github.com/acme/tools@v1",
            "https://placeholder-user@example.com/acme/tools",
            "HTTPS://placeholder-user:placeholder-pass@example.com/acme/tools?x=1",
            "https:placeholder-user:placeholder-pass@github.com/acme/tools",
            "https://placeholder-user:placeholder/pass@example.com/acme/tools",
            "github:https://placeholder-user:placeholder-pass@github.com/acme/tools",
            "git:https://placeholder-user:placeholder-pass@example.com/acme/tools@v1",
            "acme/tools@https://placeholder-user:placeholder-pass@example.com",
        ] {
            let e = refuse_userinfo(spec).expect_err(spec);
            assert!(!e.msg.contains("placeholder"), "{spec}: {}", e.msg);
            assert!(e.msg.contains("no user name or password in a URL"), "{spec}: {}", e.msg);
        }
        for spec in [
            "acme/tools",
            "acme/tools@^1.0",
            "https://github.com/acme/tools",
            "https://github.com/acme/tools@v1",
            "https://github.com/acme/tools/tree/main@v1",
            "git@github.com:acme/tools.git",
            "github:acme/tools@main",
            "git:https://example.com/acme/tools@v1",
            "tools",
        ] {
            assert!(refuse_userinfo(spec).is_ok(), "{spec}");
        }
    }

    #[test]
    fn github_spec_of_reads_what_a_browser_shows() {
        let (too_long, longest) = (format!("{}/tools", "a".repeat(40)), format!("{}/tools", "a".repeat(39)));
        let longest_spec = format!("github:{longest}");
        for (input, at, want) in [
            ("https://github.com/Acme/Tools", None, Some("github:acme/tools")),
            ("https://github.com/acme/tools/", None, Some("github:acme/tools")),
            ("https://github.com/acme/tools.git", None, Some("github:acme/tools")),
            ("http://www.github.com/acme/tools", None, Some("github:acme/tools")),
            ("github.com/acme/tools", None, Some("github:acme/tools")),
            ("https://github.com/acme/tools/tree/v2", None, Some("github:acme/tools@v2")),
            ("https://github.com/acme/tools/tree/main/skills/one", None, Some("github:acme/tools")),
            ("https://github.com/acme/tools/tree/v2", Some("^1.0"), Some("github:acme/tools@^1.0")),
            ("https://github.com/acme/tools?tab=readme#top", None, Some("github:acme/tools")),
            ("Acme/Agent-Tools", None, Some("github:acme/agent-tools")),
            ("acme/tools", Some("main"), Some("github:acme/tools@main")),
            ("https://github.com/acme", None, None),
            ("https://gitlab.com/acme/tools", None, None),
            ("gitlab.com/acme/tools", None, None),
            ("https://notgithub.com/acme/tools", None, None),
            ("acme/tools/one", None, None),
            ("tools", None, None),
            // Hosts and Composer vendors are no GitHub owners, also when they case-fold to one.
            ("gitlab.com/acme", None, None),
            ("GitLab.com/Acme", None, None),
            ("gist.github.com/abc", None, None),
            ("raw.githubusercontent.com/o", None, None),
            ("vendor_x/pkg", None, None),
            ("\u{212A}elvin/tools", None, None),
            ("-acme/tools", None, None),
            ("acme-/tools", None, None),
            ("ac--me/tools", None, None),
            (too_long.as_str(), None, None),
            (longest.as_str(), None, Some(longest_spec.as_str())),
            // What the shell would read as more than a word is left out.
            ("acme/tools", Some(">=1.0"), Some("github:acme/tools")),
            ("acme/tools", Some("1.*"), Some("github:acme/tools")),
            ("acme/tools", Some("^1.0"), Some("github:acme/tools@^1.0")),
            ("https://github.com/acme/tools/tree/$(id)", None, Some("github:acme/tools")),
            ("https://github.com/acme/tools/tree/feature%2Fx", None, Some("github:acme/tools")),
            ("https://github.com/acme/tools/tree/", None, Some("github:acme/tools")),
            ("https://github.com/acme/tools/tree/feature/x", None, Some("github:acme/tools")),
            ("https://github.com/acme/tools/issues/5", None, Some("github:acme/tools")),
            ("https://github.com/acme/tools/pull/3", None, Some("github:acme/tools")),
            ("https://github.com/acme/tools/blob/main/x", None, Some("github:acme/tools")),
            // What `plan_add` passes after splitting at the first `@`.
            ("git", Some("github.com:acme/tools.git"), None),
            ("github.com/acme", None, None),
            ("github.com.evil.example/acme/tools", None, None),
            ("evilgithub.com/acme/tools", None, None),
            ("https://user:secret", Some("github.com/acme/tools"), None),
            ("HTTPS://GitHub.com/acme/tools", None, Some("github:acme/tools")),
            ("Http://WWW.github.com/acme/tools", None, Some("github:acme/tools")),
            ("acme/tools.git", None, Some("github:acme/tools")),
            ("acme/tools.git.git", None, Some("github:acme/tools.git")),
        ] {
            assert_eq!(github_spec_of(input, at).as_deref(), want, "{input}");
        }
    }

    #[test]
    fn json_time_rounds_to_the_second() {
        let t: Timestamp = "2026-11-05T11:48:50.6Z".parse().unwrap();
        assert_eq!(json_time(Some(t)), json!("2026-11-05T11:48:51Z"));
        assert_eq!(json_time(None), Value::Null);
    }

    #[test]
    fn suggestion_and_answers() {
        let taken: BTreeSet<String> = ["code-review".into(), "mattpocock-taken".into()].into();
        assert_eq!(suggest("mattpocock/skills", "code-review", &taken).as_deref(), Some("mattpocock-code-review"));
        assert_eq!(suggest("my_org.x/skills", "a", &taken).as_deref(), Some("my-org-x-a"));
        assert_eq!(suggest("mattpocock/skills", "taken", &taken), None);
        let s = Some("mp-x");
        assert_eq!(answer("", s, &taken), Answer::Use("mp-x".into()));
        assert_eq!(answer("Y", s, &taken), Answer::Use("mp-x".into()));
        assert_eq!(answer("n", s, &taken), Answer::Decline);
        assert_eq!(answer("mine", s, &taken), Answer::Use("mine".into()));
        assert!(matches!(answer("", None, &taken), Answer::Retry(_)));
        assert!(matches!(answer("Bad Name", s, &taken), Answer::Retry(_)));
        assert!(matches!(answer("code-review", s, &taken), Answer::Retry(_)));

        let c = Conflict {
            package: "acme/a".into(),
            upstream: "one".into(),
            msg: "skill \"one\" is provided by both x and acme/a".into(),
            rename: true,
            modified: false,
        };
        assert_eq!(question(&c.msg, &c.package), c.msg);
        assert_eq!(question("one: ~/.claude/skills/one shadows", "acme/a"), "one: ~/.claude/skills/one shadows (acme/a)");
        let renames = BTreeMap::from([("a".to_string(), "x".to_string())]);
        assert!(
            hint(&c, &taken, Some(&renames)).ends_with("rename = { a = \"x\", one = \"acme-one\" }"),
            "{}",
            hint(&c, &taken, Some(&renames))
        );
    }

    #[test]
    fn an_error_is_led_by_its_package_once() {
        assert_eq!(led_by("acme/tool", "acme/tool: not found"), "acme/tool: not found");
        assert_eq!(led_by("acme/tool", "acme/tool in repository x has none"), "acme/tool in repository x has none");
        assert_eq!(led_by("acme/tool", "acme/tools: not found"), "acme/tool: acme/tools: not found");
        assert_eq!(led_by("acme/tool", "HTTP 500"), "acme/tool: HTTP 500");
    }
}
