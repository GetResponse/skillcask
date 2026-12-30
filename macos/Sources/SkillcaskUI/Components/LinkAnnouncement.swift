import SwiftUI

extension AccessibilityNotification.Announcement {
    /// About a link: the app comes forward for it, and what VoiceOver says about that window must not cut it off.
    static func link(_ text: String) -> Self {
        var said = AttributedString(text)
        said.accessibilitySpeechAnnouncementPriority = .high
        return Self(said)
    }
}
