import SwiftUI

struct LanguageView: View {
    @EnvironmentObject private var store: Store

    var body: some View {
        ZStack {
            Theme.Background()
            VStack(spacing: 28) {
                LogoTile(size: 56)
                VStack(spacing: 6) {
                    Text("A/Part").font(.largeTitle.weight(.bold))
                    Text(L(.chooseLanguage)).font(.headline).foregroundStyle(.secondary)
                }
                VStack(spacing: 10) {
                    ForEach(AppLanguage.allCases) { l in
                        Button { store.language = l } label: {
                            HStack {
                                Text(l.title).font(.body.weight(.semibold))
                                Spacer()
                                Image(systemName: "checkmark").font(.body.weight(.bold)).foregroundStyle(Theme.accent)
                                    .opacity(l == store.language ? 1 : 0)
                            }
                            .padding(.horizontal, 20).padding(.vertical, 16)
                            .contentShape(.capsule)
                        }
                        .buttonStyle(.plain)
                        .glassEffect(l == store.language ? .regular.tint(Theme.indigo.opacity(0.5)).interactive() : .regular.interactive(), in: .capsule)
                        .accessibilityIdentifier("language-\(l.rawValue)")
                    }
                }
                Button { withAnimation { store.languageChosen = true } } label: {
                    Text(L(.continueButton)).font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.glassProminent)
                .accessibilityIdentifier("language-continue")
            }
            .frame(maxWidth: 380)
            .padding(24)
        }
    }
}
