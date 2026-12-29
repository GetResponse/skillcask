import SkillcaskDomain
import SwiftUI

/// The Scope Overview (S1, Overview and Overview-States boards): what the detail column shows when no row is
/// selected. A header on the window surface with the scope's name, its path, "Reveal in Finder", the agent pills
/// and the health strip; then, on the grouped surface, whatever `OverviewState` says: the six cards in a
/// rows of two (two columns that become one when the column is narrower than `twoColumnMinWidth`), their quiet
/// one-line forms in a healthy project, the skeleton while loading, the Set Up block for a folder without
/// skills.toml (My Skills before its first Set Up has its own words), the "Folder not found" block for a project
/// whose folder is not on disk, or the adopt banner and the add-a-project hint when the sidebar has no
/// project.
struct ScopeOverviewView: View {
    let store: ScopeStore
    /// The sidebar's manifest check; false shows the Set Up block.
    var isSetUp = true
    /// The same check found no folder; true shows the "Folder not found" block.
    var isMissing = false
    /// Previews: the partial-refresh strip starts with its Details open.
    var showsPartialDetails = false

    @Environment(ActionRunner.self) private var runner
    @Environment(AppStore.self) private var app
    @Environment(\.openSettings) private var openSettings

    /// Two cards of the list column's minimum (300) with the grid gap and the column padding on both sides: the
    /// Overview board's 700 pt column (cards 321 wide) keeps two, the 960 pt window's 380 pt column drops to one.
    static let twoColumnMinWidth = 2 * Size.listMinWidth + Spacing.cardGap + 2 * Size.columnPadding

    /// The Overview board's grid gap (`gap: 12px`, Overview) is `Spacing.cardGap` (10, Overview-States): the
    /// token wins.
    static let gridGap = Spacing.cardGap
    /// The header's `padding: 18px 24px 14px` and `gap: 2px` between name and path; off the scale, so named.
    static let headerTopPadding: CGFloat = 18
    static let headerBottomPadding: CGFloat = 14
    static let titleGap: CGFloat = 2
    /// The strip's `gap: 14px` between counts and `gap: 5px` between a dot and its words; off the scale.
    static let stripGap: CGFloat = 14
    static let stripDotGap: CGFloat = 5
    /// Overview-States Loading: the skeleton bar after "Checking this project…".
    static let loadingBarWidth: CGFloat = 120

    var body: some View {
        let state = self.state
        VStack(spacing: 0) {
            header(state)
            Rectangle()
                .fill(Color.separator)
                .frame(height: Size.hairline)
            GeometryReader { proxy in
                ScrollView {
                    content(state, columns: columns(for: proxy.size.width))
                        .padding(.horizontal, Size.columnPadding)
                        .padding(.vertical, Spacing.l)
                }
            }
            .background(Color.surfaceGrouped)
        }
    }

    // MARK: - Derived

    private var state: OverviewState {
        OverviewState.resolve(
            snapshot: store.snapshot, presentation: store.presentation, isSetUp: isSetUp, isMissing: isMissing,
            isPersonal: store.scope.isPersonal, hasProjects: !app.projects.isEmpty)
    }

    static func columnCount(for width: CGFloat) -> Int {
        width >= twoColumnMinWidth ? 2 : 1
    }

    /// A project with nothing to act on: Health, Updates and Security all collapse, so Sources, Policy and Agents
    /// take their one-line forms too (Overview-States Healthy: "cards collapse to one line each").
    static func isQuiet(_ snapshot: ScopeSnapshot) -> Bool {
        HealthCard.isCollapsed(snapshot) && UpdatesCard.isCollapsed(snapshot) && SecurityCard.isCollapsed(snapshot)
    }

    private func columns(for width: CGFloat) -> [GridItem] {
        Array(
            repeating: GridItem(.flexible(), spacing: Self.gridGap, alignment: .top),
            count: Self.columnCount(for: width))
    }

    /// Reveal in Finder: not while loading and not for My Skills (Overview-States draws neither), and not for a
    /// folder that is not there to reveal.
    private func showsReveal(_ state: OverviewState) -> Bool {
        switch state {
        case .loading, .folderMissing: false
        default: !store.scope.isPersonal
        }
    }

    // MARK: - Header

    /// `padding: 18px 24px 14px; gap: 10px` on the window surface.
    private func header(_ state: OverviewState) -> some View {
        VStack(alignment: .leading, spacing: Spacing.cardGap) {
            HStack(alignment: .center, spacing: Spacing.m) {
                VStack(alignment: .leading, spacing: Self.titleGap) {
                    Text(ShellCopy.name(of: store.scope))
                        .font(Font.Token.title)
                        .tracking(Font.Token.titleTracking)
                        .foregroundStyle(Color.textPrimary)
                    HStack(spacing: Spacing.s) {
                        Text(AppStore.subtitle(of: store.scope.root))
                            .font(Font.Token.mono)
                            .foregroundStyle(Color.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if showsReveal(state) {
                            Button(OverviewCopy.revealInFinder) { Workspace.reveal(store.scope.root) }
                                .buttonStyle(.plain)
                                .font(Font.Token.calloutMedium)
                                .foregroundStyle(Color.accent)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let targets = store.snapshot?.targets, isSetUp {
                    HStack(spacing: Spacing.inline) {
                        ForEach(targets.entries, id: \.self) { target in
                            Pill(ShellCopy.agentName(target), style: .agent)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(OverviewCopy.agentsLabel)
                }
            }
            strip(state.strip())
            if let partial = store.partialFailure, isSetUp {
                PartialRefreshStrip(partial, showsDetails: showsPartialDetails)
            }
            if let error = store.refreshError, store.snapshot != nil, isSetUp {
                PartialRefreshStrip(StripCopy.refreshFailed, error: error)
            }
            // Offline already has the list's strip.
            if let notice = CheckFailureNotice(store, settings: app.cliSettings), isSetUp {
                PartialRefreshStrip(notice) { app.showSettings(.updates) { openSettings() } }
            }
        }
        .padding(.top, Self.headerTopPadding)
        .padding(.horizontal, Size.columnPadding)
        .padding(.bottom, Self.headerBottomPadding)
        .background(Color.surfaceWindow)
    }

    /// The counts, then `Checked 4 min ago  Check Now` at the trailing end; the counts over the checked line when
    /// the column is narrow (the board's `flex-wrap: wrap`), and on as many lines as they need: a count moves to
    /// the next line whole, with its dot, and nothing else is drawn between two counts. Loading: spinner,
    /// words and a skeleton bar.
    @ViewBuilder private func strip(_ strip: OverviewStrip) -> some View {
        Group {
            if strip.isLoading {
                HStack(spacing: Spacing.cardGap) {
                    Spinner(label: strip.segments.first?.words)
                    SkeletonBar(width: Self.loadingBarWidth)
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Self.stripGap) {
                        counts(strip)
                        Spacer(minLength: Spacing.s)
                        checked(strip)
                    }
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        FlowLayout(spacing: Self.stripGap, lineSpacing: Spacing.xs) { counts(strip) }
                        checked(strip)
                    }
                }
            }
        }
        .font(Font.Token.callout)
        .foregroundStyle(Color.textSecondary)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(strip.sentence)
    }

    @ViewBuilder private func counts(_ strip: OverviewStrip) -> some View {
        ForEach(strip.segments, id: \.self) { segment in
            HStack(spacing: Self.stripDotGap) {
                switch segment.dot {
                case .severity(let severity): StatusDot(severity)
                case .notSetUp: StatusDot.notSetUp
                case nil: EmptyView()
                }
                segmentText(segment).fixedSize()
            }
        }
    }

    /// `<strong>3</strong> need sync`: the number in primary semibold.
    private func segmentText(_ segment: OverviewStrip.Segment) -> Text {
        guard let number = segment.number else { return Text(segment.words) }
        return Text("\(number)").font(Font.Token.calloutSemibold).foregroundStyle(Color.textPrimary)
            + Text(" " + segment.words)
    }

    @ViewBuilder private func checked(_ strip: OverviewStrip) -> some View {
        if let checked = strip.checked {
            HStack(spacing: Spacing.s) {
                Text(checked).fixedSize()
                if strip.showsCheckNow {
                    Button(OverviewCopy.checkNow) { Task { await store.checkUpdates() } }
                        .buttonStyle(.plain)
                        .font(Font.Token.calloutSemibold)
                        .foregroundStyle(Color.accent)
                        .fixedSize()
                        .disabled(!store.canCheckUpdates)
                }
            }
        }
    }

    // MARK: - Content

    @ViewBuilder private func content(_ state: OverviewState, columns: [GridItem]) -> some View {
        switch state {
        case .loading:
            OverviewSkeleton(columns: columns)
        case .failed(let error):
            FailureBanner(ErrorCopy.message(for: error), onRetry: { Task { await store.refresh() } })
        case .notSetUp:
            block(.notSetUp(store.scope, manifest: AppStore.subtitle(of: app.manifest(of: store.scope))))
        case .folderMissing:
            block(.folderMissing(path: AppStore.subtitle(of: store.scope.root)))
        case .noProjects(let snapshot):
            noProjects(snapshot)
        case .ready(let snapshot):
            cardRows(snapshot, columns: columns.count)
        }
    }

    /// The dashed block of a scope with nothing to show yet; its first action is the primary one.
    private func block(_ block: SetUpBlock) -> some View {
        EmptyState(
            icon: block.icon, title: block.title, body: block.body,
            actions: block.actions.enumerated()
                .map { index, action in
                    let (title, hint, perform) = button(for: action)
                    let made: EmptyState.Action =
                        index == 0
                        ? .primary(title, shortcutHint: hint, perform: perform)
                        : .secondary(title, shortcutHint: hint, perform: perform)
                    return made.disabled(isDisabled(action))
                },
            style: .dashed, textWidth: EmptyState.notSetUpTextWidth)
    }

    /// Set Up waits for a run (or the read in front of one) as every run does; Remove from Sidebar for a sheet
    /// pinned to the scope or a read of it (`AppStore.canRemoveFromSidebar`). Both would do nothing if pressed.
    private func isDisabled(_ action: SetUpBlock.Action) -> Bool {
        switch action {
        case .setUp: runner.isRunning
        case .openFolder: false
        case .removeFromSidebar: !app.canRemoveFromSidebar(store.scope)
        }
    }

    private func button(for action: SetUpBlock.Action) -> (title: String, hint: String?, perform: () -> Void) {
        switch action {
        case .setUp: (EmptyCopy.setUp, nil, { Task { await app.setUp(store, runner: runner) } })
        case .openFolder: (EmptyCopy.openFolder, EmptyCopy.openFolderShortcut, openFolder)
        case .removeFromSidebar: (EmptyCopy.removeFromSidebar, nil, { app.removeFromSidebar(store.scope) })
        }
    }

    /// Overview-States "No projects yet": the adopt banner, then the add-a-project hint block.
    private func noProjects(_ snapshot: ScopeSnapshot) -> some View {
        VStack(spacing: Self.gridGap) {
            if let banner = AdoptBanner(snapshot.entries) {
                MessageStrip(
                    banner.kind, text: banner.text,
                    trailing: .button(StripCopy.review) { Self.reviewNotManaged(in: store) })
            }
            EmptyState(
                icon: "folder.badge.plus", title: EmptyCopy.noProjectsTitle, body: EmptyCopy.noProjectsBody,
                actions: [
                    .primary(EmptyCopy.openFolder, shortcutHint: EmptyCopy.openFolderShortcut, perform: openFolder),
                    .secondary(EmptyCopy.findProjects, perform: findProjects),
                ],
                style: .dashed, textWidth: EmptyState.noProjectsTextWidth)
        }
    }

    /// The six cards in rows that measure their height (`CardRows`): the cards of a row stretch to the taller one
    /// and a wrapping cell never makes a row draw taller than it was measured (a `LazyVGrid` row overlapped the
    /// next one). The same six cards in one or two columns, so a column change keeps them.
    private func cardRows(_ snapshot: ScopeSnapshot, columns: Int) -> some View {
        let quiet = Self.isQuiet(snapshot)
        return CardRows(columns: columns, spacing: Self.gridGap) {
            health(snapshot)
            updates(snapshot)
            security(snapshot)
            SourcesCard(snapshot: snapshot, isCompact: quiet)
            PolicyCard(snapshot: snapshot, isCompact: quiet)
            AgentsCard(snapshot: snapshot, agents: store.agentIndex, isCompact: quiet)
        }
    }

    private func health(_ snapshot: ScopeSnapshot) -> some View {
        HealthCard(
            snapshot: snapshot, isStale: store.isSnapshotStale, isBusy: runner.isRunning,
            onRepair: { runner.start(.repair, in: store) },
            onSync: { app.sync(store, runner: runner) }, onCheckAgain: { runner.start(.check, in: store) },
            onTitleTap: { show(Self.filter(for: .health)) })
    }

    private func updates(_ snapshot: ScopeSnapshot) -> some View {
        UpdatesCard(
            snapshot: snapshot, onTitleTap: { show(Self.filter(for: .updates)) },
            onReviewAll: { app.request(.updateAll) }, onReview: { app.request(.update(package: $0)) })
    }

    private func security(_ snapshot: ScopeSnapshot) -> some View {
        SecurityCard(snapshot: snapshot, onTitleTap: { show(Self.filter(for: .security)) })
    }

    // MARK: - Actions

    /// The cards whose title opens the filtered list.
    enum LinkedCard: CaseIterable {
        case health
        case updates
        case security
    }

    /// "Every card title links to the filtered list (Needs attention / Updates)."
    static func filter(for card: LinkedCard) -> Filter {
        switch card {
        case .health, .security: .needsAttention
        case .updates: .updates
        }
    }

    private func show(_ filter: Filter) {
        Self.show(filter, in: store)
    }

    /// A card title: the list shows `filter` and no row stays selected.
    static func show(_ filter: Filter, in store: ScopeStore) {
        store.clearSelection()
        store.filter = filter
    }

    /// The adopt banner's Review (Flow-F1 step 3): the Untracked chip, and its first adoptable row without
    /// findings selected (the detail loads it through its `.task(id: selection)`), else, when every adoptable row
    /// has findings, the first of those. A search query that hides every such row is cleared first.
    static func reviewNotManaged(in store: ScopeStore) {
        store.filter = .notManaged
        let isClean = { (entry: SkillEntry) in entry.health == .notManaged(adoptable: true) }
        let hasClean = store.snapshot?.entries.contains(where: isClean) ?? false
        let isTarget = hasClean ? isClean : { $0.isAdoptable }
        if !store.visibleEntries.contains(where: isTarget) {
            store.query = ""
        }
        store.selection = store.visibleEntries.first(where: isTarget)?.id
    }

    private func openFolder() {
        if let folder = Workspace.chooseFolder(prompt: EmptyCopy.openFolder) {
            app.open(folder: folder)
        }
    }

    private func findProjects() {
        if let folder = Workspace.chooseFolder(prompt: EmptyCopy.findProjects) {
            app.request(.findProjects(root: folder))
        }
    }
}
