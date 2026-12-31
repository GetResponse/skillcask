import AppKit
import SwiftUI

/// Where the keyboard is when a link opened the Add Skill sheet: on a view nobody sees, so that what the user was
/// typing elsewhere edits nothing, and a Return still held from the browser's question does nothing, without a beep. Tab and Shift-Tab go from it to the sheet's first and last control.
///
/// AppKit gives a new window's keyboard to its first field, unless the window names another view. It then takes the
/// Tab order for hand-made and builds none, so this view has it built before the keyboard leaves it.
struct KeyboardRest: NSViewRepresentable {
    /// Read when the sheet opens; a sheet that opens without it is as AppKit makes it.
    let isWanted: Bool

    func makeNSView(context: Context) -> RestView {
        RestView(isWanted: isWanted)
    }

    func updateNSView(_ view: RestView, context: Context) {}

    final class RestView: NSView {
        private let isWanted: Bool

        init(isWanted: Bool) {
            self.isWanted = isWanted
            super.init(frame: .zero)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { nil }

        override var acceptsFirstResponder: Bool { isWanted }
        /// Tab never comes back here.
        override var canBecomeKeyView: Bool { false }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if isWanted {
                window?.initialFirstResponder = self
            }
        }

        override func keyDown(with event: NSEvent) {
            switch event.specialKey {
            case .tab: leave { $0.selectKeyView(following: $1) }
            case .backTab: leave { $0.selectKeyView(preceding: $1) }
            case .carriageReturn, .enter: break
            default: super.keyDown(with: event)
            }
        }

        /// A click into the field, too, leaves with the Tab order built.
        override func resignFirstResponder() -> Bool {
            window?.recalculateKeyViewLoop()
            return super.resignFirstResponder()
        }

        private func leave(_ select: (NSWindow, NSView) -> Void) {
            guard let window, let content = window.contentView else { return }
            window.recalculateKeyViewLoop()
            select(window, content)
        }
    }
}
