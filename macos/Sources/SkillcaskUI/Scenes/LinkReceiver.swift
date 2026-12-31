import AppKit
import SkillcaskDomain

/// Takes the URLs macOS opens the app with, from the application delegate to the stores, and makes sure there is a
/// main window to show them on.
///
/// No scene takes URLs itself (`handlesExternalEvents(matching: [])` in `SkillcaskApp`): SwiftUI would open another
/// window for each. So a launch by a link opens no window either, unless macOS restores one, and this class opens
/// it. A URL can come before the first window exists; it is held until that window attaches the stores.
@MainActor public final class LinkReceiver {
    /// What the receiver asks of AppKit; tests give their own.
    struct System {
        /// Brings the main window forward; false when there is none.
        var bringForward: @MainActor () -> Bool
        var isHidden: @MainActor () -> Bool
        var unhide: @MainActor () -> Void
        /// A window or panel runs modally (the open panels of `Workspace`).
        var isModal: @MainActor () -> Bool

        static let live = System(
            bringForward: Workspace.bringMainWindowForward, isHidden: { NSApp.isHidden },
            unhide: { NSApp.unhide(nil) }, isModal: { NSApp.modalWindow != nil })
    }

    typealias Delivery = (AddLink, LinkArrival) -> Void

    /// How often a window that is about to appear is looked for: for a second at the default `interval`.
    static let attempts = 20

    private let scheme: String
    private let interval: Duration
    private let system: System
    private var openMainWindow: (() -> Void)?
    private var deliver: Delivery?
    /// The newest link that came before `attach(_:)`.
    private var held: (link: AddLink, arrival: LinkArrival)?
    /// The search for a main window in flight: links that come meanwhile are answered by the same window.
    private(set) var showing: Task<Void, Never>?

    /// The running app's receiver, for the scheme its bundle registers.
    public convenience init() {
        self.init(scheme: Self.scheme(in: Bundle.main.infoDictionary))
    }

    init(scheme: String, interval: Duration = .milliseconds(50), system: System = .live) {
        self.scheme = scheme
        self.interval = interval
        self.system = system
    }

    /// The first URL scheme an Info.plist registers (`bundle.sh`); the released one without any, as in `swift run`.
    static func scheme(in info: [String: Any]?) -> String {
        let types = info?["CFBundleURLTypes"] as? [[String: Any]]
        let schemes = types?.first?["CFBundleURLSchemes"] as? [String]
        return schemes?.first ?? AddLink.defaultScheme
    }

    /// A file panel is up now: no link may open a sheet behind it. Asked of AppKit as its modal window, which in this app
    /// only a file panel is.
    var isBehindPanel: Bool { system.isModal() }

    /// macOS opened the app with `urls`: files and folders too (`open -a`), which are no links and change nothing.
    /// Only one link is ever pending, so only the last one is read.
    public func receive(_ urls: [URL]) {
        guard let url = urls.last(where: { $0.scheme?.lowercased() == scheme.lowercased() }) else { return }
        let link = AddLink(url.absoluteString, scheme: scheme)
        let arrival = LinkArrival(isBehindPanel: isBehindPanel)
        // Before the first window, or while the app is hidden, a window may be about to come back.
        let isHidden = system.isHidden()
        let mayAppear = deliver == nil || isHidden
        if isHidden {
            system.unhide()
        }
        if let deliver {
            deliver(link, arrival)
        } else {
            held = (link, arrival)
        }
        showMainWindow(waiting: mayAppear)
    }

    /// `open` opens a main window. From `SkillcaskCommands`: the menu bar has an `openWindow` while no window is open.
    func openWindows(with open: @escaping () -> Void) {
        openMainWindow = open
    }

    /// The main window is up: `deliver` gets the link held since the launch and every later one.
    func attach(_ deliver: @escaping Delivery) {
        self.deliver = deliver
        if let held {
            self.held = nil
            deliver(held.link, held.arrival)
        }
    }

    /// Brings the main window forward, or opens one when there is none, after waiting for it when it may appear by
    /// itself. Never over a file panel: once that is closed, since AppKit says nothing of the end of a modal session.
    private func showMainWindow(waiting mayAppear: Bool) {
        guard showing == nil else { return }
        showing = Task {
            defer { showing = nil }
            while system.isModal() {
                try? await Task.sleep(for: interval)
            }
            guard await !comesForward(attempts: mayAppear ? Self.attempts : 1) else { return }
            openMainWindow?()
            _ = await comesForward(attempts: Self.attempts)
        }
    }

    private func comesForward(attempts: Int) async -> Bool {
        for attempt in 1...attempts {
            if system.bringForward() { return true }
            if attempt < attempts {
                try? await Task.sleep(for: interval)
            }
        }
        return false
    }
}
