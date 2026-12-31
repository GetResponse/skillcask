import SwiftUI

/// The window's middle column: the skills list, or the empty column (which still shows a failed run's banner), under
/// the strip of a link that waits for a click, with the Activity drawer (S15) at its bottom when shown.
struct ListColumn: View {
    @Environment(AppStore.self) private var app
    @Environment(ActionRunner.self) private var runner

    var body: some View {
        ActivityPane {
            VStack(spacing: 0) {
                // While Add Skill is open the strip is in that sheet.
                if let offer = app.linkOffer(runner: runner), offer.place == .list {
                    LinkStrip(
                        offer: offer, onShow: { app.showLink(runner: runner) },
                        onDismiss: { app.links.dismiss() }
                    )
                    .padding(.horizontal, Spacing.s)
                    .padding(.top, Spacing.s)
                }
                if let store = app.selectedStore, app.isSetUp(store.scope) {
                    SkillListView(store: store)
                } else {
                    NotSetUpColumn()
                }
            }
            .background(Color.surfaceWindow)
        }
    }
}
