import SwiftUI
import CoreTransferable
import UniformTypeIdentifiers

struct SessionTopBar: View {
    @ObservedObject var stats: SessionStats
    let host: String
    let secure: Bool
    var codec: String? = nil
    var codecWarning = false
    var codecOutdated = false
    var wideFps = false

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                if secure {
                    Image(systemName: "lock.fill").font(.system(size: 11)).foregroundStyle(.orange).accessibilityLabel(L(.secureDesktop))
                } else {
                    Circle().fill(Theme.online).frame(width: 7, height: 7)
                }
            }
            .frame(width: 11, height: 11)
            Text(host).font(.caption.weight(.semibold)).lineLimit(1).truncationMode(.tail)
            slot(L(.rtt, stats.rtt.map { String(min($0, 999)) } ?? "—"), widest: L(.rtt, "999"))
            slot(L(.fps, String(min(stats.fps, 999))), widest: L(.fps, wideFps ? "999" : "99"))
            if let codec { slot(codec, widest: "H.264", color: codecWarning ? .red : codecOutdated ? .orange : .secondary) }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .glassEffect(.regular, in: .capsule)
        .allowsHitTesting(false)
    }

    private func slot(_ value: String, widest: String, color: Color = .secondary) -> some View {
        ZStack(alignment: .trailing) {
            Text(widest).hidden()
            Text(value).foregroundStyle(color)
        }
        .font(.caption.monospacedDigit())
        .fixedSize()
        .layoutPriority(1)
    }
}

struct SessionMenu: View, Equatable {
    struct Actions {
        var selectMonitor: (Int) -> Void
        var setQuality: (Quality) -> Void
        var setCodec: (VideoCodec) -> Void
        var refresh: () -> Void
        var ctrlAltDel: () -> Void
        var combo: ([UInt16], UInt16) -> Void
        var power: (RemoteSession.Power) -> Void
        var uploadFiles: () -> Void
        var uploadPhotos: () -> Void
    }

    let monitors: [MonitorDesc]
    let currentMonitor: Int
    let quality: Quality
    let codec: VideoCodec
    let activeCodec: String?
    let pcEncoders: [String]
    let mac: Bool
    let actions: Actions

    static func == (a: SessionMenu, b: SessionMenu) -> Bool {
        a.monitors == b.monitors && a.currentMonitor == b.currentMonitor && a.quality == b.quality &&
        a.codec == b.codec && a.activeCodec == b.activeCodec && a.pcEncoders == b.pcEncoders &&
        a.mac == b.mac
    }

    private func codecLabel(_ c: VideoCodec) -> String {
        if !pcEncoders.isEmpty && !pcEncoders.contains(c.rawValue) { return L(.mCodecNoComputer, c.title) }
        if c.softwareOnly { return L(.mCodecSoftware, c.title) }
        return c.title
    }

    private var activeTitle: String {
        switch activeCodec {
        case "h264": "H.264"
        case "hevc": "H.265"
        case "av1": "AV1"
        case "jpeg": "JPEG"
        default: "—"
        }
    }

    var body: some View {
        Menu {
            Section(L(.mSend)) {
                Button(L(.mFile), systemImage: "doc.badge.arrow.up") { actions.uploadFiles() }
                Button(L(.mPhoto), systemImage: "photo.badge.arrow.down") { actions.uploadPhotos() }
            }
            if monitors.count > 1 {
                Section(L(.mMonitor)) {
                    ForEach(monitors, id: \.index) { m in
                        Button {
                            actions.selectMonitor(m.index)
                        } label: {
                            let size = "\(m.index + 1): \(m.width)×\(m.height)"
                            let title = m.primary ? L(.mPrimary, size) : size
                            if currentMonitor == m.index { Label(title, systemImage: "checkmark") } else { Text(title) }
                        }
                    }
                }
            }
            Section(L(.sectionPicture)) {
                Picker(L(.quality), selection: Binding(get: { quality }, set: { actions.setQuality($0) })) {
                    ForEach(Quality.allCases) { Text($0.title).tag($0) }
                }
                Button(L(.mRefresh), systemImage: "arrow.clockwise") { actions.refresh() }
            }
            Section(L(.mCodec, activeTitle)) {
                Picker(L(.codec), selection: Binding(get: { codec }, set: { actions.setCodec($0) })) {
                    ForEach(VideoCodec.deviceSupported) { c in
                        Text(codecLabel(c)).tag(c)
                    }
                }
            }
            Section(L(.mShortcuts)) {
                if mac {
                    Button(L(.mForceQuit), systemImage: "exclamationmark.octagon") { actions.ctrlAltDel() }
                    Button("⌘Tab", systemImage: "rectangle.on.rectangle") { actions.combo([VK.win], VK.tab) }
                    Button(L(.mSpotlight), systemImage: "magnifyingglass") { actions.combo([VK.win], VK.space) }
                    Button("⌘Q", systemImage: "xmark.rectangle") { actions.combo([VK.win], 0x51) }
                } else {
                    Button("Ctrl+Alt+Del", systemImage: "lock.shield") { actions.ctrlAltDel() }
                    Button("Alt+Tab", systemImage: "rectangle.on.rectangle") { actions.combo([VK.alt], VK.tab) }
                    Button(L(.mDesktop), systemImage: "menubar.dock.rectangle") { actions.combo([VK.win], 0x44) }
                    Button(L(.mTaskManager), systemImage: "chart.bar.xaxis") { actions.combo([VK.ctrl, VK.shift], VK.esc) }
                    Button("Alt+F4", systemImage: "xmark.rectangle") { actions.combo([VK.alt], VK.f(4)) }
                }
            }
            Section(L(.mPower)) {
                Button(L(.mLockWindows), systemImage: "lock") { actions.power(.lock) }
                Button(L(.mSleep), systemImage: "moon") { actions.power(.sleep) }
                Button(L(.mRestart), systemImage: "arrow.counterclockwise") { actions.power(.restart) }
                Button(L(.turnOff), systemImage: "power", role: .destructive) { actions.power(.shutdown) }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 46, height: 46)
                .contentShape(.circle)
        }
        .accessibilityLabel(L(.aMore))
        .glassEffect(.regular.interactive(), in: .circle)
    }
}

struct PickedFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .data) { received in
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("upload-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dest = dir.appendingPathComponent(received.file.lastPathComponent)
            try FileManager.default.copyItem(at: received.file, to: dest)
            return PickedFile(url: dest)
        }
    }
}
