import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var store: Store
    @State private var session: RemoteSession?
    @State private var editing: Computer?

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.Background()
                ScrollView {
                    VStack(spacing: 18) {
                        header
                        if store.computers.isEmpty { setupCard }
                        ForEach(store.computers) { c in
                            ComputerItem(computer: c, paused: session != nil, open: { session = RemoteSession(store: store, computer: c) }, edit: { editing = c })
                        }
                    }
                    .containerRelativeFrame(.horizontal) { w, _ in max(0, w - 32) }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
                    .padding(.bottom, 40)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .fullScreenCover(item: $session) { s in
                SessionView(session: s).environmentObject(store)
            }
            .sheet(item: $editing) { c in
                ComputerView(computer: c, isNew: !store.computers.contains { $0.id == c.id }).environmentObject(store)
            }
            .onAppear {
                guard Store.isDemo, let c = store.computers.first else { return }
                switch UserDefaults.standard.string(forKey: "uiDemoMode") {
                case "transfer": session = RemoteSession(store: store, computer: c)
                case "edit": editing = c
                default: break
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            LogoTile(size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text("A/Part").font(.title.weight(.bold))
                Text(L(.subtitle)).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button { editing = Computer() } label: { RoundIcon("plus") }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityIdentifier("add-computer")
                .accessibilityLabel(L(.addComputer))
        }
        .padding(.top, 4)
    }

    private var setupCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(L(.setupTitle), systemImage: "desktopcomputer")
                .font(.headline)
            Text(L(.setupText))
                .font(.subheadline).foregroundStyle(.secondary)
            Button(L(.addComputer), systemImage: "plus") { editing = Computer() }
                .buttonStyle(.glassProminent)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
    }
}

private struct RoundIcon: View {
    let symbol: String
    init(_ symbol: String) { self.symbol = symbol }
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 17, weight: .semibold))
            .frame(width: 44, height: 44)
            .contentShape(.circle)
    }
}

private struct ComputerItem: View {
    @EnvironmentObject private var store: Store
    @ObservedObject var computer: Computer
    let paused: Bool
    let open: () -> Void
    let edit: () -> Void
    @State private var online: Bool?
    @State private var locked: Bool?
    @State private var asked: Bool?
    @State private var asks = 0
    @State private var wake: WakeState = .idle
    @State private var wakeTask: Task<Void, Never>?
    @State private var confirmShutdown = false
    @State private var confirmDelete = false

    enum WakeState: Equatable {
        case idle
        case sending
        case waiting(since: Date)
        case awake
        case timeout
        case failed(String)
        case shutdownSending
        case shutdownWaiting(since: Date)
        case off
        case shutdownTimeout
    }

    var body: some View {
        VStack(spacing: 10) {
            card
            wakeStatus
            if computer.outdated { statusLine(icon: "exclamationmark.triangle.fill", text: L(.outdated), color: .orange) }
        }
        .task(id: "\(computer.trimmedHost):\(computer.port):\(computer.isConfigured):\(paused)") { await pollStatus() }
        .onAppear {
            switch Store.isDemo ? UserDefaults.standard.string(forKey: "uiDemoMode") : nil {
            case "wake": wake = .waiting(since: Date().addingTimeInterval(-23))
            case "timeout": wake = .timeout
            default: break
            }
        }
    }

    private var card: some View {
        HStack(spacing: 12) {
            SystemIcon(os: computer.os)
                .frame(width: 44, height: 44)
                .glassEffect(.regular, in: .circle)
                .allowsHitTesting(false)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Circle().fill(online == true ? Theme.online : .gray).frame(width: 9, height: 9)
                        .accessibilityLabel(L(online == nil ? .checking : online == true ? .online : .offline))
                        .allowsHitTesting(false)
                    lock
                    Text(computer.displayName).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
                        .allowsHitTesting(false)
                }
                Group {
                    if computer.isConfigured {
                        Text("\(computer.trimmedHost):\(String(computer.port))")
                            .font(.footnote.monospaced()).foregroundStyle(.secondary)
                            .lineLimit(1).minimumScaleFactor(0.7)
                    } else {
                        Text(L(.notSetUp)).font(.footnote).foregroundStyle(.orange)
                    }
                }
                .allowsHitTesting(false)
            }
            Spacer(minLength: 0)
            menu
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            Button(action: computer.isConfigured ? open : edit) { Color.clear.contentShape(.rect(cornerRadius: 28)) }
                .buttonStyle(.plain)
                .accessibilityIdentifier("computer-\(computer.id)")
                .accessibilityLabel(computer.displayName)
        }
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
        .confirmationDialog(L(.shutdownAsk), isPresented: $confirmShutdown, titleVisibility: .visible) {
            Button(L(.turnOff), role: .destructive) { startShutdown() }
            Button(L(.cancel), role: .cancel) {}
        } message: {
            Text(L(.shutdownText))
        }
    }

    private var lock: some View {
        let enabled = online == true && !isWaking && asked == nil
        return LockMenu(locked: asked ?? locked, choose: { setLock($0) }) { icon in
            icon.font(.system(size: 13, weight: .semibold))
                .frame(width: 15, alignment: .leading)
                .frame(width: 39, height: 38)
                .contentShape(.rect)
        }
        .padding(.horizontal, -12).padding(.vertical, -9)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .accessibilityIdentifier("lock-\(computer.id)")
    }

    private var menu: some View {
        Menu {
            Section {
                Button(L(.connect), systemImage: "play.display", action: open)
                Button(L(.turnOn), systemImage: "bolt.fill") { startWake() }.disabled(isWaking)
                Button(L(.turnOff), systemImage: "power") { confirmShutdown = true }.disabled(isWaking)
            }
            .disabled(!computer.isConfigured)
            Section {
                Button(L(.edit), systemImage: "pencil", action: edit)
                Button(L(.delete), systemImage: "trash", role: .destructive) { confirmDelete = true }
            }
        } label: {
            RoundIcon("ellipsis")
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel(L(.aMore))
        .confirmationDialog(L(.deleteAsk, computer.displayName), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(L(.delete), role: .destructive) { wakeTask?.cancel(); store.remove(computer) }
            Button(L(.cancel), role: .cancel) {}
        } message: {
            Text(L(.deleteText))
        }
    }

    private var isWaking: Bool {
        switch wake {
        case .sending, .waiting, .shutdownSending, .shutdownWaiting: true
        default: false
        }
    }

    @ViewBuilder private var wakeStatus: some View {
        switch wake {
        case .idle:
            EmptyView()
        case .sending:
            statusLine(icon: "paperplane", text: L(.wakeSending), color: .secondary, spinner: true)
        case .waiting(let since):
            TimelineView(.periodic(from: since, by: 1)) { ctx in
                let s = Int(ctx.date.timeIntervalSince(since))
                statusLine(icon: "hourglass",
                           text: L(.wakeWaiting, "\(computer.effectiveWolHost):\(computer.wolPort)", clock(s)),
                           color: .secondary, spinner: true)
            }
        case .awake:
            statusLine(icon: "checkmark.circle.fill", text: L(.wakeAwake), color: Theme.online)
        case .timeout:
            statusLine(icon: "exclamationmark.triangle.fill",
                       text: L(.wakeTimeout),
                       color: .orange)
        case .failed(let msg):
            statusLine(icon: "xmark.octagon.fill", text: msg, color: .red)
        case .shutdownSending:
            statusLine(icon: "power", text: L(.offSending), color: .secondary, spinner: true)
        case .shutdownWaiting(let since):
            TimelineView(.periodic(from: since, by: 1)) { ctx in
                let s = Int(ctx.date.timeIntervalSince(since))
                statusLine(icon: "hourglass",
                           text: L(.offWaiting, clock(s)),
                           color: .secondary, spinner: true)
            }
        case .off:
            statusLine(icon: "moon.zzz.fill", text: L(.offDone), color: Theme.accent)
        case .shutdownTimeout:
            statusLine(icon: "exclamationmark.triangle.fill",
                       text: L(.offTimeout),
                       color: .orange)
        }
    }

    private func clock(_ s: Int) -> String { "\(s / 60):" + String(format: "%02d", s % 60) }

    private func statusLine(icon: String, text: String, color: Color, spinner: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if spinner { ProgressView().controlSize(.small) } else { Image(systemName: icon).foregroundStyle(color) }
            Text(text).font(.subheadline).foregroundStyle(color == .secondary ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
    }

    private func pollStatus() async {
        if Store.isDemo { online = computer.id == "1"; locked = false; return }
        guard computer.isConfigured else { online = nil; locked = nil; return }
        while !Task.isCancelled && !paused {
            let before = asks
            let reply = await Probe.run(computer)
            if Task.isCancelled { return }
            online = reply != nil
            if asks == before, reply == nil || reply?.locked != nil { locked = reply?.locked }
            try? await Task.sleep(for: .seconds(3))
        }
    }

    private func setLock(_ on: Bool) {
        wakeTask?.cancel()
        wakeTask = Task {
            wake = .idle
            asked = on
            asks += 1
            let error = await LockCommand.send(on, store: store, computer: computer)
            if let error { wake = .failed(error) } else { locked = on }
            asks += 1
            asked = nil
        }
    }

    private func startWake() {
        wakeTask?.cancel()
        wakeTask = Task {
            wake = .sending
            do {
                try await WakeOnLan.send(mac: computer.macAddress, host: computer.effectiveWolHost, port: computer.wolPort)
            } catch {
                wake = .failed(error.localizedDescription)
                return
            }
            let start = Date()
            wake = .waiting(since: start)
            while Date().timeIntervalSince(start) < 180, !Task.isCancelled {
                if await Probe.run(computer) != nil {
                    online = true
                    wake = .awake
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    return
                }
                if Int(Date().timeIntervalSince(start)) % 30 < 4 && Date().timeIntervalSince(start) > 10 {
                    try? await WakeOnLan.send(mac: computer.macAddress, host: computer.effectiveWolHost, port: computer.wolPort)
                }
                try? await Task.sleep(for: .seconds(3))
            }
            if !Task.isCancelled { wake = .timeout }
        }
    }

    private func startShutdown() {
        wakeTask?.cancel()
        wakeTask = Task {
            wake = .shutdownSending
            if let error = await PowerCommand.send(.shutdown, store: store, computer: computer) {
                wake = .failed(error)
                return
            }
            let start = Date()
            wake = .shutdownWaiting(since: start)
            var misses = 0
            while Date().timeIntervalSince(start) < 120, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                if await Probe.run(computer) != nil {
                    misses = 0
                } else {
                    misses += 1
                    if misses >= 3 {
                        online = false
                        wake = .off
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        return
                    }
                }
            }
            if !Task.isCancelled { wake = .shutdownTimeout }
        }
    }
}
