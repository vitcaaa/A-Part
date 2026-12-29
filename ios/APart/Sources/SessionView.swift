import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct SessionView: View {
    @ObservedObject var session: RemoteSession
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var canvas = CanvasController()
    @State private var showKeys = false
    @State private var collapsed = false
    @State private var confirmPower: RemoteSession.Power?
    @State private var pickFiles = false
    @State private var pickPhotos = false
    @State private var photoItems: [PhotosPickerItem] = []

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            RemoteCanvas(session: session, controller: canvas, mode: store.mouseMode, speed: store.cursorSpeed)
                .ignoresSafeArea(.container)

            switch session.phase {
            case .connecting:
                connectingCard
            case .closed(let reason):
                closedCard(reason)
            case .connected:
                overlay
            }
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            session.connect()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            session.disconnect()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, case .closed = session.phase { session.connect() }
        }
        .confirmationDialog(confirmTitle, isPresented: Binding(get: { confirmPower != nil }, set: { if !$0 { confirmPower = nil } }),
                            titleVisibility: .visible) {
            if let p = confirmPower {
                Button(confirmAction, role: .destructive) { session.power(p) }
            }
            Button(L(.cancel), role: .cancel) {}
        }
        .fileImporter(isPresented: $pickFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                session.upload(url: url, scoped: scoped, deleteAfter: false)
            }
        }
        .photosPicker(isPresented: $pickPhotos, selection: $photoItems, maxSelectionCount: 30,
                      matching: .any(of: [.images, .videos]), preferredItemEncoding: .current)
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            for item in items {
                Task {
                    if let file = try? await item.loadTransferable(type: PickedFile.self) {
                        session.upload(url: file.url, scoped: false, deleteAfter: true)
                    }
                }
            }
        }
    }

    private var connectingCard: some View {
        VStack(spacing: 14) {
            ProgressView().controlSize(.large)
            Text(L(.connecting, session.computer.displayName)).font(.headline)
            Text("\(session.computer.trimmedHost):\(String(session.computer.port))").font(.footnote.monospaced()).foregroundStyle(.secondary)
            Button(L(.cancel)) { dismiss() }.buttonStyle(.glass)
        }
        .padding(28)
        .glassEffect(.regular, in: .rect(cornerRadius: 30))
        .padding()
    }

    private func closedCard(_ reason: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "bolt.horizontal.circle").font(.system(size: 40))
            Text(L(.closedTitle)).font(.headline)
            Text(reason).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    Button(L(.close)) { dismiss() }.buttonStyle(.glass)
                    Button(L(.reconnect)) { session.connect() }.buttonStyle(.glassProminent)
                }
            }
        }
        .frame(maxWidth: 420)
        .padding(28)
        .glassEffect(.regular, in: .rect(cornerRadius: 30))
        .padding()
    }

    private var overlay: some View {
        VStack(spacing: 10) {
            topBar
            if let notice = session.notice {
                Label(notice, systemImage: "info.circle.fill")
                    .font(.subheadline)
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .frame(maxWidth: 460)
                    .glassEffect(.regular, in: .rect(cornerRadius: 22))
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .onTapGesture { session.notice = nil }
                    .task(id: notice) {
                        try? await Task.sleep(for: .seconds(6))
                        if !Task.isCancelled { session.notice = nil }
                    }
            }
            if !session.transfers.isEmpty {
                VStack(spacing: 8) {
                    ForEach(session.transfers) { t in transferCard(t) }
                }
                .frame(maxWidth: 460)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            Spacer()
            if !collapsed {
                if showKeys { keysBar.transition(.move(edge: .bottom).combined(with: .opacity)) }
                bottomBar
            } else {
                HStack {
                    Spacer()
                    Button { withAnimation(.snappy) { collapsed = false } } label: {
                        Image(systemName: "chevron.up").font(.headline).frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L(.aExpand))
                    .glassEffect(.regular.interactive(), in: .circle)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
        .animation(.snappy, value: showKeys)
        .animation(.snappy, value: session.transfers.count)
        .animation(.snappy, value: session.notice)
    }

    private func transferCard(_ t: RemoteSession.Transfer) -> some View {
        HStack(spacing: 12) {
            Image(systemName: transferIcon(t))
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(transferColor(t))
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 5) {
                Text(t.name).font(.subheadline.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                switch t.state {
                case .active:
                    ProgressView(value: t.progress)
                    Text(t.upload && t.moved >= t.size && t.size > 0
                         ? L(.tSaving)
                         : L(t.upload ? .tUp : .tDown, bytes(t.moved), bytes(t.size)))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                case .done:
                    Text(t.upload ? L(.tUpDone, t.savedName ?? t.name) : L(.tDownDone))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                case .failed(let reason):
                    Text(reason).font(.caption).foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 0)
            Button {
                if case .active = t.state { session.cancelTransfer(t) } else { session.dismissTransfer(t) }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(.white.opacity(0.12)))
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("transferClose-\(t.id)")
            .accessibilityLabel(L(t.state == .active ? .cancel : .close))
        }
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
    }

    private func transferIcon(_ t: RemoteSession.Transfer) -> String {
        switch t.state {
        case .active: t.upload ? "arrow.up.circle" : "arrow.down.circle"
        case .done: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        }
    }

    private func transferColor(_ t: RemoteSession.Transfer) -> Color {
        switch t.state {
        case .active: Theme.accent
        case .done: Theme.online
        case .failed: .orange
        }
    }

    private func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    private var topBar: some View {
        SessionTopBar(stats: session.stats, host: session.computer.displayName, secure: session.desktopIsSecure,
                      codec: activeCodecTitle,
                      codecWarning: session.info?.codec == "av1" && VideoCodec.av1.softwareOnly,
                      codecOutdated: session.info != nil && session.info?.codec == nil,
                      wideFps: store.fps > 99)
    }

    private var locked: Bool { session.screenLockSupported && session.screenLock }

    private var bottomBar: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                barButton("xmark", .close) { dismiss() }
                barButton(canvas.keyboardShown ? "keyboard.chevron.compact.down" : "keyboard", .aKeyboard, active: canvas.keyboardShown) {
                    canvas.toggleKeyboard()
                }
                barButton("command", .aKeys, active: showKeys) { showKeys.toggle() }
                LockMenu(locked: locked, choose: { session.setScreenLock($0) }) { icon in
                    icon.font(.system(size: 17, weight: .semibold)).frame(width: 46, height: 46).contentShape(.circle)
                }
                .glassEffect(.regular.interactive(), in: .circle)
                moreMenu
                barButton("chevron.down", .aCollapse) {
                    canvas.hideKeyboard()
                    withAnimation(.snappy) { collapsed = true; showKeys = false }
                }
            }
        }
    }

    private func barButton(_ symbol: String, _ label: S, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 46, height: 46)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L(label))
        .glassEffect(active ? .regular.tint(Theme.accent.opacity(0.6)).interactive() : .regular.interactive(), in: .circle)
    }

    private var moreMenu: some View {
        SessionMenu(
            monitors: session.info?.monitors ?? [],
            currentMonitor: session.info?.monitor ?? 0,
            quality: store.quality,
            codec: store.videoCodec,
            activeCodec: session.info?.codec,
            pcEncoders: session.info?.encoders ?? session.computer.encoders,
            mac: session.info?.isMac == true,
            actions: .init(
                selectMonitor: { session.selectMonitor($0) },
                setQuality: { store.quality = $0; session.applyQuality() },
                setCodec: { store.videoCodec = $0; session.applyQuality() },
                refresh: { session.refresh() },
                ctrlAltDel: { session.ctrlAltDel() },
                combo: { session.combo($0, $1) },
                power: { p in if p == .lock { session.power(p) } else { confirmPower = p } },
                uploadFiles: { pickFiles = true },
                uploadPhotos: { pickPhotos = true }
            )
        )
        .equatable()
    }

    private var activeCodecTitle: String? {
        switch session.info?.codec {
        case "h264": "H.264"
        case "hevc": "H.265"
        case "av1": "AV1"
        case "jpeg": "JPEG"
        default: session.info == nil ? nil : "JPEG"
        }
    }

    private var confirmAction: String {
        switch confirmPower {
        case .sleep: L(.mSleep)
        case .restart: L(.mRestart)
        default: L(.turnOff)
        }
    }

    private var confirmTitle: String {
        switch confirmPower {
        case .sleep: L(.sleepAsk)
        case .restart: L(.restartAsk)
        case .shutdown: L(.shutdownAsk)
        default: ""
        }
    }

    private struct KeyDef: Identifiable {
        let id: String
        let title: String
        let vk: UInt16
        var sticky = false
    }

    private static let keys: [KeyDef] = {
        var k: [KeyDef] = [
            .init(id: "esc", title: "Esc", vk: VK.esc),
            .init(id: "tab", title: "Tab", vk: VK.tab),
            .init(id: "ctrl", title: "Ctrl", vk: VK.ctrl, sticky: true),
            .init(id: "alt", title: "Alt", vk: VK.alt, sticky: true),
            .init(id: "shift", title: "Shift", vk: VK.shift, sticky: true),
            .init(id: "win", title: "Win", vk: VK.win, sticky: true),
            .init(id: "left", title: "←", vk: VK.left),
            .init(id: "up", title: "↑", vk: VK.up),
            .init(id: "down", title: "↓", vk: VK.down),
            .init(id: "right", title: "→", vk: VK.right),
            .init(id: "enter", title: "Enter", vk: VK.enter),
            .init(id: "bksp", title: "⌫", vk: VK.back),
            .init(id: "del", title: "Del", vk: VK.del),
            .init(id: "home", title: "Home", vk: VK.home),
            .init(id: "end", title: "End", vk: VK.end),
            .init(id: "pgup", title: "PgUp", vk: VK.pgUp),
            .init(id: "pgdn", title: "PgDn", vk: VK.pgDn),
            .init(id: "ins", title: "Ins", vk: VK.ins),
            .init(id: "prt", title: "PrtSc", vk: VK.prtSc),
        ]
        for n in 1...12 { k.append(.init(id: "f\(n)", title: "F\(n)", vk: VK.f(n))) }
        return k
    }()

    private static let macKeys: [KeyDef] = {
        let titles = ["ctrl": "⌃", "alt": "⌥", "shift": "⇧", "win": "⌘"]
        return keys.filter { $0.id != "ins" && $0.id != "prt" }
            .map { KeyDef(id: $0.id, title: titles[$0.id] ?? $0.title, vk: $0.vk, sticky: $0.sticky) }
    }()

    private var keysBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) {
                    ForEach(session.info?.isMac == true ? Self.macKeys : Self.keys) { k in
                        let on = k.sticky && session.stickyMods.contains(k.vk)
                        Button {
                            if k.sticky { session.toggleMod(k.vk) } else { session.press(k.vk) }
                            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                        } label: {
                            Text(k.title)
                                .font(.system(size: 15, weight: .semibold, design: .rounded))
                                .frame(minWidth: 34)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 10)
                                .contentShape(.capsule)
                        }
                        .buttonStyle(.plain)
                        .glassEffect(on ? .regular.tint(Theme.accent.opacity(0.7)).interactive() : .regular.interactive(), in: .capsule)
                    }
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 4)
            }
        }
        .scrollClipDisabled()
    }
}
