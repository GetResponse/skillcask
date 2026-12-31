# macOS app

`macos/` holds a SwiftUI app for macOS 14+ over the CLI (D35): open My Skills (the `-g` scope) or a
project folder, see each skill's state, updates and audit findings, read its SKILL.md and diffs,
and run `add` (also `--adopt`), `update`, `remove`, `install` and `doctor --fix`; its Settings
change every key `skillcask -g config` lists. It has no package logic of its own: it runs the
`skillcask` binary, 0.9.4 or newer, and reads its `--json` output.

Sync runs `skillcask install`: it puts back what is missing or changed on disk, exactly as
`skills.lock` pins it, and first updates the lock when `skills.toml` has changed. Over a skill
you edited in place, `skillcask install` in a terminal stops; the app asks first and, on your yes,
replaces the skills it named (`--force=<skill>`). Sync is disabled when there is nothing to sync;
its tooltip says why. Repair runs `skillcask doctor --fix`: it fixes links, the git index and
`.gitignore`, and downloads nothing.

Install it with Homebrew, then open it from Applications or with `skillcask app`. The cask depends
on the formula; name both, since Homebrew loads from a third-party tap only what it was asked for
or what `brew trust` lists:

```sh
brew install getresponse/tap/skillcask getresponse/tap/skillcask-app
```

Every release also has `Skillcask-X.Y.Z-macos-universal.zip`, signed with a Developer ID and
notarized (D50): unzip it into `/Applications`. For Macs under device management, every release
from 0.14.0 on also has an installer package with the same app and `/usr/local/bin/skillcask` as a
link to its CLI (D69): [Deploy on managed Macs](deploy-macos.md).

The app tells you about a newer release but installs nothing ([Update](install.md#update)). Its app menu
has Check for Updates…, which runs `skillcask self-check`; it checks daily only after you say yes
once (it asks in the sidebar; Settings › Updates switches it). A newer version gets a card and a
sheet with the Homebrew command to copy, or the release page for a download (D51).

## Links that open Add Skill

A web page can offer a link that opens the app with a package name filled in:

```text
skillcask://add?package=acme/review-tools
```

1. The browser asks whether to open Skillcask, unless you told it earlier to always allow that site.
2. The app comes forward and opens Add Skill with `acme/review-tools` in the field. Nothing has been
   looked up yet.
3. Check the name, then click Load Preview, or press ⇧⌘N, to see what the package adds. If a second
   link waits in the sheet, ⇧⌘N shows that one instead.
4. Click Add, or press ⌘↩. The sheet names the project, or My Skills, the package goes to: the one
   selected in the sidebar. Return does nothing while the field holds a package from a link.

A link installs nothing, and the app asks no repository for the package until you load the preview.
Any web page can offer a link, also for a package that only looks like the one you want, and the
browser's question does not show which package it is. So compare the whole name, vendor included,
with the one you expect, and read the preview before you add.

When the app is busy, for example with a running command or another open sheet, or when the selected
project is not set up yet, the link waits: a strip over the skills list, "Link to acme/review-tools",
says why. Show Preview opens Add Skill and loads the preview; Dismiss forgets the link. Skill › Show
Link Preview (⇧⌘N) and Skill › Dismiss Link do the same from the menu bar.

When Add Skill is already open, the strip is in that sheet. Show, or ⇧⌘N, replaces what the sheet
shows and loads the preview; Skill › Show Link Preview is dimmed then, while Skill › Dismiss Link
works as before. The app keeps only the newest link, and none after you quit it.

"This link isn’t valid" means that the link is mistyped or made for a newer version of Skillcask.
Nothing was opened; you can still type a package name in Add Skill.

### Publish a link

- The format is exactly `skillcask://add?package=<vendor>/<name>`, for a package from a Composer
  repository such as Packagist. The `/` may be percent-encoded: `package=acme%2Freview-tools`.
- Write the name as in `skills.toml`, in lowercase, and put nothing between `add` and `?`:
  `package=Acme/review-tools` and `skillcask://add/?package=…` are not valid.
- Nothing else is accepted: no version, no `github:` or `git:` source, no other parameter, no
  fragment, and at most 512 characters.
- A link cannot choose the project; the person who opens it does.
- Always show the command beside the link. Where the app is missing, or too old to know links, a
  browser may show nothing at all when the link is clicked:

  ```sh
  skillcask add acme/review-tools
  ```

## Build the app

`macos/bundle.sh` builds a universal `Skillcask.app` that carries its own CLI at
`Contents/Helpers/skillcask`. Run outside a bundle (`swift run` from `macos/`), the app uses the
path set in its Settings, else looks on `PATH`, in `/opt/homebrew/bin`, `/usr/local/bin` and
`~/.cargo/bin`. Building it needs Xcode 26.x with Swift 6.3 or newer, not only the Command Line
Tools. Building, signing, Gatekeeper, tests and renders: [macos/README.md](../../macos/README.md).
