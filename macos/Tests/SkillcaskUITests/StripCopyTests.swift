import SkillcaskCore
import SkillcaskDomain
import Testing

@testable import SkillcaskUI

/// The strips say what the boards say, the adoptable count reads in the singular for one skill, each kind
/// draws its severity, and a strip has a trailing control only when the caller gives one with words.
@Suite struct StripCopyTests {
    @Test func boardSentencesAreVerbatim() {
        #expect(StripCopy.offlineHeader == "Offline: updates can’t be checked. Lock status is current.")
        #expect(StripCopy.offlineTitle == "Offline.")
        #expect(
            StripCopy.offlineBody == "Updates and details need a network connection; what the lock knows is shown.")
        #expect(
            StripCopy.invisibleCharacters
                == "This file contains invisible or direction-changing characters; they are shown escaped as "
                + "‹U+202E›. An agent reads them; you would not.")
        #expect(StripCopy.invisibleCharacters.contains(StripCopy.escapedOverride))
        #expect(StripCopy.seeSecurity == "See Security")
        #expect(StripCopy.review == "Review")
        #expect(
            StripCopy.detailsOffline
                == "Details need a network connection. Description, license, versions and dependencies will load "
                + "when you are back online.")
    }

    @Test func adoptablePluralises() {
        #expect(StripCopy.adoptable(count: 9) == "9 skills here can be adopted.")
        #expect(StripCopy.adoptable(count: 1) == "1 skill here can be adopted.")
    }

    /// The CLI's state word is alarming on screen; the app's own texts about such a skill do not use it.
    @Test func theAppNeverSaysNotManaged() {
        let folder = "~/adopted/"
        var texts: [String] = [
            StripCopy.adoptable(count: 2), StripCopy.review, OverviewCopy.untrackedWord,
            Labels.health(.notManaged(adoptable: true)), Labels.health(.notManaged(adoptable: false)),
            Labels.kind(.notManaged(adopt: nil)), Labels.kind(.notManaged(adopt: "github:o/r")),
            DetailCopy.noPackageRecorded, DetailCopy.adopt, DetailOverviewCopy.sourceUnknownTitle,
            DetailOverviewCopy.sourceUnknownBody, SecurityCopy.notAuditedTitle, SecurityCopy.notAuditedNotManaged,
            RemoveCopy.refusal(.notManaged("x")), EmptyCopy.noSkillsBody, EmptyCopy.noProjectsTitle,
            EmptyCopy.noProjectsBody, ShellCopy.adopt, OnboardingCopy.missingTitle, OnboardingCopy.missingBody,
        ]
        texts += [
            AdoptCopy.adoptAllMenu, AdoptCopy.knownBody(skill: "x", folder: folder), AdoptCopy.knownLabel,
            AdoptCopy.knownNote(skill: "x"), AdoptCopy.unknownBody(folder: folder), AdoptCopy.sourceLabel,
            AdoptCopy.placeholder, AdoptCopy.differs(folder: folder), AdoptCopy.sourceUnknown, AdoptCopy.needsSource,
            AdoptCopy.batchBody(known: 9, unknown: 3, folder: folder), AdoptCopy.runsOneAtATime,
            AdoptCopy.cancelStopsAfterCurrent, AdoptCopy.nothingToAdopt, AdoptCopy.projectBody(skills: ["x"]),
        ]
        texts += SkillRowActions.MenuItem.allCases.map(ListCopy.title)
        texts += Filter.allCases.flatMap { [FilterCopy.title($0), ListCopy.nothingIn($0)] }
        for securityChecks in [false, true] {
            texts.append(DetailOverviewCopy.installedByAnotherTool(from: "github:o/r", securityChecks: securityChecks))
        }
        for reach in [nil, DesignFixtures.caveman.reach] {
            texts.append(DetailOverviewCopy.security(findings: 0, notManaged: true, offline: false, reach: reach))
        }
        for skills in [["x"], ["x", "y"]] {
            texts += [RemoveCopy.notManagedTitle(skills), RemoveCopy.notManagedBody(skills)]
        }
        for text in texts {
            let lowercased = text.lowercased()
            #expect(!lowercased.contains("not managed") && !lowercased.contains("not manage "), "\(text)")
            #expect(!lowercased.contains("local skill"), "\(text)")
        }
    }

    @Test func abandonedNamesTheReplacement() {
        #expect(StripCopy.abandoned(replacement: "acme/lint2") == "This package is abandoned. Use acme/lint2 instead.")
        #expect(StripCopy.abandoned(replacement: nil) == "This package is abandoned.")
        #expect(StripCopy.abandoned(replacement: "") == "This package is abandoned.")
        #expect(StripCopy.abandoned(InfoDocument.Abandoned?.none) == nil)
        #expect(StripCopy.abandoned(.withoutReplacement) == "This package is abandoned.")
        #expect(StripCopy.abandoned(.replacedBy("acme/lint2")) == "This package is abandoned. Use acme/lint2 instead.")
        #expect(StripCopy.addReplacement("acme/lint2") == "Add acme/lint2…")
    }

    @Test @MainActor func legacyLintFixtureNamesItsReplacement() {
        #expect(DesignFixtures.legacyLintInfo.abandoned == .replacedBy("acme/lint2"))
    }

    @Test func kindMapsToSeverity() {
        #expect(MessageStrip.Kind.info.severity == .update)
        #expect(MessageStrip.Kind.warning.severity == .warning)
        #expect(MessageStrip.Kind.error.severity == .error)
        #expect(MessageStrip.symbol(for: .info) == "info.circle")
        #expect(MessageStrip.symbol(for: .warning) == "exclamationmark.triangle")
        #expect(MessageStrip.symbol(for: .error) == "xmark.circle")
    }

    @Test @MainActor func trailingControlNeedsACallerAndWords() {
        #expect(MessageStrip(.info, text: StripCopy.offlineHeader, density: .compact).trailingTitle == nil)
        #expect(
            MessageStrip(.warning, text: "x", trailing: .button(StripCopy.review, action: {})).trailingTitle
                == "Review")
        #expect(
            MessageStrip(.warning, text: "x", trailing: .link(StripCopy.seeSecurity, action: {})).trailingTitle
                == "See Security")
        #expect(MessageStrip(.warning, text: "x", trailing: .button("", action: {})).trailingTitle == nil)
        #expect(
            MessageStrip(.neutral, text: "x", trailing: .accentLink("Show caveman", action: {})).trailingTitle
                == "Show caveman")
        #expect(MessageStrip.Kind.neutral.severity == .neutral)
    }
}
