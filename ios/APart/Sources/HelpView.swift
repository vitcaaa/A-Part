import SwiftUI

struct HelpView: View {
    @EnvironmentObject private var store: Store

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                card(.guidePcTitle, "desktopcomputer", .guidePc)
                card(.guideRouterTitle, "wifi.router", .guideRouter)
                card(.guideBiosTitle, "cpu", .guideBios)
                card(.guidePhoneTitle, "iphone", .guidePhone)
                card(.guideGesturesTitle, "hand.draw", .guideGestures)
                card(.guideLockTitle, "lock.display", .guideLock)
                card(.guideSecurityTitle, "lock.shield", .guideSecurity)
            }
            .padding(20)
        }
        .background(Theme.Background())
        .navigationTitle(L(.guide))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func card(_ title: S, _ icon: String, _ text: S) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(L(title), systemImage: icon).font(.headline)
            Text(L(text)).font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
    }
}
