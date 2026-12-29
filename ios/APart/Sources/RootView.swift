import SwiftUI

enum AppTab: Hashable { case pc, settings }

struct RootView: View {
    @EnvironmentObject private var store: Store
    @State private var tab: AppTab = .pc
    @State private var openHelp = false

    var body: some View {
        TabView(selection: $tab) {
            Tab(L(.tabComputer), systemImage: "desktopcomputer", value: AppTab.pc) {
                HomeView()
            }
            Tab(L(.settings), systemImage: "gearshape", value: AppTab.settings) {
                SettingsView(openHelp: $openHelp)
            }
        }
        .onAppear {
            guard Store.isDemo else { return }
            switch UserDefaults.standard.string(forKey: "uiDemoMode") {
            case "settings", "settingsAV1", "outdatedSettings": tab = .settings
            case "help": tab = .settings; openHelp = true
            default: break
            }
        }
    }
}
