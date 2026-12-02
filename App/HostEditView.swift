import SwiftUI
import DuoVNCKit

/// Add / edit one saved host, pushed onto the home screen's navigation stack. The password goes to the
/// Keychain, never into the JSON file.
struct HostEditView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    let host: SavedHost
    let isNew: Bool
    /// Why the page opened by itself (e.g. "请先填写密码"); nil when the user opened it.
    let reason: String?
    /// Saved and the user wants to connect now; called once this page has been popped (so the
    /// session never opens over the pop animation).
    let onConnect: (SavedHost) -> Void

    @State private var name: String
    @State private var address: String
    @State private var portText: String
    @State private var username: String
    @State private var password: String = ""
    @State private var authKind: HostAuthKind
    @State private var playsMacSound: Bool
    /// The pinned fingerprint: the stored one, or for a new host the one its link or paste brought.
    @State private var pinnedKey: String?
    @State private var clearPinnedKey: Bool = false
    @State private var confirmDelete: Bool = false
    /// The last paste was not an address or link (shown under the address until it changes).
    @State private var pasteFailed: Bool = false
    /// The source that filled the form (link, file or paste) carried a password, which was ignored.
    @State private var droppedPassword: Bool
    /// Bonjour Macs on the same Wi-Fi (new hosts only; browses while this page is open).
    @StateObject private var nearby: NearbyMacBrowser = NearbyMacBrowser()
    /// The nearby Mac whose address is being looked up.
    @State private var resolving: NearbyMac? = nil
    /// What the typed address resolved to, for the note under it only (`HostPolicy` with resolution).
    @State private var resolved: (address: String, addresses: [String])? = nil
    /// What to do once the page is off screen: after its pop animation has finished (`onDisappear`),
    /// not after a guessed delay.
    @State private var afterLeaving: AfterLeaving? = nil
    @FocusState private var addressFocused: Bool
    /// The address field was focused by the page itself, not by a tap.
    @State private var focusedOnOpen: Bool = false
    @Environment(\.avoidsFold) private var avoidsFold: Bool

    init(host: SavedHost, isNew: Bool, reason: String?, onConnect: @escaping (SavedHost) -> Void) {
        self.host = host
        self.isNew = isNew
        self.reason = reason
        self.onConnect = onConnect
        _name = State(initialValue: host.displayName == host.host ? "" : host.displayName)
        _address = State(initialValue: host.host)
        _portText = State(initialValue: String(host.port))
        _username = State(initialValue: host.username ?? "")
        _authKind = State(initialValue: host.authKind)
        _playsMacSound = State(initialValue: host.playsMacSound)
        _pinnedKey = State(initialValue: host.knownHostKeySHA256)
        _droppedPassword = State(initialValue: reason == Self.droppedPasswordNote)
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("地址") {
                    TextField("地址", text: $address, prompt: Text("100.x.x.x 或主机名"))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .focused($addressFocused)
                }
                if isNew {
                    PasteButton(payloadType: String.self) { (strings: [String]) in
                        let text: String = strings.first ?? ""
                        Task { @MainActor in paste(text) }
                    }
                    .labelStyle(.titleAndIcon)
                }
            } footer: {
                addressFooter
                    // Re-measured when the note changes (after a paste it was kept at the old note's
                    // one line and cut off).
                    .fixedSize(horizontal: false, vertical: true)
            }
            .onChange(of: address) { pasteFailed = false }
            .task(id: trimmedAddress) { await resolveShortName() }

            if isNew {
                nearbySection
            }

            Section {
                LabeledContent("名称") {
                    TextField("名称", text: $name, prompt: Text(trimmedAddress.isEmpty ? "可选" : trimmedAddress))
                }
            }

            Section {
                Picker("登录方式", selection: $authKind) {
                    Text("Mac 账号").tag(HostAuthKind.macAccount)
                    Text("VNC 密码").tag(HostAuthKind.vncPassword)
                }
                if authKind == .macAccount {
                    LabeledContent("用户名") {
                        TextField("用户名", text: $username, prompt: Text("Mac 上的用户名"))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                            .textContentType(.username)
                    }
                }
                LabeledContent("密码") {
                    SecureField("密码", text: $password, prompt: Text(hasSavedPassword ? "已保存" : "必填"))
                        .textContentType(.password)
                }
            } footer: {
                if let reason = droppedPassword ? Self.droppedPasswordNote : (reason == Self.droppedPasswordNote ? nil : reason) {
                    Text(reason).foregroundStyle(.orange)
                } else if authKind == .vncPassword {
                    Text("屏幕共享里设置的 VNC 密码，最多 8 位。")
                }
            }

            Section {
                LabeledContent("端口") {
                    TextField("端口", text: $portText, prompt: Text("5900"))
                        .keyboardType(.numberPad)
                }
            }

            #if EXPERIMENTS
            if authKind == .macAccount {
                Section {
                    Toggle("播放 Mac 的声音", isOn: $playsMacSound)
                } footer: {
                    Text("试验功能。需要 Apple 芯片的 Mac 和 macOS 14 以上。听到的是整台 Mac 的声音输出，不只是这个账号的。")
                }
            }
            #endif

            if let pinned = pinnedKey {
                Section {
                    Text(HostKeyTrust.formatted(pinned))
                        .strikethrough(clearPinnedKey)
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(clearPinnedKey ? HierarchicalShapeStyle.secondary : HierarchicalShapeStyle.primary)
                    if !isNew {
                        Toggle("保存时清除指纹", isOn: $clearPinnedKey)
                    }
                } header: {
                    Text("Mac 的密钥指纹")
                } footer: {
                    if isNew {
                        Text("来自链接。第一次连接时和 Mac 出示的指纹核对：一致就直接记住，不一致会阻止连接。")
                    } else {
                        Text("只有确认 Mac 重装过系统、指纹确实变了时才清除。")
                    }
                }
            }

            if isNew {
                Section {
                    Button("添加并连接") { save(connect: true) }
                        .fontWeight(.semibold)
                        .disabled(!canSave)
                    Button("只保存") { save(connect: false) }
                        .disabled(!canSave)
                }
            } else {
                Section {
                    if reason != nil {
                        Button("保存并连接") { save(connect: true) }
                            .fontWeight(.semibold)
                            .disabled(!canSave)
                    } else {
                        Button("保存") { save(connect: false) }
                            .fontWeight(.semibold)
                            .disabled(!canSave)
                    }
                }
                Section {
                    Button("删除这台 Mac", role: .destructive) { confirmDelete = true }
                }
            }
        }
        .navigationTitle(isNew ? "添加 Mac" : "编辑 Mac")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            // Not in the laptop posture: the keyboard would push the page up across the fold.
            if isNew && address.isEmpty && !avoidsFold {
                addressFocused = true
                focusedOnOpen = true
            }
            if isNew { nearby.start() }
        }
        .onChange(of: host) {
            // A link or file arrived while this add page was open: its draft replaces the fields.
            guard isNew else { return }
            fill(HostFormFill(HostDraft(host: host.host, port: host.port, username: host.username,
                                        name: host.displayName.isEmpty ? nil : host.displayName,
                                        hostKeySHA256: host.knownHostKeySHA256,
                                        droppedPassword: reason == Self.droppedPasswordNote)))
        }
        .onChange(of: avoidsFold) {
            // The posture became known (or changed) after the page opened.
            if avoidsFold && focusedOnOpen && address.isEmpty { addressFocused = false }
        }
        .onChange(of: addressFocused) { if !addressFocused { focusedOnOpen = false } }
        .onDisappear {
            nearby.stop()
            let next: AfterLeaving? = afterLeaving
            afterLeaving = nil
            switch next {
            case .connect(let saved): onConnect(saved)
            // After the pop, so this page never shows a host that no longer exists.
            case .delete: model.delete(host)
            case nil: break
            }
        }
        .confirmationDialog("删除“\(host.shownName)”？",
                            isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                afterLeaving = .delete
                dismiss()
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text("保存的密码也会从钥匙串删除。")
        }
    }

    /// "附近的 Mac": only while there is something to show. Searching with no results shows nothing (most
    /// of the time there is nothing to find over Tailscale); without local network access, one line.
    @ViewBuilder
    private var nearbySection: some View {
        if nearby.status == .denied {
            Section("附近的 Mac") {
                Text("允许 Unfold 使用本地网络后，同一 Wi‑Fi 下打开了屏幕共享的 Mac 会出现在这里。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } else if !nearby.macs.isEmpty {
            Section {
                ForEach(nearby.macs) { (mac: NearbyMac) in
                    Button {
                        pick(mac)
                    } label: {
                        HStack {
                            Label(mac.name, systemImage: "desktopcomputer")
                                .foregroundStyle(Color.primary)
                            Spacer()
                            if resolving == mac { ProgressView() }
                        }
                    }
                    .disabled(resolving != nil)
                }
            } header: {
                Text("附近的 Mac")
            } footer: {
                Text("同一 Wi‑Fi 下打开了屏幕共享的 Mac。能找到它的 Tailscale 机器名时会填机器名。")
            }
        }
    }

    /// Fills the form for that Mac: the address (Tailscale name when it maps to one, else the `.local`
    /// name), port and its computer name; nothing of an earlier source stays.
    private func pick(_ mac: NearbyMac) {
        resolving = mac
        Task { @MainActor in
            let found: (host: String, port: UInt16)? = await nearby.address(of: mac)
            resolving = nil
            guard let found = found else {
                model.errorMessage = "找不到“\(mac.name)”的地址，请手动填写。"
                return
            }
            fill(HostFormFill(HostDraft(host: found.host, port: found.port, name: mac.name)))
        }
    }

    /// The network check for the typed address, from `HostPolicy`.
    @ViewBuilder
    private var addressFooter: some View {
        if pasteFailed {
            Label("剪贴板里没有可识别的地址或链接", systemImage: "doc.on.clipboard")
                .foregroundStyle(.orange)
        } else if trimmedAddress.isEmpty {
            Text("Mac 的 Tailscale 地址或机器名，例如 my-mac。")
        } else {
            let c: HostPolicy.Classification = policy
            switch c.decision {
            case .allow:
                Label(c.note, systemImage: "checkmark.shield")
            case .warn:
                Label(c.note, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            case .block:
                Label(c.note, systemImage: "xmark.octagon")
                    .foregroundStyle(.red)
            }
        }
    }

    /// Shown under the password when a link, file or paste came with a password.
    static let droppedPasswordNote: String = "链接里的密码已忽略，请在这里填写。"

    /// Fills the form from pasted text (an address, `unfold://` or `vnc://` link), replacing what an
    /// earlier source filled (see `HostFormFill`).
    private func paste(_ text: String) {
        guard let draft = HostImport.draft(fromText: text) else {
            pasteFailed = true
            return
        }
        fill(HostFormFill(draft))
    }

    /// One source's complete set of fields; the typed password and the 播放 Mac 的声音 switch stay (no
    /// link, file or paste carries the switch).
    private func fill(_ f: HostFormFill) {
        address = f.address
        portText = f.portText
        name = f.name
        username = f.username
        pinnedKey = f.pinnedKey
        droppedPassword = f.droppedPassword
        pasteFailed = false
    }

    private var trimmedAddress: String {
        address.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var policy: HostPolicy.Classification {
        if let r = resolved, r.address == trimmedAddress {
            return HostPolicy.classify(address, resolvedAddresses: r.addresses)
        }
        return HostPolicy.classify(address)
    }

    /// Looks a typed short name up once typing pauses, so a Tailscale machine name is labelled as one.
    /// Only the note under the address uses it; connecting does not wait for it.
    private func resolveShortName() async {
        let name: String = trimmedAddress
        let c: HostPolicy.Classification = HostPolicy.classify(name)
        guard c.kind == .unresolvedName, !c.normalizedHost.contains(".") else { return }
        try? await Task.sleep(nanoseconds: 400_000_000)
        guard !Task.isCancelled else { return }
        let addresses: [String] = await NameResolver.addresses(of: c.normalizedHost)
        guard !Task.isCancelled else { return }
        resolved = (name, addresses)
    }

    private var hasSavedPassword: Bool {
        !isNew && model.hasPassword(host)
    }

    private var port: UInt16? {
        let text: String = portText.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { return 5900 }
        guard let v = Int(text), v >= 1, v <= 65535 else { return nil }
        return UInt16(v)
    }

    private var canSave: Bool {
        guard !trimmedAddress.isEmpty, port != nil, policy.decision != .block else { return false }
        if authKind == .macAccount && username.trimmingCharacters(in: .whitespaces).isEmpty { return false }
        if !hasSavedPassword && password.isEmpty { return false }
        return true
    }

    private func save(connect: Bool) {
        guard let port = port else { return }
        var saved: SavedHost = host
        let a: String = trimmedAddress
        let n: String = name.trimmingCharacters(in: .whitespacesAndNewlines)
        saved.displayName = n.isEmpty ? a : n
        saved.host = a
        saved.port = port
        saved.authKind = authKind
        saved.username = authKind == .macAccount ? username.trimmingCharacters(in: .whitespaces) : nil
        saved.knownHostKeySHA256 = clearPinnedKey ? nil : pinnedKey
        #if EXPERIMENTS
        saved.playsMacSound = authKind == .macAccount && playsMacSound
        #endif
        model.save(saved, password: password)
        password = ""
        if connect { afterLeaving = .connect(saved) }
        dismiss()
    }

    private enum AfterLeaving {
        case connect(SavedHost)
        case delete
    }
}
