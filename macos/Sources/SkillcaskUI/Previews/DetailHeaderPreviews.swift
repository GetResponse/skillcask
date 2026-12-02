import SkillcaskDomain
import SwiftUI

extension PreviewRegistry {
    /// The detail header in the Main board's state (pdf, update) and every Detail-States header: project,
    /// dependency, not managed with a known and an unknown source, abandoned, up to date, and offline (pdf from
    /// the offline snapshot, where `outdated` never answered).
    ///
    /// The state line states `status.state` (`DetailHeader.stateHealth`), so `project` and
    /// `notManagedUnknown` read "Project skill" / "Not managed" although their fixtures carry findings.
    /// `projectClean` is my-notes without findings and renders the same line. `notManaged` (caveman in the api
    /// project) is a planned shape: 0.9.4 reports not managed skills in the personal scope only. `narrow` is the
    /// header at `Size.detailMinWidth` with the longest name of the fixtures, cut on one line beside Remove…;
    /// `narrowUpdate` is review-pr there, whose name and two buttons do not fit one row: the buttons go under
    /// the name with their titles whole.
    static let detailHeader: [Entry] = [
        Entry(id: "P2-6", state: "update", size: CGSize(width: 600, height: 260)) {
            AnyView(DetailHeaderSample(entry: DesignFixtures.pdf))
        },
        // The fixing primary (no board): Sync for a skill that is not installed, Repair after the note of a
        // project skill whose store link is broken, and Sync disabled while another run is in flight.
        Entry(id: "P2-6", state: "sync", size: CGSize(width: 600, height: 200)) {
            AnyView(DetailHeaderSample(entry: DesignFixtures.agentsJiraSyntax, snapshot: DesignFixtures.agents))
        },
        Entry(id: "P2-6", state: "repair", size: CGSize(width: 600, height: 200)) {
            AnyView(DetailHeaderSample(entry: DesignFixtures.agentsNotes, snapshot: DesignFixtures.agents))
        },
        Entry(id: "P2-6", state: "syncBusy", size: CGSize(width: 600, height: 200)) {
            AnyView(
                DetailHeaderSample(entry: DesignFixtures.agentsJiraSyntax, snapshot: DesignFixtures.agents, busy: true))
        },
        Entry(id: "P2-6", state: "project", size: CGSize(width: 600, height: 200)) {
            AnyView(DetailHeaderSample(entry: DesignFixtures.myNotes))
        },
        Entry(id: "P2-6", state: "projectClean", size: CGSize(width: 600, height: 200)) {
            AnyView(DetailHeaderSample(entry: cleanProject))
        },
        Entry(id: "P2-6", state: "dependency", size: CGSize(width: 600, height: 200)) {
            AnyView(
                DetailHeaderSample(
                    entry: DesignFixtures.safeRefactor,
                    requiredBy: DesignFixtures.api.requirerSkills(of: DesignFixtures.safeRefactor)))
        },
        Entry(id: "P2-6", state: "notManaged", size: CGSize(width: 600, height: 200)) {
            AnyView(DetailHeaderSample(entry: DesignFixtures.caveman))
        },
        Entry(id: "P2-6", state: "notManagedUnknown", size: CGSize(width: 600, height: 200)) {
            AnyView(DetailHeaderSample(entry: DesignFixtures.standupSummary))
        },
        Entry(id: "P2-6", state: "abandoned", size: CGSize(width: 600, height: 200)) {
            AnyView(DetailHeaderSample(entry: DesignFixtures.legacyLint))
        },
        Entry(id: "P2-6", state: "upToDate", size: CGSize(width: 600, height: 200)) {
            AnyView(DetailHeaderSample(entry: DesignFixtures.commitMessage))
        },
        Entry(id: "P2-6", state: "offline", size: CGSize(width: 600, height: 200)) {
            AnyView(
                DetailHeaderSample(entry: DesignFixtures.entry("pdf", in: DesignFixtures.apiOffline), offline: true))
        },
        Entry(id: "P2-6", state: "narrow", size: CGSize(width: Size.detailMinWidth, height: 260)) {
            AnyView(DetailHeaderSample(entry: DesignFixtures.jiraCommunication))
        },
        Entry(id: "P2-6", state: "narrowUpdate", size: CGSize(width: Size.detailMinWidth, height: 260)) {
            AnyView(DetailHeaderSample(entry: DesignFixtures.reviewPr))
        },
    ]
}

/// my-notes with its audit findings taken away: the Detail-States "Project skill" state line.
private let cleanProject: SkillEntry = {
    let notes = DesignFixtures.myNotes
    return SkillEntry(
        id: notes.id, name: notes.name, kind: notes.kind, source: notes.source, version: notes.version,
        state: notes.state, health: .projectSkill, update: notes.update, findings: [], path: notes.path,
        description: notes.description)
}()

/// One header at detail-column width on the window surface, the Overview tab selected.
private struct DetailHeaderSample: View {
    let entry: SkillEntry
    var offline = false
    var requiredBy: [String]? = nil
    /// The scope the entry is read in, for the states with something to fix; nil draws the header without a reach.
    var snapshot: ScopeSnapshot? = nil
    var busy = false
    @State private var tab = DetailTab.overview

    var body: some View {
        DetailHeader(
            entry: entry, isOffline: offline, selectedTab: $tab, requiredBy: requiredBy,
            agents: snapshot.map { DesignFixtures.agentReach(of: entry, in: $0, scope: Boot.apiScope) } ?? .none,
            snapshot: snapshot, isBusy: busy
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.surfaceWindow)
    }
}
