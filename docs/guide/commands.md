# Commands

Every command except `publish`, `validate`, `projects`, `auth`, `app` and plugins takes `-g, --global`.

| Command | |
|---|---|
| `init` | Create `skills.toml`; `[repositories]` comes from the global `skills.toml` when it has one. |
| `add <vendor/name>[@constraint] [--repository r]` | Resolve, lock and install. |
| `add github:<owner/repo>[/skill][@version-or-ref]` | The same from a GitHub repository, [see Sources](sources.md#skills-from-github-and-skillssh). |
| `add git:<https-url>[@version-or-ref]` | The same from any git repository over HTTPS, [see Sources](sources.md#skills-from-any-git-repository). |
| `add <spec> <spec>…` | Several of the above at once: one lock and one install, and nothing is written when one fails. Skills of one GitHub repository merge into its entry. |
| `remove <vendor/name>…` | Drop from manifest and lock; delete files, links and gitignore lines. A skill you edited is kept unless `--force`. |
| `install [--frozen] [--force]` | Install the lock. `--frozen` (implied by `CI`) fails when the lock is out of date. A skill you edited in place stops it (see below). |
| `update [vendor/name…] [--diff]` | Re-resolve within constraints. `--diff` prints what changes in each updated or added package; it does not ask before installing. |
| `outdated [--strict]` | Newer versions, when cooled-down ones become eligible, and GitHub or git tags moved since they were locked. A package that cannot be checked is an error on its row, and the exit code is 1. `--strict` exits 1 when `update` would lock a newer version. |
| `diff [vendor/name] [--to constraint\|--from old.lock]` | Unified diff of skill files from the locked version to the one `update` would lock, or from an older lock to `skills.lock`, see below. |
| `info <vendor/name[@constraint]\|github:owner/repo\|git:url\|skill>` | A package's skills, versions, description, license and requirements, or which package installs a skill. |
| `status` | Exit 1 when manifest, lock or installed files disagree. Also lists the repositories in use (name, type, URL without credentials) and whether `allow-sources` admits each. |
| `doctor [--fix]` | Broken or committed links, stale gitignore block, modified skills; lists each check it ran. |
| `audit [--json\|--sarif] [--advisories]` | What each installed skill reaches (commands, hosts, paths, env vars, scripts) and its findings: modified files, risky lines, invisible characters; with `--advisories` also published security advisories and abandoned packages. Exit 1 on any finding. |
| `config [key [value…]] [--unset] [--json]` | Settings with where each comes from: `[policy]` and `[agents] targets` of `skills.toml`, or with `-g` of `config.toml` (also `policy.enforce` and `search.skills-sh`). `config policy.min-release-age 5d` sets a key, `--unset` removes it, each checked before the file is written; `config edit` opens the file in `$VISUAL`/`$EDITOR` and checks it afterwards. |
| `repository add <name> <url> [--min-release-age <age>]` | Add a repository to `[repositories]` of `skills.toml`, or replace the one of that name; `repository remove <name>` drops it, and turns `packagist` or `github` off. |
| `search [query] [--skills-sh\|--no-skills-sh [--remember]]` | Packagist (`type=ai-agent-skill`, its own search) and, from the other repositories, GitLab included, skill packages with every word of the query in the name or, when `packages.json` holds their metadata, at the start of a word of the description; within each repository an exact name first, then other name matches, then those found by description. Quote several words: `skillcask search "code review"`. With skills.sh on, also the GitHub skills it lists, as `github:owner/repo/skill` with their install count. skills.sh is off until you turn it on, since it receives the query: the first search in a terminal asks once, `--remember` saves a flag's choice (no query needed), both in `config.toml`. |
| `auth set\|remove <host> [--username <name>]` | Keep a registry token in git's credential helper (Keychain, Credential Manager, libsecret). `<host>` is a host, `host:port` for a port other than 443, or an `https://` URL; a GitHub API needs `--username oauth2`, for `remove` too. |
| `publish --vendor v --base-url URL --out DIR [--inline] [--dist-url TPL] [paths…]` | Build a static Composer repository from a monorepo. |
| `validate [paths…]` | Check `SKILL.md` files against the Agent Skills spec, [see Publishing skills](publishing.md). |
| `projects [dirs…]` | Directories that hold `skills.toml` under the given ones (default: the current one), up to 6 levels down; hidden directories, `node_modules`, `vendor`, `target` and `Library` are skipped. |
| `ui` | A terminal UI over the commands above: skills with their state and updates, `info`, SKILL.md and `audit` per skill, add, adopt (also offered when an add hits a skill skillcask does not manage), update (diff first), remove, doctor, a filter of the list, search of the registries (and skills.sh, asked once), the repositories in use (`R`, `S` turns skills.sh on or off) and a projects picker; `g` switches between the project and `--global`. |
| `app` | Opens the macOS app (see [macOS app](macos-app.md)); exits 1 when it is not installed, and on Linux and Windows. |
| `self-check [--json]` | Whether a newer skillcask is released, from the `skillcask-app` cask file of the tap; one anonymous request, only when run; writes nothing. |
| `self-update [--dry-run]` | Update skillcask: reruns the release's installer for an installer-script install (Linux, macOS), else prints the Homebrew, npm, bun, cargo or app command (for the macOS installer package, that an administrator deploys updates; for an unknown install, the release page) and exits 1. With `[updates] managed` in `config.toml` it prints that text instead and runs nothing ([see Install](install.md#update)). `--dry-run` prints what would run. |
| `<other>` | Runs `skillcask-<other>` from `PATH`, like git and cargo plugins. |

`status`, `outdated`, `info`, `search`, `doctor`, `audit`, `projects`, `config` and
`self-check` take `--json`: one JSON document on one line of stdout, with the same exit code;
warnings and errors stay on stderr. Package text in it is escaped as in the terminal
(`<U+202E>`). Release times are RFC 3339 UTC strings: `outdated` packages have `locked-released`,
`within-released`, `latest-released` and `eligible`, `info` has `versions-released` (version to time) for a package
and `released` for a skill, and `status` entries have `released`. A time is `null` (a version absent from
`versions-released`) when skillcask does not hold one; no request is made to find it, so a GitHub or git tag other
than the locked or shown one has none. `status --json` has `repositories`
(`[{"name", "type", "url", "allowed"}]`) and `skills-sh`; `search --json` results carry `source` (the repository
name, or `skills.sh`) and `installs`, and the document has `"skills-sh": true|false|null` (`null`:
never decided). `self-check --json` is `{"version", "latest", "newer", "managed"}` (`latest` is `null` when
the cask holds no readable version; `managed` is the `[updates] managed` text, `null` when unset,
whatever the release state). `outdated` packages have `error`: `null`, or `{"code", "message", "hint"}` for a package
that could not be checked, `code` being the exit code below that the failure stands for. Read it before you compare
versions: such a package can have a newer version, whatever `within` says. A macOS app older than the key takes the
package for current when it runs a newer CLI. The document then still lists the other packages and the exit code is 1;
when no package could be checked there is no document, and the exit code is that of the failure (1 when they differ).
For example `skillcask outdated --json | jq
'.packages[] | select(.error == null and .within != .locked)'`.

Exit codes: 0 ok, 1 manifest/lock/status problems, 2 authentication, 3 network, 4 hash mismatch,
5 IO or archive error, 6 an installed skill was edited in place (nothing was written). `self-update` exits 1 when it updated nothing and printed the command to run;
when it runs the installer, the installer's exit code is its own.

No command replaces the installed folder of a skill you edited in place (`.agents/skills/<name>`,
also when reached through an agent's link). `install` stops with exit code 6 before it writes
anything and lists the folders; copy what you want to keep, then `install --force` puts back what
`skills.lock` pins (`--force=<skill>,…` for some of them only). `add`, `update` and `remove` stop
the same way only for an edited skill they would change themselves; any other one they leave as it
is, with a warning that names the command to put it back, and take `--force` too. With `--force`
the edited folder of a skill that left the lock is deleted as well; the refusal lists it, and
`--force` prints a line for each edited folder it replaced or deleted. Without it that folder is
kept with a warning: skillcask no longer manages it, and it stays as a skill of your own. A folder
counts as edited when it is no version `skills.lock` pinned in the git history of any branch or
the newest stash, so an older version left by a `git pull` or a branch switch is replaced, and
one of a skill that left the lock deleted, as before, while outside a git repository or in a
shallow or partial clone an untouched skill can be refused once (the refusal says the history is
missing or short). A command that failed after it wrote `skills.lock` can be run again: the
folders it did not get to are not taken for edited.
Files named `.DS_Store`, `Thumbs.db` and `desktop.ini` are not an edit. An agent is told to ask
you before it passes `--force`. Not covered yet: where skillcask copies instead of links (Windows
without symlink permission), an edit made in an agent's copy is still replaced.

Output is coloured in a terminal (`NO_COLOR` turns it off, `CLICOLOR_FORCE` on) and errors name
the next step on a `hint:` line. For coding agents, `--agent` or `SKILLCASK_AGENT=1` prints terse,
uncoloured, tab-separated output with only the rows that need action; it is on by itself when
`AI_AGENT` or `CLAUDECODE=1` is set, unless `SKILLCASK_AGENT=0`.

A failed connection, HTTP 429 or a 5xx response is retried twice, after 1 s and 2 s or after the
`Retry-After` seconds the server sends. A `Retry-After` above 60 s, a spent GitHub rate limit, a
timeout or a TLS error fails at once. A server that could not be reached, that did not finish its
answer in time or that limits the request rate is not asked again by the same command, and once one
request got 5xx on every attempt, a later 5xx from that server is not retried. A GitHub rate limit
that a token would not lift is exit code 3, not 2, and its message says when to try again
([see Sources](sources.md#skills-from-github-and-skillssh)).

`add`, `update` and `outdated` warn about a package its registry marks `abandoned` and name the
replacement when there is one (and it is a valid package name). Installing from the lock does not ask the registry.

**Reviewing an update:** a skill is a prompt, so read what changes before you take it.
`skillcask diff` prints a unified diff of the skill files, from the locked version to the one
`update` would lock (newest within the constraint, past the cooldown), for every entry in
`skills.toml` with a newer version; `diff vendor/name --to 2.0.0` compares one package with
another version. A package new to the lock, such as a dependency a new version adds, is shown as
all added. Nothing is installed or written. Control characters, bidi controls and other
invisible characters in the diff are shown as `<U+XXXX>` (a carriage return too, when the line
ends change), and invisible characters in changed files are warned about. Files over 1 MiB or
10,000 lines print `Files differ (too large to show)`. `update --diff` prints the same diff
before it writes the lock, then installs without asking: run `skillcask diff` first to review
and decide. A scheduled CI job can run `skillcask outdated --strict` (exit 1 when something is to
update or a package could not be checked), then `skillcask update --diff` and open a pull request
with the output.

**Reviewing a lock change:** `skillcask diff --from old.lock` prints the same diff from the
versions in another lock to those in `skills.lock`, plus the packages it drops, so a reviewer
sees the skill text a pull request brings in instead of new versions and hashes. Each new dist
is verified against `skills.lock` as `install` would, and the policy decides which repositories
may be fetched. skillcask does not run git; the job fetches the old lock:

```yaml
# GitLab CI: print the diff in the merge request pipeline
skills-diff:
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
      changes: [skills.lock]
  script:
    - git fetch --depth 1 origin "$CI_MERGE_REQUEST_TARGET_BRANCH_NAME"
    - git show FETCH_HEAD:skills.lock | skillcask diff --from -
```

`--from -` reads the old lock from stdin. On GitHub the same lines run in a `pull_request` job with `$GITHUB_BASE_REF`; posting the
output as a comment is up to the CI.

**Where a skill comes from:** `skillcask info vendor/name` shows the package's skills with their
descriptions, its versions, description, license, `abandoned` and `requires`, for the locked
version or else the newest one `add` would take (`@constraint` for another); `info
github:owner/repo` lists the skills of a GitHub repository before you add it. `skillcask info
<skill>` names the package that installs an installed skill and the `skills.toml` entry, or the
chain of `requires`, that brings it in.

**Merge conflicts in `skills.lock`:** a lock with conflict markers fails with a hint. Resolve
`skills.toml`, keep either side of the lock (`git checkout --theirs skills.lock`) and run
`skillcask install`: it locks the entries from the other side that the kept lock lacks.
