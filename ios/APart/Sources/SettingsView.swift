import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var store: Store
    @Binding var openHelp: Bool

    private var codecNote: String {
        var parts = [store.videoCodec.detail]
        let missing = VideoCodec.allCases.filter { !$0.supportedOnDevice }.map(\.title)
        if !missing.isEmpty { parts.append(L(.codecNoDevice, missing.joined(separator: ", "))) }
        for c in store.computers where !c.encoders.isEmpty && !c.encoders.contains(store.videoCodec.rawValue) {
            parts.append(L(.codecNoComputer, store.videoCodec.title, c.displayName))
        }
        return parts.joined(separator: " ")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(L(.quality), selection: $store.quality) {
                        ForEach(Quality.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Text(store.quality.detail).font(.footnote).foregroundStyle(.secondary)
                    Picker(L(.codec), selection: $store.videoCodec) {
                        ForEach(VideoCodec.deviceSupported) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Text(codecNote).font(.footnote).foregroundStyle(.secondary)
                    if store.videoCodec.softwareOnly {
                        Label(L(.av1Software), systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.red)
                    }
                    Picker(L(.frameRate), selection: $store.fps) {
                        Text("15").tag(15)
                        Text("30").tag(30)
                        Text("60").tag(60)
                    }
                } header: {
                    Text(L(.sectionPicture))
                }

                Section {
                    Picker(L(.mouseMode), selection: $store.mouseMode) {
                        ForEach(MouseMode.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
                    }
                    VStack(alignment: .leading) {
                        Text(L(.pointerSpeed, String(format: "%.1f", store.cursorSpeed)))
                        Slider(value: $store.cursorSpeed, in: 0.4...3, step: 0.1)
                    }
                } header: {
                    Text(L(.sectionControl))
                } footer: {
                    Text(L(.controlNote))
                }

                Section {
                    Toggle(isOn: $store.screenLockDefault) {
                        Label(L(.lockToggle), systemImage: "lock.display")
                    }
                } header: {
                    Text(L(.sectionLock))
                } footer: {
                    Text(L(.lockNote))
                }

                Section {
                    Picker(selection: $store.language) {
                        ForEach(AppLanguage.allCases) { Text($0.title).tag($0) }
                    } label: {
                        Label(L(.language), systemImage: "globe")
                    }
                    .accessibilityIdentifier("language-picker")
                    NavigationLink(value: "help") {
                        Label(L(.guide), systemImage: "questionmark.circle")
                    }
                    .accessibilityIdentifier("setup-guide")
                } footer: {
                    Text(L(.version, "rev.1"))
                        .frame(maxWidth: .infinity).padding(.top, 8)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.Background())
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(L(.settings))
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: String.self) { _ in HelpView() }
            .navigationDestination(isPresented: $openHelp) { HelpView() }
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button(L(.done)) { hideKeyboard() }
                }
            }
        }
    }
}

struct ComputerView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var computer: Computer
    let isNew: Bool
    @State private var showCode: Bool

    init(computer: Computer, isNew: Bool) {
        self.computer = computer
        self.isNew = isNew
        _showCode = State(initialValue: isNew)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent(L(.name)) {
                        TextField(computer.pcName.isEmpty ? L(.myComputer) : computer.pcName, text: $computer.name)
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent(L(.address)) {
                        TextField(L(.addressHint), text: $computer.host)
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    LabeledContent(L(.portTcp)) {
                        TextField("31313", value: $computer.port, format: .number.grouping(.never))
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.numberPad)
                    }
                    HStack {
                        Text(L(.code))
                        Spacer()
                        Group {
                            if showCode {
                                TextField("XXXXX-XXXXX", text: $computer.code)
                            } else {
                                SecureField("XXXXX-XXXXX", text: $computer.code)
                            }
                        }
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                        Button { showCode.toggle() } label: {
                            Image(systemName: showCode ? "eye.slash" : "eye")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(L(showCode ? .codeHide : .codeShow))
                    }
                } header: {
                    Text(L(.sectionConnection))
                } footer: {
                    Text(L(.codeNote))
                }

                Section {
                    LabeledContent(L(.mac)) {
                        TextField(L(.macHint), text: $computer.macAddress)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .font(.body.monospaced())
                    }
                    if computer.nics.count > 1 {
                        Menu(L(.macPick)) {
                            ForEach(computer.nics, id: \.self) { n in
                                Button("\(n.name): \(n.mac)", systemImage: n.wired ? "cable.connector" : "wifi") { computer.macAddress = n.mac }
                            }
                        }
                    }
                    LabeledContent(L(.wolHost)) {
                        TextField(computer.trimmedHost.isEmpty ? L(.wolHostHint) : computer.trimmedHost, text: $computer.wolHost)
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    LabeledContent(L(.wolPort)) {
                        TextField("31313", value: $computer.wolPort, format: .number.grouping(.never))
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.numberPad)
                    }
                    if !computer.macAddress.isEmpty && WakeOnLan.parseMac(computer.macAddress) == nil {
                        Label(L(.macBad), systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                            .font(.footnote)
                    }
                } header: {
                    Text(L(.wol))
                } footer: {
                    Text(L(.wolNote))
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.Background())
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(isNew ? L(.newComputer) : computer.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(L(.done)) { dismiss() } }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button(L(.done)) { hideKeyboard() }
                }
            }
            .onDisappear {
                computer.tidy()
                if !computer.isEmpty { store.add(computer) }
            }
        }
    }
}

private func hideKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}
