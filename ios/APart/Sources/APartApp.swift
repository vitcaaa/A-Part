import SwiftUI

@main
struct APartApp: App {
    @StateObject private var store = Store()

    var body: some Scene {
        WindowGroup {
            Group {
                if store.languageChosen { RootView() } else { LanguageView() }
            }
                .environmentObject(store)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
    }
}

enum Theme {
    static let indigo = Color(red: 0.35, green: 0.31, blue: 0.93)
    static let cyan = Color(red: 0.09, green: 0.71, blue: 1.0)
    static let accent = Color(red: 0.45, green: 0.62, blue: 1.0)
    static let online = Color(red: 0.25, green: 0.85, blue: 0.5)

    struct Background: View {
        var body: some View {
            Color(red: 0.03, green: 0.04, blue: 0.09)
                .overlay {
                    ZStack {
                        Circle().fill(Theme.indigo.opacity(0.55)).frame(width: 420, height: 420).blur(radius: 110).offset(x: -140, y: -260)
                        Circle().fill(Theme.cyan.opacity(0.40)).frame(width: 380, height: 380).blur(radius: 120).offset(x: 170, y: 120)
                        Circle().fill(Color.purple.opacity(0.25)).frame(width: 300, height: 300).blur(radius: 120).offset(x: -80, y: 420)
                    }
                }
                .clipped()
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
    }
}

struct LogoMark: View {
    var size: CGFloat = 44
    var body: some View {
        Canvas { ctx, s in
            let k = s.width / 1024
            var slash = Path()
            slash.move(to: CGPoint(x: 398 * k, y: 826 * k))
            slash.addLine(to: CGPoint(x: 626 * k, y: 198 * k))
            let colors = Gradient(colors: [Color(red: 0.36, green: 0.89, blue: 1.0), Color(red: 0.44, green: 0.38, blue: 1.0)])
            ctx.stroke(slash, with: .linearGradient(colors, startPoint: CGPoint(x: 0, y: 198 * k), endPoint: CGPoint(x: 0, y: 826 * k)),
                       style: StrokeStyle(lineWidth: 152 * k, lineCap: .round))
        }
        .frame(width: size, height: size)
    }
}

struct LogoTile: View {
    var size: CGFloat = 30
    var body: some View {
        LogoMark(size: size * 1.35)
            .padding(size * 0.125)
            .shadow(color: Theme.cyan.opacity(0.6), radius: size * 0.2)
            .glassEffect(.regular.tint(Theme.indigo.opacity(0.35)), in: .rect(cornerRadius: size * 0.5))
    }
}

struct SystemIcon: View {
    let os: String?
    var body: some View {
        switch os {
        case "windows": WindowsLogo().frame(width: 20, height: 20)
        case "macos": Image(systemName: "apple.logo").font(.system(size: 23, weight: .medium)).offset(y: -1)
        default: Image(systemName: "desktopcomputer").font(.system(size: 22, weight: .medium))
        }
    }
}

private struct WindowsLogo: Shape {
    func path(in rect: CGRect) -> Path {
        let gap = rect.width / 19, side = (rect.width - gap) / 2
        var p = Path()
        for x in [rect.minX, rect.minX + side + gap] {
            for y in [rect.minY, rect.minY + side + gap] { p.addRect(CGRect(x: x, y: y, width: side, height: side)) }
        }
        return p
    }
}

struct LockMenu<Content: View>: View {
    let locked: Bool?
    let choose: (Bool) -> Void
    @ViewBuilder let content: (Image) -> Content

    var body: some View {
        Menu {
            Picker(L(.mLock), selection: Binding<Bool?>(get: { locked }, set: { if let on = $0, on != locked { choose(on) } })) {
                Label(L(.lockOn), systemImage: "lock.fill").tag(Bool?.some(true))
                Label(L(.lockOff), systemImage: "lock.open").tag(Bool?.some(false))
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            content(Image(systemName: locked == true ? "lock.fill" : "lock.open"))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L(locked == true ? .lockOn : locked == false ? .lockOff : .mLock))
    }
}
