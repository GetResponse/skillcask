import SwiftUI

/// The strip of a link that waits for a click, or of one that is not valid (`LinkOffer`): over the skills list,
/// with its buttons under the text as the failure banner has them, or on one line in an open Add Skill sheet.
struct LinkStrip: View {
    let offer: LinkOffer
    let onShow: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        strip
            // The buttons' group for VoiceOver: "Show" alone does not say what it shows.
            .accessibilityElement(children: .contain)
            .accessibilityLabel(offer.title)
    }

    @ViewBuilder private var strip: some View {
        let dismiss = MessageStrip.Trailing.button(LinkCopy.dismiss, action: onDismiss)
        let isInList = offer.place == .list
        let density: MessageStrip.Density = isInList ? .banner : .sheet
        if offer.package == nil {
            MessageStrip(
                .warning, title: offer.title, text: offer.text, density: density, trailing: dismiss,
                controlsBelow: isInList)
        } else {
            MessageStrip(
                .info, title: offer.title, text: offer.text, density: density, secondary: dismiss,
                trailing: .button(isInList ? LinkCopy.showPreview : LinkCopy.show, action: onShow),
                isTrailingEnabled: offer.canShow, trailingShortcut: isInList ? nil : SkillcaskCommands.linkShortcut,
                controlsBelow: isInList)
        }
    }
}
