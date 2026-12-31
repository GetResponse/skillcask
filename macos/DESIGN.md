# Skillcask for macOS: design

A native SwiftUI app (macOS 14+) over the `skillcask` CLI (spec D35). It shows the skills of one
scope (My Skills, the CLI's `-g` personal scope, or a project folder) with their state, updates and
audit findings, and runs the CLI's commands for them. It has no package logic of its own: every
answer comes from the CLI's `--json` documents or the plain text of `diff`, and every change is a
CLI run.

The code is the source of truth for everything below: colours, sizes and fonts live in
`Sources/SkillcaskUI/DesignTokens/`, copy in `Sources/SkillcaskUI/Copy/`. The tables here copy
that source; `Tests/SkillcaskUITests/DesignTokensTests.swift` holds the same values, so a token
change fails until both are updated.

## Screens

| Id | Screen |
|---|---|
| S1 | Scope Overview: health strip and cards (Health, Updates, Security, Sources, Policy, Agents) |
| S2 | Skills list: rows with status dot, filter chips, search, sort; empty, no matches, refreshing (not a live refresh: quiet, no fade, no Checking line), offline; over them the strip of a link that waits or is not valid |
| S3 | Skill detail: header with state and actions (Sync when not installed, Repair for a broken link), tabs; project, dependency, untracked, adoptable, abandoned |
| S4 | Contents tab: SKILL.md front matter as a table and the body as read-only Markdown |
| S5 | Security tab: audit findings grouped by rule, reach as chip groups, changed-on-disk actions |
| S6 | Versions tab: installed, within range, latest, cooldown, tag moved |
| S7 | Review Update sheet: per-file diff before `update`; Update All |
| S8 | Add Skill sheet: search, source filter, consent for skills.sh, preview of the provided skills, progress, failures; stays open after an add, with what was added in the footer; opened from a link: a notice, Load Preview, no default button for either step (G23) |
| S9 | Adopt sheet: single (known or unknown source) and batch |
| S10 | Remove alert: single and multi |
| S11 | Running: progress in the list header or the sheet, toast, failure banner, integrity failure. Exit 0 closes the Review Update and Adopt sheets with the toast; the Add Skill sheet stays open and toasts when it closes |
| S12 | Health results popover: problems, warnings, repaired, passed |
| S13 | Onboarding: CLI missing or too old, first launch hints |
| S14 | Settings: General, Search, Updates, Global, Advanced |
| S15 | Activity drawer: one row per run this session with its transcript |
| U1–U5 | App update (D51): sidebar card (consent, available, waiting), update sheet per install method (Homebrew, download, temporary copy) or managed by the organisation (D61), app menu Check for Updates…, check alerts, Settings › Updates app group |

Flows, walked end to end through the screens: F1 first launch, F2 add a skill, F3 update with
review, F4 adopt, F5 fix problems.

## Tokens

Colour is a dynamic `Color` per token (`Color.<name>`), sRGB, resolved per appearance. Selection is
not a token: rows and the sidebar use the system accent (`Color.accentColor`). Text in a status
colour always uses the `.text` variant; the dot colours are only for the 8 pt dot and badge fills.

| Token | Light | Dark | Use |
|---|---|---|---|
| `surfaceWindow` | `#FFFFFF` | `#1E1E1E` | List, detail, sheets |
| `surfaceSidebar` | `#F2F2F4` | `#272729` | Sidebar (system material) |
| `surfaceGrouped` | `#F5F5F7` | `#232325` | Overview background, segmented track |
| `surfaceCard` | `#FFFFFF` | `#2A2A2C` | Cards: lighter than ground, no shadow |
| `surfaceHover` | `#F2F2F5` | `#2A2A2D` | Row hover |
| `separator` / `separatorStrong` | `#E3E3E8` / `#D1D1D6` | `#353538` / `#454549` | Hairlines; chip borders |
| `textPrimary` | `#1D1D1F` | `#F5F5F7` | Text |
| `textSecondary` | `#5E5E63` | `#A1A1A6` | The only grey allowed for 11 pt text |
| `textTertiary` | `#8A8A8F` | `#7C7C82` | Icons and placeholders only |
| `controlFill` / `controlBorder` | `#FFFFFF` / `#CFCFD4` | `#333336` / `#48484C` | Buttons, fields |
| `accent` / `accentSoft` | `#6D4AFF` / `#EEE9FF` | `#8B74FF` / `#2E2750` | Primary, links; active chip |
| `accentLine` | `#CFC3FF` | `#4A3F86` | App-update card border (never `statusUpdate`) |
| `statusOk` dot · text · tint | `#34C759` · `#1B7A35` · `#E9F8EC` | `#30D158` · `#4CD964` · `#17301D` | Ok |
| `statusUpdate` dot · text · tint | `#0A7AFF` · `#0A5FCC` · `#E6F1FF` | `#409CFF` · `#6EB2FF` · `#172A44` | Update |
| `statusWarning` dot · text · tint | `#F5A623` · `#8A5A00` · `#FFF5DF` | `#FFB340` · `#FFC24A` · `#3A2C10` | Warning |
| `statusError` dot · text · tint | `#FF3B30` · `#C42B22` · `#FFECEA` | `#FF6961` · `#FF7B72` · `#3D1F1D` | Error |
| `statusNeutral` dot · text · tint | `#8E8E93` · `#5E5E63` · `#F0F0F2` | `#98989D` · `#A1A1A6` · `#2C2C2E` | Neutral |
| `pillFill` / `pillText` | `#ECECF0` / `#3A3A3F` | `#38383C` / `#D5D5DA` | Kind pill |
| `skeleton` | `#E8E8EC` | `#333336` | Loading bars |
| `selectionSoft` | `#DCE8FF` | `#1E3A66` | Inactive or secondary selection |
| `diffAdded` / `diffRemoved` | `#E6F6EA` / `#FDE8E6` | `#1B3323` / `#3B1F1F` | Diff lines |
| `diffRisk` / `diffInvisible` | `#FFF0C2` / `#F3E8FF` | `#3A2F10` / `#2E2444` | Risky pattern; invisible character |
| `badgeWarningText` | `#3B2600` | `#3B2600` | Count on an amber badge (4.6:1) |
| `controlErrorText` | `#C42B22` | `#FFBDB8` | Remove… on a bordered button (5.6:1 · 4.6:1 on its fill) |

Type (`Font.Token.<name>`): SF Pro, except SF Mono for what the user meets verbatim in a repository
(package names, versions, paths, file names, diff and transcript text). Nothing is under 11 pt.

| Token | Size / line | Weight |
|---|---|---|
| `title` | 22 / 28 | Bold, tracking −0.22 |
| `sheetTitle` | 20 / 26 | Bold |
| `headline` | 15 / 20 | Semibold |
| `body` · `bodyEmphasis` · `bodyMedium` | 13 / 18 | Regular · Semibold · Medium |
| `callout` · `calloutMedium` · `calloutSemibold` | 12 / 16 | Regular · Medium · Semibold |
| `caption` · `captionMedium` · `captionSemibold` | 11 / 14 | Regular · Medium · Semibold |
| `mono` · `monoSmall` | 12 / 16 · 11 / 14 | Regular, SF Mono |

The diff grid draws `monoSmall` on an 18 pt line, the Activity transcript on a 15 pt line.

| Spacing | pt | | Radius | pt |
|---|---|---|---|---|
| `xs` · `s` · `m` · `l` | 4 · 8 · 12 · 16 | | `s` (badges, pills) | 4 |
| `xl` · `xxl` · `xxxl` | 20 · 24 · 32 | | `m` (controls, rows) | 6 |
| `inline` (glyph to words) | 6 | | `l` (cards, callouts) | 8 |
| `cardGap` · `rowGap` | 10 · 10 | | `xl` (sheets) · `pill` (capsule) | 10 · 999 |

| Size | pt |
|---|---|
| Row · sidebar row · with subtitle · toolbar | 52 · 30 · 40 · 52 |
| Column padding · card padding (v / h) | 24 · 12 / 14 |
| Chip · pill (large) · reach chip · status dot | 22 · 16 (22) · 20 · 8 |
| Badge (small) · button (small) · tab · search · mini progress | 18 (16) · 24 (22) · 22 · 26 · 3 |
| Icons: toolbar · sidebar · inline | 13 · 16 · 12 |
| Window min width · sidebar ideal / min · list ideal / min · detail min | 960 · 220 / 180 · 360 / 300 · 400 |
| Window default (no saved frame) · min height | 1280×720 · 600 |
| Sheets: Review Update · Add Skill (min · max) · Adopt · App Update | 960×700 · 900×660 · 1600×1100 · 592×340 · 680 wide |
| Settings width · label column · env remove column · env row | 600 · 200 · 40 · 28 |

### Decisions and deviations

Code comments cite these by number.

- **G4** `selectionSoft` and the four diff colours were literal values on the boards; they are
  tokens.
- **G5** White on the system accent (selected rows, pills, badges) is `Color.white`, not a token;
  the amber badge's dark count text is the one extra token, `badgeWarningText`. The destructive
  title of a system bordered button (Remove…) has a token of its own as well, `controlErrorText`:
  the button's dark fill (`#565656`) is lighter than every surface token, and `statusErrorText` is
  2.9:1 on it.
- **G9** The column ideals sum to 980 with a fixed detail minimum of 400 (the boards drew 420), so
  at the 960 pt minimum width the list gives first; the user can narrow either column to its
  minimum.
- **G11** The boards use a Medium (500) weight the base scale lacked: the `…Medium` and `…Semibold`
  variants carry it.
- **G13** Mono line heights outside the scale: 18 pt for the diff grid, 15 pt for the transcript.
- **G14** App update (U1–U5, D51) deviates from the U1–U5 boards: no release notes box
  (a `Release Notes on GitHub` button opens the tag page built from the version), one Homebrew
  command (`brew update && brew upgrade skillcask skillcask-app`, Copy Command and Copy and Open
  Terminal), a zip not a dmg (`Open Release Page`, not `Download X`), no CLI-only or CLI-blocking
  variant and no release date. The sheet is 680 wide (U2 draws 740, with notes), its title is
  `sheetTitle` 20 pt (U2: 17), footers are one row, a temporary copy has no Skip and shows in
  Finder only from the primary. Settings' group is `Skillcask app` with no command-line tool line
  and no pre-release switch; Check Now answers inline there, never as a main-window alert. A managed
  machine (no board, D61: the last `self-check` printed `managed`) gets one more variant: "Updates
  are managed by your organisation" over the CLI's text, no steps and no command to copy, with
  `Remind Me Tomorrow`, `Skip This Version` and the release page. A check without the key (a CLI
  before 0.12.1) keeps the last answer; `"managed": null` clears it.
- **G15** Agent badges (no board): a skill row shows which `[agents] targets` see the skill as 16 pt
  `Pill`s in the `.agentBadge` style: a text monogram (`CC`, `Cu`, `Cx`, `De`; a folder glyph for a
  path target; never a vendor logo). They come from `status.targets` and `doctor`'s per-target link
  problems, indexed once per snapshot (`AgentIndex`, Domain). A missing, wrong or blocked link, or a
  broken or blocked store link, adds a warning glyph, strikes the monogram through and takes the warning tint.
  The badges sit under the row's trailing slot (or its hover controls), so they form one column at
  the row's trailing edge whatever the location's length; the location truncates first. Badges show
  only with two or more targets, or for a broken link (one target would put the same badge on every
  row); never for a not installed row (its state says it), a not managed or package-only row (the
  CLI does not link them), or while `doctor` has not answered or failed. Order
  (`AgentTarget.displayOrder`, the one priority list): Claude Code, Codex, then the other presets in
  `[agents] targets` order, then path targets; the detail's lines and VoiceOver use it too, while the
  Agents card keeps the config order it mirrors. At most three slots: with four or more targets two
  badges and `+N`; a broken link that would fall into `+N` takes the last healthy slot instead (the
  order is kept, a visible problem is not moved); when more links are broken than fit, `+N` counts
  the rest. VoiceOver reads the row value `…; Available to Cursor; Claude Code link
  wrong`. The detail's "Available to" lists every agent with its directory (`~/` in the global
  scope) and a short state (`linked`, `installed` for store agents, `link missing`, `link wrong`,
  `blocked`, `store link broken`, `store blocked`, `not installed`, `checking…`, `not checked`),
  problems in the warning colour, then a hint with "See Health"; dependencies show it too. A broken
  store link of a project skill is the one cause for every agent (the CLI also calls each target
  link wrong); Repair relinks it. A file or folder skillcask did not create at the store path
  (`link foreign`) is `store blocked`: its hint says to move it away, since `doctor --fix` never
  touches a foreign path. After a failed `doctor`, the rows and the detail claim no link from the
  older answer Health keeps (a skill added since would read `linked` unchecked), while the Agents
  card still counts that answer's broken links, as Health lists them: a known problem claims nothing
  healthy. A refresh that fails entirely keeps the snapshot and its link check.
- **G16** The Add Skill sheet is resizable; the AddSkill board draws it fixed at 900×660, its minimum
  and its size when nothing is known. It grows to 1600×1100 (`Size.addSkillSheetMax`), never past
  the screen's visible frame. With no remembered size it opens 80 pt per axis inside the content of
  the window presenting it (`MainWindow` passes its own), read once when it opens; its height opens
  no taller than the room from that content's top down to the visible frame's bottom, so Add and
  Cancel never open behind the Dock (the 900×660 minimum wins, and may overhang). Only a resize the
  user drags is remembered (`SettingsStore.addSkillSheetSize`, written when the drag ends), so a
  sheet nobody resized keeps following the window; dragging it back to the minimum (within 1 pt)
  forgets the size. A remembered size is clamped to the minimum, the screen and that room on the
  next open (`SheetSizing`). The results column keeps the board's 440 pt up to an 1100 pt sheet,
  then takes 40 % of the width up to 520 pt; the preview takes the rest. One layout at every size
  (`AddSkillColumns`), so the board-size renders are unchanged.
- **G17** The Add Skill sheet stays open after an add; Flow-F2 and AddSkill-States "Success" close it
  with the toast and the new rows selected. The footer's note gives way to what was added (an ok dot
  and the add's words, from the second add on with the count of skills once it is known), Cancel
  reads Done, and the toast and the selection of AddSkill-States "Success" follow when the sheet
  closes (Interaction).
- **G18** The run's output box in the Add Skill and Adopt sheets (`AddSkillProgress`) spans the
  width and keeps its height from the first frame: the board's 112 pt in the board-size sheet, plus
  every point a taller sheet adds. Until the CLI prints it holds one placeholder line ("Waiting for
  output…", no board) where the first line will be.
- **G19** No board draws several selected results. With a CLI that takes several specs (D72), the
  results list selects several (⌘- and ⇧-click); the preview pane then lists their names and
  sources instead of one `info`, and Add (`Add 3 Results`: a result is a package or one skill) runs
  one `add` of all of them with the CLI's defaults: no rule, skills or rename to choose. Results
  whose package the scope has are named above the list, also one that joins a skill to such an
  entry: `add` resolves their entries again, which may move their locks. The line gives way to a
  refusal or a check.
  What the single preview would warn about is refused instead, as a warning: results of a custom
  repository with results of another source (`--repository` applies to every spec), two results of
  one package other than different skills of one GitHub repository, and results whose skills.toml
  entry `add` may replace. The last two count the packages in the title and name them in the
  reason, the results to deselect as the list shows them, or say to add each on its own when every
  result is refused. Such a refusal stands at once, and no read starts for a refused batch nor after
  an answer refused it. An entry is one `status` shows as a package row, or as a package row only
  (drifted, not in the lock yet). A `github:` result of such a package waits for `info` of that
  entry, with a spinner where the refusal would stand, and is refused unless it is a GitHub one.
  While such an entry is part of the batch, that line, the spinner and the refusal share one slot
  above the list that holds room for the longest of them at the pane's width, so the list does not
  move when a read ends; without one the slot is as tall as what it says, and absent when it says
  nothing. VoiceOver hears a refusal once, not again after Retry or a selection that keeps it. The
  read in flight is never restarted: a refusal that comes and goes keeps it, and it is cancelled
  once no batch wants it, so the next read starts at once. An entry is read again when a snapshot
  names a new one or shows skills.toml changed, also when that happens while its read is in flight
  (the answer is dropped). A failed read is refused as not read, with Retry, which reads only the
  entries whose read failed; its symbol follows the failure (the network's, the time limit's,
  GitHub's rate limit's, else the warning's triangle). An entry not read yet, while a reload of the
  results hides the batch's sources, keeps Add waiting and is not called a failure. A custom
  repository's result of a named package is refused (`--repository` may move it) unless this sheet
  added it from that repository, and this sheet's own adds count with the kind of source they came
  from (a registry name without `--repository` keeps the entry's).
  Each spec counts as one add; once a refresh started after the add lands, a result counts the
  skills of its package (not its package rows) that the package did not have before the add nor got
  from an earlier add of the sheet; one that named no skill counts all such skills, one that named a
  skill only that skill. One with none counts nothing in the footer and the closing summary. The
  footer says the batch's words (`Added 3 results`), not its last result's. Until then (the add's
  own refresh was superseded or failed) no count is stated: the summary reads `Added skills to api`.
  The run's headline names no version. With an older CLI the list keeps one selection, the first
  newly selected row in list order.
- **G20** Text on the selected row's accent in the sidebar and the Review Update file list (no board):
  white for the name, the subtitle, the glyph, the file's path and its diff counts, since no grey or
  status colour reads on that fill (measured 1.1:1 to 2.7:1); the file's dot keeps its colour inside
  the skill row's white ring. The sidebar's subtitle is opaque white, not the skill row's 82 %: on
  the system blue that is 3.1:1 (light) and 3.9:1 (dark) against 3.9:1 and 5.0:1. A row is on the
  accent when it is the selection of the list that has the keyboard, in the key window: the list
  tells its rows (`@FocusState`), because `backgroundProminence` was observed to stay `.standard` on
  such a row (macOS 27). The grey fill of a list without the keyboard keeps the normal colours.
  Both rows need the key window (`ScopeRow.isOnAccent`, `FileRow.isOnAccent`): the file row used
  to turn white on a raised `backgroundProminence` alone, and now keeps its status colours on the
  grey selection of a window that is not key. Tests cover the two decisions, not a hosted list: a
  test process has no key window.
  `SkillRow` and Add Skill's `ResultRow` use another condition (selected in an active window,
  whichever list has the keyboard) and are not changed here.
- The toast's shadow (`0 8pt 24pt`, black at 0.16 light / 0.5 dark) lives in `Toast.Shadow`; no
  shadow token exists yet. Cards never have a shadow.
- **G21** The Skills list's filter chips wrap (no board: Main draws four chips on one line, and
  five outgrow the 360 pt list column, where a sideways scroll hid the fifth and cut the fourth).
  Every chip stays whole and in view at every column width: one line where all fit with their
  reserved badges (drawn as before), two at the 360 pt ideal, three at the 300 pt minimum
  (`StableFlowLayout`). A line break counts each chip that can carry a count (Needs attention,
  Updates) as if it showed a two-digit badge; chip counts use tabular digits, so every two-digit
  count is exactly that wide. The bar's height follows the column's width only: the list does not
  move when a count appears, changes or goes away offline, short of a three-digit count. Add
  Skill's source bar still scrolls sideways: its row spans the sheet, 900 pt or more.
- **G22** A global skill Skillcask does not track (the CLI's `not managed`, a healthy state: D38) is
  neutral, where the boards draw it amber as "Not managed". Its label in the row, the detail and the
  kind is **Untracked** when no source is recorded (`adopt` is null) and **Adoptable** when one is;
  the filter chip **Untracked** covers both. "Local skill" stays a project's hand-written skill,
  green. The app's own texts do not say "not managed"; CLI output is shown as printed. Grey
  (`statusNeutral`) means it is not in the sidebar badge or "Needs attention", and "State, worst
  first" lists it last, after the installed skills. One with audit findings is an amber row
  ("1 finding"), counted like any other; its detail header still states only the state, as for a
  project skill. The Overview strip ends with a grey "11 untracked" (those without findings) and
  says "All match the lock" only when there is none. In a narrow column its counts sit over the
  checked time and wrap, each whole with its dot (all five need about 445 pt or more; the 400 pt
  minimum column has 352). The banner of My Skills without a project
  shows only when at least one skill is adoptable, in the info tone: "9 skills here can be adopted."
  Review applies the Untracked chip, selects the first adoptable row without findings (the first
  one with findings only when every adoptable row has some) and clears a search only when it hides
  every such row. The list scrolls to a row selected from outside it, also when the row arrives
  after the selection or when a search or filter that hid it is cleared. The detail's strips are
  neutral; the adoptable one promises
  updates, and security checks only when `audit` answered without the skill.
- **G23** Links that ask for a package (spec D80; no board draws them, all their words are in
  `LinkCopy` and `AddSkillCopy.footerTarget`). The strip over the skills list is a `MessageStrip` with
  its buttons under the text, as the failure banner has them (Dismiss, Show Preview), since the 300 pt
  column has no room beside it; in the Add Skill sheet they are on the text's line (Dismiss, Show). A
  link that waits is in the info tone, one that is not valid in the warning tone with Dismiss alone.
  In a sheet that shows a link's package, Add is a bordered button, not the accent-filled default,
  because the fill promises Return. The system also draws a bordered button whose key is ⌘↩ as the
  default one, so the key is on an undrawn button behind it, outside the Tab order and hidden from
  VoiceOver; Add's tooltip names the key while Add is enabled. A package name from a link is never
  cut in the strips, the notice or the preview pane: it wraps. The footer cuts a long path in the
  middle, and its tooltip has it whole.

## Open questions

Gaps between the boards and what the CLI prints, with the interim the app ships. Code comments cite
them by number; the numbers have gaps.

- **Q1** `status --json` has no `source`: decoded when a later CLI prints it, "unknown" otherwise.
- **Q2** Release dates come from the CLI's `--json` documents (D67): `outdated`'s `locked-released`,
  `within-released` and `latest-released`, `status`'s `released` and `info`'s `versions-released`.
  "Unknown" stays for GitHub and git tags other than the locked one, and for every version
  from a CLI up to 0.13.0, which prints none of these keys.
- **Q3** "Tag moved" is free text in `outdated`'s `note`: matched by its `tag … moved` wording.
- **Q6** Several board values exist in no CLI document (hashes, link targets): file attributes
  where the app can read them, else "unknown" or left out. Release dates come from D67 (Q2).
- **Q7** `audit` does not list not-managed skills: their Security tab says "not audited" until the
  planned `auditNotManaged` ships.
- **Q9** A segmented picker cannot carry the board's count badge on Versions: plain titles, and the
  strip under the tabs repeats the update.
- **Q10** `via` names packages, the board names requirer skills: resolved from the scope, the
  package name when no skill matches.
- **Q11** Diff flags need findings of the new version; `audit` covers installed files only, so a
  pending update shows no flags.
- **Q12** No board state for an empty filter without a query: "Nothing in <filter>" with Show All.
- **Q15** The board says Reinstall keeps a copy; `install` keeps none, so the app warns and asks.
- **Q19** The app reads each agent's directory from `status.targets.agents: [{entry, dir}]` (CLI
  0.10.3, `dir: null` for the store). An older CLI prints only `entries` (as written) and `dirs`
  (resolved), two lists that are not parallel: store agents get no directory and duplicates collapse.
  For it the app pairs them by convention (a path entry is its own directory; `claude`, `kiro` and,
  in the global scope, `junie` take their preset directory, which `resolve_targets` always lists in
  `dirs`; every other entry reads the store `.agents/skills`; a repeated entry counts once). A
  per-skill `links` map in `status` entries would replace parsing `doctor`'s link lines.
- **Q18** No command compares installed files with the lock: Review changes and the changed-file
  list are hidden; Reinstall is the only action.

## Interaction

- One main window: a sidebar of scopes (My Skills under Personal, then Projects), the skills list
  and the detail. The window title is the scope's name and path.
- A scope with nothing to list has no list controls (Edit › Find is disabled), and its detail is
  one dashed block (no board draws the last two). A project folder without skills.toml: "Not set
  up" under its name, Set Up and Remove from Sidebar. A project whose folder cannot be found or
  opened (deleted, moved, its disk not connected, or inside a folder the user may not open):
  "Folder not found" in the row, the strip and the block, which names the path and offers Open
  Folder… and Remove from Sidebar, never Set Up; the app cannot move a project. My Skills before
  its first Set Up: "My Skills isn’t set up yet", the path of the skills.toml Set Up writes, and
  Set Up alone. A run that fails in such a scope shows its banner in the empty list column; one
  whose folder went away since the check says so, not "Check its path in Settings", with no Retry;
  Details opens its Activity row, whose transcript is the system's own error (as for any run that
  could not start). The toolbar's Reveal skills.toml and Open in Terminal are disabled while the
  folder is missing.
- A missing folder is looked for with the manifests (launch, Open Folder…, Find Projects, ⌘R) and,
  while any listed folder is missing, each time the app becomes active and when such a project is
  selected (D53): nothing watches a folder that is not there. Once it is back, the row offers Set
  Up or shows the project, and live refresh watches it again.
- Sheets and the Remove alert are pinned to the scope they were opened for: switching the sidebar
  does not move them, and they close if that scope goes away.
- One mutation at a time in the whole app: `ActionRunner.run` refuses a second run while one is in
  flight, and the mutating actions are disabled meanwhile. `MutationQueue` also orders a scope's
  mutations (the CLI has no lock of its own), and that scope's quiet refreshes wait for them; every
  read runs in parallel.
- Short runs (Check, Sync, Refresh) show progress in the list header; sheet runs keep it in the
  sheet. The outcome is a toast at the bottom of the list column; a failure is a banner with the
  CLI's hint. Exit 4 (integrity) has its own variant and is never retried automatically. The text
  of a banner or message strip is selectable, so it can be copied; its buttons and links are not.
- A failure's kind follows the exit code: exit 2 offers Open Settings (a token), exit 3 is a
  network failure with Retry and the crossed wifi, and an `outdated` that exits 3 makes the scope
  offline (the list's Offline strip, Updates dimmed) until a check answers. GitHub's rate limit is
  told apart by the CLI's wording, matched as `src/http.rs` shapes it and never in a git server's
  own text (`GitHubRateLimit`; the CLI prints no kind for it, D75): "GitHub’s rate limit was
  reached." with the time to try again on the Mac's clock, rounded up to the minute ("Try again
  after 16:23."), the hourglass, and "rate limited" in Activity. That time is a time, not a wait,
  so it stays true on screen: a wait the CLI names counts from when the run ended. A spent quota
  names the later of its wait and its reset, a secondary limit its wait; a reset the CLI shows as
  passed, or no time at all, reads "later". Exit 3 there (no token lifts it) offers Retry, never
  Open Settings. Exit 2 there (no token was sent) keeps Open Settings and says a token lifts the
  limit. Neither is Offline: a check names it in the Overview header and leaves the scope online
  (also after an offline check), and a skill's details say it in place of the offline strip.
- Checking for updates (`outdated`) is always asked for (D53): Check Now in the Overview header,
  beside "Updates unknown" in a skill's header, and in the Versions tab's not-checked and up-to-date
  callouts; ⌘R; and Scope › Check Skills for Updates, with any skill or tab selected (the app menu's
  Check for Updates… is the app's own). All but ⌘R are disabled while a check or a refresh is in
  flight. A dependency has no Check Now once a check succeeded: `outdated` lists only what
  skills.toml names.
- "Checked 4 min ago" (Overview header, Versions) and the detail's footnote "Updates last checked 4
  min ago." (the Main board says "… from skills.lock.", which a check does not read from) are the
  time of the last check that succeeded (`ScopeSnapshot.updatesCheckedAt`). No refresh and no failed
  check moves it; before the first success the header says "Updates not checked" and the footnote is
  absent. Health and Security keep the time the files were read (`checkedAt`).
- While a check runs, "Checking for updates…" stands in a skill's header in place of "Up to date" or
  "Updates unknown", and in the two Versions callouts, which then have no Check Now.
- A check that failed, other than offline, is a strip in the Overview header and under the tabs of a
  selected skill (every tab, since a check can start with any selected; no board): what happened,
  then "Updates are from the last check." only when one succeeded, with Details, which scroll past
  132 pt so a long transcript never pushes the pane away. Only the network exit is offline; any
  later failure ends it, so the strip can name its own reason.
- `SignInFailure` tells the exit 2 answers apart as `src/http.rs` words them. HTTP 401 from
  `api.github.com` is a refused token: "Couldn’t check for updates: GitHub refused the stored token.
  Replace or remove it in Settings." The CLI sends a token from `auth.json`, `COMPOSER_AUTH`,
  `GITHUB_TOKEN` or `GH_TOKEN` before the one Settings stores, so the strip stops blaming the stored
  one once this session replaced a refused one ("GitHub refused the token again."), naming those
  four, or removed it ("GitHub refused a token that is not saved in Settings."), naming git's
  credential helper too: it can hold another login. HTTP 403 is not a refused token (a
  valid one may lack access or SSO authorisation, and a request without one can get it): "GitHub
  denied access." Another host is named, and an `auth.json` that does not read is the CLI's own
  sentence.
- When the CLI gives a hint with GitHub's 401 or 403 it knows which token it sent, so the hint is the
  one instruction and nothing is guessed: "GitHub refused the token it was sent." (or "GitHub denied
  access." and its cause), then the hint. One that starts with the command Settings runs
  (`skillcask auth set api.github.com --username oauth2`) reads "Save a new token in Settings."; any
  other stands as the CLI wrote it. After a 403 the former reads "Check it on GitHub, or save another
  one in Settings.", since a new token need not lift it. The strip, its Details and a failure banner
  give the same instruction. The sentences above are for a CLI that gives none.
- Open Settings, in that strip and in a failure banner, shows only where the GitHub token can help:
  a 401 or 403 from `api.github.com`, unless a hint points elsewhere than Settings, or a rate limit a
  token lifts (a banner also keeps it for an exit 2 whose message the app does not know). It lands on
  Settings › Updates (`AppStore.showSettings`); ⌘, opens the tab used last.
- Update All's tooltip says what the button does while it has updates, else why it is disabled: a
  command is running, not checked yet, checking, the failed check's sentence, "No newer versions as
  of 30 Oct, 16:23." (`outdated` lists only what skills.toml names), or how many packages have newer
  versions only outside their range or inside the minimum release age. A clock time, since a
  tooltip is not redrawn. Skill › Update… and Update All are disabled while a run is in flight, as
  the toolbar is.
- Activity (⌥⌘L) is a drawer in the list column with one row per run this session: title, command,
  exit word, duration and the full transcript. It opens by itself only from a failure's Details.
- The skill detail's primary action is what fixes the skill (no board draws it); the first of
  these that applies. An adoptable skill: Adopt…; an untracked one has no primary action, and Adopt…,
  which asks for the source, stays in the row's ⋯ menu and the Skill menu. A skill whose `status` state is `not installed`:
  Sync, also when an update waits or the app is offline. A newer version inside the range: Update
  to X… or Review changes…, as the Main board draws pdf, whose Claude Code link is wrong. A skill
  with a `link missing`, `link wrong` or `store link broken` line under "Available to": Repair,
  where "Up to date", "Updates unknown" or nothing stood, whatever its state line says (a skill
  changed on disk with a wrong link gets Repair). Else the quiet text. `blocked`, `store blocked`,
  `checking…` and `not checked` offer no Repair, which would leave them as they are; "Needs sync"
  and "Changed on disk" offer no Sync here: the toolbar's Sync and the Security tab's Reinstall
  from lock are theirs. Sync and Repair start the toolbar's and the Scope menu's run for the whole
  scope, which their help says: the same command, progress, toast and Activity row, enabled as
  there (Sync while `status` names something to sync, both only while no run is in flight in any
  scope). Repair starts at once. So does Sync when this skill is all it would touch; when it would
  also restore another locked skill that is not installed or changed on disk, or resolve
  skills.toml and rewrite skills.lock, it first asks "Sync the whole scope?". The question is its
  own, not the Security tab's, whose run is `install --frozen`: it names the locked skills
  restored and the packages that need sync, and says that Sync installs exactly what skills.lock
  pins only when the lock is not rewritten. Not named: the skills of a package that needs sync
  (`status` prints it as one row) and dependencies that resolving adds or drops. Edits (Q15): a
  restored skill changed on disk is named and warned about; for a package that needs sync the
  message says only that edits inside its skills may be replaced. Sync is the destructive button
  in both cases. The question is asked by the window, once, after the scope was read again (next
  point), so it stays up like the toolbar's until it is answered. The list row's hover Update… follows the update rules alone.
- The toolbar's Sync runs `skillcask install` and is enabled only when a row is not installed,
  changed on disk or needs sync, the scope is set up and read, and no run is in flight
  (`ToolbarRules.syncBlock`). Enabled, its tooltip is "Install exactly what skills.lock pins", or
  "Resolve skills.toml, update skills.lock and install" when a row needs sync. Disabled, the
  tooltip says why: "Nothing to sync: every locked skill matches skills.lock.", or that no
  skills are open, the folder was not found, there is no skills.toml yet, a command is running, the
  skills have not been checked yet, or the reported state is not one Sync fixes. The footnote of an
  open Health card follows the tooltip: what Sync does (also that it resolves skills.toml), or why
  there is nothing to sync, unless a line above it says that Sync fixes it. After a failed refresh
  the older snapshot stays, and with it whether Sync is enabled; a reason read from it is then told
  as past, in the tooltip and the footnote: "Couldn’t refresh: every locked skill matched
  skills.lock when last read.", and likewise for a state Sync does not fix.
- Sync and Update ask before they replace an edited skill the app can see (Q15). Plain `install`
  and `update` both end by putting back every locked skill of the scope whose folder differs from
  skills.lock, also in packages an update does not touch, and keep no copy. The snapshot on
  screen can be older than an edit (live refresh follows only the selected scope, a debounce and
  a `status` behind, and a snapshot's age says nothing about edits), so the Sync of the whole
  scope (the toolbar, Scope › Sync, the Health card and its popover, the detail header, and the
  Retry of a failed Sync), the Security tab's "Reinstall from lock" with its Retry, and Update in
  the Review Update sheet (one package or Update All, also its Retry) first read the scope again
  (`status`, `audit`, `doctor`; shown as a refresh, no Activity row of its own, the last Repair's
  result stays in the Health popover). A refresh already in flight does not answer for that
  read; one that replaces it (⌘R) does, and is waited for, and when that one is cancelled before
  it read anything the read runs again. A Repair's result whose own refresh the read replaces is
  kept as well. When that read names a locked skill changed on disk, Sync asks "Sync and replace
  edited files?" and Update asks "Update and replace edited files?". Both name the skills changed
  on disk and those not installed, Sync also the packages that need sync; the run starts only
  from the yes, which is the destructive button, and Cancel changes nothing. When the read finds
  nothing changed on disk, Sync and Update start without a question. When the read fails, nothing
  runs and the app says that the skills could not be checked for local changes (the banner; in
  the sheet, its failure banner; for a Retry a toast, so the banner keeps its Retry): running
  blind could replace exactly the edit the read is for; a banner that is already up (another
  failure, an integrity failure) is never replaced by that notice, which is then a toast. The
  read counts as a run in flight: every button a run disables is disabled (in every scope, the
  banner's Retry too, which shows a spinner), no sheet or alert opens, and a sheet's command is
  refused as during a run. The same click again (same action, same scope) starts nothing; should
  another action or another scope's Sync get through all the same, it starts nothing and a toast
  says that another command is running. Sync's question is pinned to its scope like a sheet and
  counts as one (no other sheet or alert opens over it); asked about another scope than the one
  shown (the Retry of a failed run, whose banner shows in every scope, or a Sync whose scope the
  sidebar left during the read) it names that scope first. Each run asks one question at most, in
  the window's own dialog and after the read, so the yes answers exactly the list that was shown
  and no dialog follows another. The Security tab's "Reinstall from lock" asks its "Reinstall …
  from the lock?" there, always (also when no edit is lost), with its own skill first and every
  other skill the read found (those `audit` reports and those `status` alone calls changed). The
  detail header's Sync asks its "Sync the whole scope?" there when the read shows that it touches
  more than its skill, with every edited skill named in it. A row the read finds with nothing
  left to do (installed, or as the lock has it) goes by the whole scope's rule: asked only when
  another skill is changed on disk. The
  Retry of a failed Sync that was asked about runs as any Retry does (the banner goes when it
  starts); when another run ended while its question was open, the yes runs nothing and a toast
  says so (or that a command is running, when one is). The Retry of a failed "Reinstall from lock" asks the Security tab's "Reinstall … from
  the lock?" again when a skill it puts back is changed on disk. What stays open: the question
  lists the skills as that one read found them, so an edit made after it (while the question is
  open, or in the moment between the read and the CLI's own comparison) is not seen and is
  replaced; only the CLI can close this, by refusing to replace a modified skill unless told to.
  Not covered at all: the skills of a package that needs sync, which `status` prints as one row,
  so the app cannot know whether one was edited (such a package alone asks nothing in the
  toolbar; the detail header's Sync asks for it); and Add, Remove and Adopt, whose commands put
  back the same skills and so replace their edits silently, the same loss, with no question in
  the app: left for that CLI-side guard. Also not covered: the read cannot be cancelled (it ends
  with its commands or their time limit, also when the Review Update sheet is closed meanwhile,
  after which nothing is asked or run); a question that cannot be asked because the app-update
  or the onboarding sheet came up during the read runs nothing and says so in a toast; and a
  scope whose store went away during the read is dropped without a word, nothing of it being on
  screen.
- With a CLI that has the guard of spec D76 (`Capabilities.Feature.force`: it refuses to replace
  a skill edited in place, exit 6, unless `--force` names it), the points left open above close.
  Whether the CLI has it is asked of the binary, not read from its version (a build between two
  releases reports the release before it): once per located binary the app runs `install --help`,
  which runs nothing of the command, and looks for the flag; the answer holds for every scope. A
  probe that fails or times out means no, and the app behaves as the point above says: the
  whole-scope questions and the plain commands. A CLI that exits 6 all the same has the flag and
  is sent it from then on, in every scope.
  The yes to a question tells the run to replace exactly the skills that question listed as
  changed on disk (`--force=<skill>,…`; never the bare flag, which would also replace a skill
  edited after the read). A skill named that way which the same run drops from skills.lock is
  deleted, not replaced (an Update to a version that no longer has it), so Update's question
  says that it also removes such a skill. Update asks only about the edited skills of the
  packages it updates there, since that CLI leaves the others.
  A run the CLI refuses all the same shows no failure: the app asks "Replace edited files and
  run again?" in the window or in the sheet the run was started from. That happens when a skill
  was edited after the read, and to a run nothing asks about first when it changes the lock
  entry of an edited skill: an Add or an Adopt of one skill, an Update or a Remove after which a
  dependency resolves to another version. (A Remove of the edited skill's own package is not
  refused: the CLI keeps the folder and says so, as before.) The question names the run that
  stopped, lists every skill the new run replaces (the ones an earlier yes covered and the ones
  the CLI listed), and says so when the CLI could not read the history of skills.lock and a
  listed skill may only be out of date. The yes runs the same command again with those names;
  Cancel runs nothing, reports nothing and forgets the run (it stays in Activity). A dialog
  that goes without either button leaves the run with no banner and no Retry; a toast says
  that nothing was changed and why, it is not asked about again, and the next run replaces it.
  The banner's Retry of a run that failed after a yes for another reason (the network, exit 3)
  sends none of the names that yes covered: the CLI refuses over a skill that is still edited,
  and the app asks again, so no run is told to replace a skill without a question just before it. A banner an earlier failure left goes when a run is refused, since
  its Retry would no longer run what it reports. In that question a folder the CLI lists
  because it left skills.lock is neither asked about nor named, so the rerun keeps it as it
  does without the flag.
  The list is read from the CLI's message as `src/commands.rs` shapes it (`ModifiedSkills`,
  checked against that source by a test). Shown as a failure in the app's words instead: a
  message that does not read whole (Sync then asks about what the app sees as changed; after
  an Update, an Add or a Remove the banner also says to run that again), an item
  of Adopt All (its row says to adopt that skill on its own, which asks), and a refusal whose
  question cannot be asked because another sheet is up.
- The Add Skill sheet stays open after an add, so several skills can be added in one visit. The
  progress covers the body during the run; then the results are back with the same query, source
  filter and scroll position, the selection and the keyboard on the added row (the field keeps the
  keyboard after a typed source, a failure or a cancel), and the row reads Installed once the scope
  has refreshed. A result that names one skill of a package (skills.sh lists
  `github:owner/repo/skill`) reads Installed only when that skill is in the scope; while only other
  skills of the package of that name are, its description says which, and Add installs it next to
  them (`add` merges it into a GitHub entry's `skills` and resolves the entry again, so on a branch
  ref the package's other skills may move). When skills.toml has the package from another source,
  `add` replaces that entry: the preview warns and names the skills known to go. A result for a whole
  package reads Installed when the package is in the lock. One add at a time; the add that just
  succeeded is not offered again while the selection stays on its row and the rule, skills and name
  chosen are the same. Once the selection came back to it, it adds as any installed package does
  (`add` resolves the entry again and keeps its constraint), with its preview read again. The footer
  says what the last add added, worded and styled as its toast (a batch's words: `Added 3 results`),
  and from the second add on the count (`· 3 skills added`) once every add that named no skill is
  settled (G19), which is never truncated; VoiceOver reads them as one element and hears them
  after each add. A package a link put in the field, also after an add in the same visit, has the
  scope it would go to there instead, by name and path, until it is added. Cancel reads
  Done, except while a run is in flight, when it reads Cancel and stops
  that run only. No toast shows over the open sheet. When it closes (Done, Esc, or its scope going
  away): one add leaves its own toast, several leave one summary (`Added 3 skills to api`, each
  skill counted once; `Added skills to api` while the count is not known), and the skills list
  selects the first skill of the last add that added one, also when a refresh
  from before that add lands afterwards. A failed add stays in the preview pane with the CLI's hint;
  what was added before it stays counted. A skill that skills.toml renames is known to `status` only
  by its new name: its result does not read Installed, and an add that leaves the scope without the
  skill it named is neither worded, counted nor selected as that skill.
- A link (`skillcask://add?package=<vendor>/<name>`, spec D80) reaches the app through
  `application(_:open:)`, never as an argument. `LinkReceiver` reads the last URL of the bundle's own
  scheme; files opened with the app are ignored. No scene takes URLs itself
  (`handlesExternalEvents(matching: [])`), since SwiftUI would open another window for each. A URL
  that comes before the first window is held, the newest only, until that window attaches the stores.
- There is one main window for a link: the open one comes forward, a hidden app is shown again, a
  window in the Dock is restored, and a new window opens only when there is none. At launch, before
  a window has attached, and in a hidden app the receiver first waits up to a second for a window
  that is about to appear. On macOS 27 a launch by a link was observed to open the window by itself;
  the receiver's own way stays for a system that does not. While a file panel is up nothing is raised
  over it: the window comes forward once the panel closes.
- What becomes of a link is decided by `LinkInbox`, which is pure, from what keeps Add Skill from
  opening (`AppStore.addSkillBlock`, the same check as the toolbar's button and ⌘N). It opens the
  sheet by itself when nothing does, or as soon as the app has started and read the selected scope,
  within 10 s of its arrival; the strip says meanwhile what it waits for. A link that met anything
  else (a command, a sheet, an alert, a file panel, the onboarding, a scope that is not set up, not
  found or not readable) or ran out of time waits for a click, for good: it never opens a sheet
  later, also when the way is free again. A file panel counts at the link's arrival and again when Add
  Skill would open by itself: one that is up at that moment makes the link wait too, and the strip says
  that a file panel was open once nothing else keeps Add Skill from opening. One opened after the
  arrival and closed before then changes nothing. Show Preview opens nothing under a panel either, and
  the link stays as it was; its menu item stays enabled, since nothing tells the app when the panel
  closes. A panel is AppKit's modal window, so the stores ask `LinkReceiver` for it.
- One link is held, in memory. A newer one replaces it, valid or not; the same one again is judged
  anew, so it opens in an app that has become idle; one for the package the open sheet shows asks for
  nothing. A link that is not valid shows until Dismiss, a newer link, or the next Add Skill sheet.
- A waiting link's strip is above the list, or above the empty column of a scope without one, with
  the reason; Show Preview is enabled once Add Skill can open. The strip lies behind a sheet, so Review
  Update, Update All, Adopt, Find Projects, the app-update sheet and the onboarding say in one line at
  their top that the link waits. The system's alerts say nothing; the strip is there when they close.
  While Add Skill is open the strip is in that sheet instead: Show replaces the field and loads the
  preview, and is disabled while the sheet's own add runs.
- Skill › Show Link Preview (⇧⌘N) is the strip's Show Preview, or the open sheet's Load Preview, and
  enabled when that button is. While a link waits in the open sheet the item is disabled, and the key
  is that of the strip's Show. Skill › Dismiss Link is the strip's Dismiss, in the sheet too. The
  strip needs them: with macOS's Keyboard navigation off, Tab does not reach its buttons.
- An Add Skill sheet opened by a link has the package in the field and has looked nothing up. Its
  notice stands where a typed source's note does: "Opened from a link. Any web page can offer one.
  Check that acme/review-tools is the package you want."; after the add only the first sentence
  stays. The preview pane names the package over Load Preview, and the footer names the scope, a
  project with its path. Show Preview and Show are clicks in the app, so they load the preview at once.
- In a sheet whose field names a link's package, Return does nothing. Load Preview takes a click,
  ⇧⌘N, or Tab to it and Space; while a second link waits in the sheet, ⇧⌘N is its Show instead. Add
  takes a click or ⌘↩. The package is a link's while the text before the first `@`, trimmed, is a
  name that a link put into this sheet (`SearchStore.linkedPackage`): a version, a stray space,
  clearing and typing it again, or a second link in between change nothing.
  A constraint still being typed (`acme/review-tools@`) runs nothing. The click counts for the
  package as long as the sheet is open, so a constraint changed after it is looked up as in a typed
  sheet. Another name, a search or a `github:` source is the user's and behaves as typed.
- The field of a sheet opened from a link does not take the keyboard, since the user may still be
  typing elsewhere: it rests on an unseen view (`KeyboardRest`), where letters do nothing. Tab and
  Shift-Tab lead from there into the sheet's controls, a click into the field. AppKit builds no Tab
  order for a window that names its first responder, so that view has it built before the keyboard
  leaves it.
- VoiceOver hears of a waiting or invalid link once, whichever window shows it: the strip's title and
  text. These announcements have high priority, because the app comes forward at the same moment. In
  the sheet it hears "Opened from a link. Check that acme/review-tools is the package you want.", and
  "Preview of acme/review-tools loaded. 2 skills." after the lookup. The strip's buttons are a group
  named by its title.
- Tests cover the link's grammar, what becomes of a link in each state, the words, the receiver over
  a fake of AppKit's windows, and the sheet with real key events in a hosted window. Only the running
  app shows that macOS delivers a link and one window answers it, that a link is settled while a real
  file panel is still up, the Tab order with Keyboard navigation on, and what VoiceOver says: a test
  process is not active and has no key window. Try it with a build that has a scheme of its own
  ([README.md](README.md#build-the-app)).
- Add Skill's source filter is client-side over one `search` document: All, then one chip per
  allowed repository, skills.sh when searched and any other source the results name, each with its
  count. Single select; clicking the active chip goes back to All. The filter persists across
  queries within a sheet; a new sheet starts on All. A chip with no results is dimmed and disabled
  unless it is the active one. The Skills list's `FilterChipBar` dims Updates offline but keeps it
  clickable; this difference is on purpose, since a dead chip here could only show an empty list.
  Blocked repositories stay non-interactive pills after the chips; their results, and results
  without a source, count only in All. A filter with no results shows "No results from <source>"
  with Show All.
- Settings (⌘,) is the standard Settings window: CLI path and version, the skills.sh switch, GitHub
  sign-in (`auth set` / `auth remove`), the environment table, and the size of the adopted copies.
  Global (no board) lists every key of `-g config --json` with its layer and changes it through
  `-g config`, read-only where the environment wins, the system config.toml enforces the key (D60) or
  `allow-sources` holds a redacted URL. A key only the system file sets has no Unset: the user's file
  does not hold it.
- Settings › Updates never knows of a stored token by itself, only of this session's Save and Sign
  Out, and of GitHub's answers: after a check or a run of any scope met HTTP 401 the GitHub row reads
  "Token refused", after a 403 "Access denied", with Remove Token (not once this session removed it)
  and the token field, also when this session signed in. The note names the scopes it was for
  ("api, web and 3 more"), since a scope without GitHub packages checks fine with a bad token, and
  always says that a token from `auth.json`, `COMPOSER_AUTH`, `GITHUB_TOKEN` or `GH_TOKEN` is sent
  before the one saved here. A hint of the CLI, the same for all of them, takes the place of that and
  of the advice; one that Settings can follow reads "Enter a new one below."
- What ends such a refusal: saving or removing a token, in every scope, with its strips; nothing is
  checked (D53), and an answer about the old token that lands later is dropped. A refusal a check met
  also ends when GitHub answers a later check of that scope for the repository it had refused: the
  package is in `outdated` with a `latest` and no release time, which only a registry's package has.
  A refusal an install, update or add met does not end that way: no run's success tells whether it
  sent the token (a Sync that matches the lock contacts no host), and a check of a Composer registry
  never sends the token its downloads need. A failure for another reason (offline, a timeout, a rate
  limit) ends nothing.
- So "Token refused" and "Access denied" can outlive their cause, which never blocks a command: after
  a run was refused and the token was put right outside the app, also as the CLI's hint said, or
  authorised for SSO; after a check was refused for a package that then left the project, or whose
  repository has no version tag (no `latest`); and after an answer whose address names no repository
  (a renamed one answers from `/repositories/<id>/…`). Ways out: save a token, Remove Token, remove
  the project from the sidebar and add it again, choose the command-line tool again in Settings ›
  General, or relaunch.
- `outdated` names no source, so a refused `github:owner/repo` replaced by a package of the same name
  from git, or from a registry or an older CLI that gives no release time, ends a check's refusal at
  the next check.
- "Again" is per scope: only a scope refused before the token was replaced here says it, until GitHub
  answers a check of that scope for the repository it had refused to a check or a run, or the project
  or the command-line tool changes as above. Another scope's success leaves it.

## Safety

- Package content is data only. The app never runs anything from a package; it reveals package
  folders in Finder but never opens them, and opens a SKILL.md only in the plain-text editor.
- A link is untrusted: any web page can offer one. One exact form is read (`AddLink`), and nothing of
  any other is shown. A link fills a field and brings the window forward; the package is looked up
  only after a click in the app and added only by Add (spec D80). It cannot choose the scope, a
  version or a source.
- The app reads a SKILL.md itself only at the path `audit` reports, at most 256 KiB, with control
  and invisible characters escaped.
- Every child gets stdin closed, except `auth set`, whose token goes to the CLI on stdin and never
  on the command line, in a run record or in the Activity transcript.
- A project folder without skills.toml runs nothing but `init`, `projects`, `auth` and `--version`;
  the CLI would otherwise act on the nearest parent project.
- Whether a project's folder is on disk is one `stat` of its path, next to the one that looks for
  its skills.toml; nothing in the folder is read.
- Reads have time limits (2 min on disk, 15 min for the ones that talk to registries); mutations
  have none and are cancelled by the user.
- Environment (`EnvironmentPolicy`): no colour, no agent mode, `CI` removed, the usual install
  directories appended to `PATH`, nothing taken from a login shell. The Settings table cannot set
  policy, credentials, token hosts, TLS roots, `PATH`/`HOME`, loader or git variables; proxies and a
  few harmless `SKILLCASK_*` names are allowed. Run records list the names it applied, never values.

## Layout

- No `fixedSize(horizontal: false, vertical: true)` on text that can wrap in a split-view column outside
  a `List`, `ScrollView` or `GeometryReader`. In the sidebar's bottom inset on macOS 26 and 27 the
  `NavigationSplitView` was observed to take the column's minimum height from that content measured at
  zero width, where vertically fixed text wraps a letter per line and pushes every column out of the
  window. The inset (the U1 card and Open Folder…) also has the column's minimum width, so a fixed text
  there is measured at 180 pt. A single-line `.fixedSize()` label, such as a card header's, is fine.
- The detail column lays out at its 400 pt minimum (the `narrow…` renders of P2-6, P3-1, P3-3 and
  P3-7): a row of fixed columns beside a wrapping one is a layout that moves cells under the others
  when they do not fit (`VersionRows`, `AgentLines`), not a `Grid`, which gives the wrapping cell no
  width and runs past the column. The header's actions sit beside the name while both fit and under
  it otherwise (`DetailHeaderRow`); a name wider than the column is cut on one line. Such a layout
  never reports or places anything wider than it is offered, with one floor: `VersionRows` is never
  narrower than its label and version columns (242 pt), which are fixed. Offered less, it reports
  that width, so a zero-width probe measures the stacked row (113 pt tall), not the detail a letter
  per line (775 pt). In the minimum column the rows are offered 324 pt, so nothing is drawn at the
  floor.
- A switch between layouts by width keeps the views: one layout that places the same views (the
  Overview's `CardRows`, one or two columns), not `if` branches that rebuild them and lose their state
  (an open disclosure) at the break.
- Rows of cards full of wrapping text are not a flexible `HStack`: it measures each card at zero and
  infinite width as well as its share of the row, and every line breaks again for each: an avoidable
  extra cost each time the row is laid out. `CardRows` measures a card only at its column's width.

## Previews and renders

Every view state is registered in `Sources/SkillcaskUI/Previews/` (`PreviewRegistry`), drawn from
the sample data in `Sources/SkillcaskUI/Fixtures/` decoded through the real Core and Domain types.
`Scripts/render-previews.sh` runs the `SkillcaskRender` tool, which draws each entry offscreen in
light and dark at 2x into `.build/renders/<id>/{light,dark}/<state>.png` and fails on a missing or
blank PNG. Preview ids (`P1-1`, `P2-5`, `P3-8`, …) follow the build plan's task numbering and name
the render folders. `TokensPreview` (id `P1-1`) is the token sheet: every colour as a flat swatch
with its hex, for pixel checks. `SKILLCASK_UI_FIXTURES=1` starts the app on the fixtures with no
CLI.

The original design boards and the build log of this app are kept on the branch
`pr-assets/macos-gui` of the fork `wpazio/skillcask` (paths `design/` and `docs/handoff/`).
