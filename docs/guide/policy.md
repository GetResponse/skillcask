# Allowed sources and policy for every project

`allow-sources` lists the only places skills may come from: repository names, `packagist`, `github`,
or `https://` URL prefixes (`https://api.github.com/repos/acme/` allows one GitHub organisation).
End a prefix with `/` (`https://gitlab.example.com/`): an entry without one also names a registry
declared at that URL (with or without a trailing `/`), whose archives may then come from any host.
A URL entry must be written as it parses: no spaces, `?`, `#` or `\`, and a lowercase host. Other
repositories get no request, and `install` refuses a lock entry from them, also with `--frozen`, so
a committed lock cannot bring them back. Dependencies follow the same rule.

`deny-packages` refuses packages by name, `vendor/name` or a whole `vendor/*`, whatever source
serves them (a GitHub `owner/repo` counts as `owner/repo`). A plain git entry is matched by its key
in `skills.toml`, which the project picks, so limit git URLs with `allow-sources`. It is checked
before any download and again on every lock entry, so it also stops a dependency or a committed
lock. Enforced in `config.toml`, the list is a floor: a project may add packages to it, not drop
any.

Policy can also come from `config.toml` next to the global manifest (`~/.config/skillcask`) and
from the environment. The first layer that sets a key wins:

1. `SKILLCASK_ALLOW_SOURCES`, `SKILLCASK_MIN_RELEASE_AGE`, `SKILLCASK_ALLOW_RANGES`,
   `SKILLCASK_PACKAGIST`, `SKILLCASK_GITHUB_REQUIRES`, `SKILLCASK_DENY_PATTERNS`,
   `SKILLCASK_DENY_PACKAGES` (lists comma-separated; against an enforced key only a stricter value
   is accepted: a longer cooldown, `deny-patterns` on, the others off, narrower sources, more
   denied packages);
2. keys the machine-wide or the user's `config.toml` lists in `enforce`: a project that sets them
   otherwise fails;
3. `[policy]` in `skills.toml`;
4. the other keys of the user's `config.toml`, as defaults;
5. the other keys of the machine-wide `config.toml` (below).

```toml
# ~/.config/skillcask/config.toml: only the company registry and GitHub, in every project
[policy]
allow-sources = ["https://gitlab.example.com/", "github"]
enforce = ["allow-sources"]
```

A machine-wide `config.toml`, owned by root, sits under the user's: `/Library/Application
Support/skillcask/config.toml` on macOS, `/etc/skillcask/config.toml` on Linux,
`C:\ProgramData\skillcask\config.toml` on Windows. `SKILLCASK_HOME`, `XDG_CONFIG_HOME` and `HOME`
do not move it. A key it enforces binds the user's `config.toml` as it binds the environment: the
user's file may repeat it or make it stricter (then the project's value of that key is unused),
and a looser value fails every command. Its other keys and its `[agents] targets` and
`[search] skills-sh` apply where the user's file sets none. `skillcask config` names them
`system config.toml`. skillcask ignores it with a warning unless root owns it and neither group
nor others may write it; on Windows its owner must be Administrators or SYSTEM.

`"github"` in an enforced `allow-sources` is public GitHub (`https://api.github.com/repos/`):
`SKILLCASK_GITHUB_API` and `GITHUB_API_URL` do not move it. For GitHub Enterprise, enforce its
prefix, e.g. `"https://ghe.example.com/api/v3/repos/"`.

An enforced `min-release-age` also applies to a repository's own `min-release-age`: a project
may only make it longer. Exceptions, by URL prefix, stay in `config.toml`; they also cover GitHub
(`https://api.github.com/repos/<owner>/`) and plain git entries (`git = "https://…"`) under them.
List only owners and hosts you trust: an exception applies to every repository under its prefix,
public ones included.

```toml
[policy]
min-release-age = "3d"
enforce = ["min-release-age"]

[policy.repository-min-release-age]
"https://gitlab.example.com/" = "0"   # internal skills, reviewed in merge requests
```

An enforced `deny-patterns` refuses every package with a risky line, also a reviewed internal one
whose setup docs name `~/.ssh`. `deny-patterns-exempt` lists `https://` URL prefixes, matched
against the package's repository as for `repository-min-release-age`, whose packages warn but
install; invisible characters are still refused. Only `config.toml` takes it, set with
`skillcask config edit`. While the machine-wide file enforces `deny-patterns`, each prefix of the
user's file must lie under one of its prefixes. For a GitHub or git package refused for risky
lines, the refusal's hint gives the entry. A Composer package's repository is its registry, so the
hint names the registry instead: an entry for it exempts every package there. A GitHub package's
repository is `https://api.github.com/repos/<owner>/<name>`, not
`github:<owner>/<name>` or its `github.com` page, which exempt nothing.

The key needs skillcask 0.15.0 or later: an older one fails every command with `unknown key
policy.deny-patterns-exempt`. Under device management, deploy the new binary to every machine
first and the `config.toml` with the key after. A prefix exempts every repository
under it, personal projects on the same host and anything a registry mirrors included, so name the
narrowest path that holds only reviewed skills.

```toml
[policy]
deny-patterns = true
enforce = ["deny-patterns"]
deny-patterns-exempt = ["https://gitlab.example.com/"]   # internal skills, reviewed in merge requests
```

`enforce` stops a project and its dependencies from loosening the policy for what they resolve, and
a lock entry from a source outside an enforced `allow-sources`, or younger than an enforced
`min-release-age`, or an environment one where the project's repository sets none, from installing;
a repository's own `min-release-age` still applies under an environment cooldown, so a cooldown
nobody may skip needs `config.toml` to enforce it. The environment, which a project's CI
configuration also sets, may only make an enforced key stricter. A pinned version is not scanned
again for `deny-patterns`, and its release time is what the lock says. Under `allow-sources`, a
GitHub or git entry downloads only from its repository, and a registry the list admits only by a
prefix only from inside the list; the archive URL of Packagist or a registry the list names (or
gives by its exact URL, without a trailing `/`) is what the lock says, so review lock changes.
`enforce` in the user's `config.toml` does not stop the person running skillcask:
`SKILLCASK_HOME`, `XDG_CONFIG_HOME` or `HOME` can point at a config without it; the system file
they cannot move, but an administrator of the machine can still edit it or run another binary. For a rule nobody may skip, run `skillcask install --frozen` as a
required check on pull requests, with the policy in the job's environment and `.github/workflows/`
protected (CODEOWNERS or a required workflow), since a pull request runs its own copy of the
workflow.

`config.toml` and the environment take URL prefixes, not repository names, since a name means
whatever a project calls it. `skillcask status` prints each key that is set and where it came
from.
