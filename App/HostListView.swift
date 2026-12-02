import SwiftUI
import UIKit
import DuoVNCKit
import DuoVNCSession
import RFBCore

/// A session to open full screen.
struct SessionLaunch: Identifiable {
    let id: UUID = UUID()
    let endpoint: SessionEndpoint
    let title: String
    /// The saved host this session connects to (nil for demo mode and development launches).
    let hostID: UUID?
}

/// Every page before a session is pushed onto the home screen's navigation stack.
enum HomeRoute: Hashable {
    case settings
    case help
    case about
    case licenses
    /// Prefilled from a link, a file or the development hook; nil = empty.
    case addHost(HostDraft?)
    /// `reason` explains why the page opened by itself (e.g. the password is missing).
    case editHost(UUID, reason: String?)
    #if DEBUG || TESTHOOKS
    /// Screenshots of the widgets' views (`-DuoVNCPage widgets|widgets-dark`); no other way in.
    case widgetGallery(dark: Bool)
    #endif
}

/// A LAN / unknown-name host waiting for "仍然连接".
struct PolicyPrompt: Identifiable {
    let id: UUID = UUID()
    let host: SavedHost
    let note: String
}

/// The home screen (title Unfold): the saved Macs, one tap to connect.
struct HostListView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject private var appDelegate: AppDelegate
    /// Links from `ConnectMacIntent`, routed like opened URLs.
    @ObservedObject private var linkInbox: AppLinkInbox = AppLinkInbox.shared
    @State private var path: [HomeRoute] = []
    @State private var launch: SessionLaunch? = nil
    @State private var policyPrompt: PolicyPrompt? = nil
    @State private var blockedMessage: String? = nil
    @State private var pendingDelete: SavedHost? = nil
    /// A Mac a link asked to connect to while a session to another Mac was open: connected once that session is gone.
    @State private var connectAfterSession: SavedHost? = nil

    var body: some View {
        NavigationStack(path: $path) {
            home
                .navigationTitle("Unfold")
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        NavigationLink(value: HomeRoute.settings) {
                            Image(systemName: "gearshape")
                        }
                        .accessibilityLabel("Settings")
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        NavigationLink(value: HomeRoute.addHost(nil)) {
                            Image(systemName: "plus")
                        }
                        .accessibilityLabel("Add Mac")
                    }
                }
                .navigationDestination(for: HomeRoute.self) { (route: HomeRoute) in
                    destination(route)
                }
        }
        .onAppear {
            launchHooks()
            routeInbox()
        }
        .onOpenURL { (url: URL) in
            open(url)
        }
        .onChange(of: linkInbox.inbox.pending) {
            routeInbox()
        }
        .fullScreenCover(item: $launch, onDismiss: {
            if let host = connectAfterSession {
                connectAfterSession = nil
                connect(model.host(id: host.id) ?? host)
            }
        }) { item in
            SessionScreen(launch: item,
                          onConnected: {
                              if let id = item.hostID { model.markConnected(id) }
                          },
                          onClose: { launch = nil })
                .environmentObject(model)
                .ignoresSafeArea()
                .statusBarHidden(true)
                .persistentSystemOverlays(.hidden)
                .defersSystemGestures(on: .all)
        }
        .confirmationDialog(pendingDelete.map { (h: SavedHost) -> String in String(localized: "Delete “\(h.shownName)”?") } ?? "",
                            isPresented: deleteShown, titleVisibility: .visible, presenting: pendingDelete) { host in
            Button("Delete", role: .destructive) { model.delete(host) }
            Button("Cancel", role: .cancel) { }
        } message: { _ in
            Text("Its saved password is deleted from the Keychain too.")
        }
        .alert("Connection Not Encrypted", isPresented: policyPromptShown, presenting: policyPrompt) { prompt in
            Button("Connect Anyway") { start(prompt.host) }
            Button("Cancel", role: .cancel) { }
        } message: { prompt in
            Text(prompt.note)
        }
        .alert("Can't Connect", isPresented: blockedShown) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(blockedMessage ?? "")
        }
        .alert("Something Went Wrong", isPresented: errorShown) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .modifier(FoldAvoiding())
    }

    @ViewBuilder
    private var home: some View {
        if model.hosts.isEmpty {
            ContentUnavailableView {
                Label("No Macs Yet", systemImage: "desktopcomputer")
            } description: {
                Text("Turn on Screen Sharing on the Mac, and put this iPhone and the Mac on the same Tailscale network.")
            } actions: {
                NavigationLink(value: HomeRoute.addHost(nil)) {
                    Text("Add Mac")
                }
                .buttonStyle(.borderedProminent)
                Button("Try Demo Mode") {
                    startDemo()
                }
            }
        } else {
            List {
                Section("My Macs") {
                    ForEach(model.hosts) { host in
                        Button {
                            connect(host)
                        } label: {
                            HostRow(host: host, showsPreview: model.previewsEnabled, preview: model.previews[host.id])
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                model.delete(host)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            Button {
                                path.append(HomeRoute.editHost(host.id, reason: nil))
                            } label: {
                                Label("Edit", systemImage: "pencil")
                            }
                        }
                        .contextMenu {
                            Button {
                                path.append(HomeRoute.editHost(host.id, reason: nil))
                            } label: {
                                Label("Edit", systemImage: "pencil")
                            }
                            Button(role: .destructive) {
                                pendingDelete = host
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func destination(_ route: HomeRoute) -> some View {
        switch route {
        case .settings:
            SettingsView(startDemo: { startDemo() })
        case .help:
            HelpView()
        case .about:
            AboutView()
        case .licenses:
            LicensesView()
        case .addHost(let draft):
            HostEditView(host: draft?.savedHost ?? SavedHost(displayName: "", host: ""), isNew: true,
                         reason: draft?.droppedPassword == true ? HostEditView.droppedPasswordNote : nil,
                         onConnect: { (host: SavedHost) in connectAfterPop(host) })
        case .editHost(let id, let reason):
            if let host = model.host(id: id) {
                HostEditView(host: host, isNew: false, reason: reason,
                             onConnect: { (saved: SavedHost) in connectAfterPop(saved) })
            } else {
                ContentUnavailableView("This Mac Was Deleted", systemImage: "desktopcomputer")
            }
        #if DEBUG || TESTHOOKS
        case .widgetGallery(let dark):
            WidgetGallery(colorScheme: dark ? .dark : .light)
        #endif
        }
    }

    private var deleteShown: Binding<Bool> {
        Binding<Bool>(get: { pendingDelete != nil }, set: { shown in if !shown { pendingDelete = nil } })
    }

    private var policyPromptShown: Binding<Bool> {
        Binding<Bool>(get: { policyPrompt != nil }, set: { shown in if !shown { policyPrompt = nil } })
    }

    private var blockedShown: Binding<Bool> {
        Binding<Bool>(get: { blockedMessage != nil }, set: { shown in if !shown { blockedMessage = nil } })
    }

    private var errorShown: Binding<Bool> {
        Binding<Bool>(get: { model.errorMessage != nil }, set: { shown in if !shown { model.errorMessage = nil } })
    }

    private func startDemo() {
        launch = SessionLaunch(endpoint: SessionEndpoint.demo, title: String(localized: "Demo Mode"), hostID: nil)
    }

    /// The add / edit page has popped itself (it calls back once it is off screen); the session opens
    /// from the home screen.
    private func connectAfterPop(_ host: SavedHost) {
        path.removeAll()
        connect(model.host(id: host.id) ?? host)
    }

    /// Applies `HostPolicy` before connecting.
    private func connect(_ host: SavedHost) {
        let c: HostPolicy.Classification = HostPolicy.classify(host.host)
        var target: SavedHost = host
        target.host = c.normalizedHost
        switch c.decision {
        case .block:
            blockedMessage = c.note
        case .warn:
            policyPrompt = PolicyPrompt(host: target, note: c.note)
        case .allow:
            start(target)
        }
    }

    private func start(_ host: SavedHost) {
        guard let credential = model.credential(for: host) else {
            let reason: String = host.authKind == .macAccount ? String(localized: "Fill in the Mac user name and password first")
                : String(localized: "Fill in the VNC password first")
            path = [HomeRoute.editHost(host.id, reason: reason)]
            return
        }
        launch = SessionLaunch(endpoint: SessionEndpoint.remote(host: host, credential: credential),
                               title: host.shownName, hostID: host.id)
    }

    /// Every link and file the app is opened with ends up here. A link that adds a Mac only opens a page for
    /// the user to confirm: nothing connects, nothing is saved; a session that is open stays open and the page
    /// waits underneath it. A link that connects to a saved Mac (a widget) does what tapping its row does; an
    /// open session to another Mac ends first, one to the same Mac just stays.
    private func open(_ url: URL) {
        guard let link = model.link(for: url) else {
            model.errorMessage = String(localized: "Unfold can't read this link or file.")
            return
        }
        open(link)
    }

    /// A link an App Intent left in the inbox (Shortcuts, Siri, Spotlight, the control): routed as if the app had
    /// been opened with it.
    private func routeInbox() {
        if let link = linkInbox.take() { open(link) }
    }

    /// The one router for every link, whether it came as a URL or from the inbox.
    private func open(_ link: AppLink) {
        switch link {
        case .addHost(let draft):
            path = [HomeRoute.addHost(draft)]
        case .connectHost(let id):
            guard let host = model.host(id: id) else {
                model.errorMessage = String(localized: "Can't find this Mac. It may have been deleted.")
                return
            }
            path.removeAll()
            if let current = launch {
                guard current.hostID != id else { return }
                connectAfterSession = host
                launch = nil
            } else {
                connect(host)
            }
        }
    }

    /// Runs once per process, when the home screen first appears: development launch arguments, then the
    /// automatic connection to the last Mac (`AutoConnect`). Coming back from a session or from the
    /// background never connects again.
    private func launchHooks() {
        #if DEBUG || TESTHOOKS
        DebugOrientation.apply(to: nil)
        #endif
        guard model.autoConnectOnce.take() else { return }
        // Development aid: `-DuoVNCDemo` (e.g. `xcrun simctl launch booted com.lanjunq.duovnc -DuoVNCDemo`)
        // opens demo mode directly.
        if ProcessInfo.processInfo.arguments.contains("-DuoVNCDemo") {
            startDemo()
        }
        // Opened by a link, a file or an App Intent: that is what the user came for.
        var suppressed: Bool = launch != nil || appDelegate.launchedToOpenURL || linkInbox.inbox.suppressesAutoConnect
        #if DEBUG || TESTHOOKS
        debugLaunchHooks()
        suppressed = suppressed || launch != nil || DebugLaunch.suppressesAutoConnect
        #endif
        let decision: AutoConnect.Decision = AutoConnect.decide(
            enabled: AppSettings.autoConnectEnabled, suppressed: suppressed, hosts: model.hosts,
            hasCredential: { (h: SavedHost) -> Bool in model.credential(for: h) != nil })
        if case .connect(let host) = decision {
            connect(host)
        }
    }

    #if DEBUG || TESTHOOKS
    private func debugLaunchHooks() {
        // Development aid for simulator runs without touch input: connect straight to a Mac
        // from environment variables (pass them with the SIMCTL_CHILD_ prefix; see DebugLaunch).
        // Debug and Profile builds only; nothing is stored.
        if launch == nil, let auto = DebugLaunch.autoConnectEndpoint {
            launch = SessionLaunch(endpoint: auto.endpoint, title: auto.title, hostID: nil)
        }
        // Screenshots: open one page directly (`-DuoVNCPage`, see DebugLaunch).
        switch DebugLaunch.page {
        case "settings": path = [HomeRoute.settings]
        case "help": path = [HomeRoute.settings, HomeRoute.help]
        case "about": path = [HomeRoute.settings, HomeRoute.about]
        case "licenses": path = [HomeRoute.settings, HomeRoute.about, HomeRoute.licenses]
        case "widgets": path = [HomeRoute.widgetGallery(dark: false)]
        case "widgets-dark": path = [HomeRoute.widgetGallery(dark: true)]
        case "add": path = [HomeRoute.addHost(DebugLaunch.pageAddress.map { (a: String) -> HostDraft in HostDraft(host: a) })]
        case "edit":
            if let first = model.hosts.first { path = [HomeRoute.editHost(first.id, reason: nil)] }
        default: break
        }
        if let url = DebugLaunch.openURL { open(url) }
    }
    #endif
}

private struct HostRow: View {
    let host: SavedHost
    /// Previews are on: the row starts with the preview, or its placeholder while there is none.
    let showsPreview: Bool
    let preview: UIImage?

    var body: some View {
        HStack(spacing: 12) {
            if showsPreview {
                DesktopThumbnail(image: preview)
            }
            titles
        }
    }

    private var titles: some View {
        VStack(alignment: .leading, spacing: 2) {
            // Fixed colors: inside a list button, hierarchical styles would take the accent tint.
            Text(host.shownName)
                .foregroundStyle(Color.primary)
            if let subtitle = LastConnectedText.describe(host.lastConnectedAt, now: Date(), calendar: Calendar.current) {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(Color.secondary)
            }
        }
    }
}

/// The desktop preview at the start of a host row, or a placeholder with the system Mac symbol until
/// one is stored. 16:10 like most Mac screens; other shapes are cropped to fill.
private struct DesktopThumbnail: View {
    let image: UIImage?

    var body: some View {
        let shape: RoundedRectangle = RoundedRectangle(cornerRadius: 6, style: .continuous)
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Color(uiColor: .tertiarySystemFill)
                Image(systemName: "desktopcomputer")
                    .font(.title3)
                    .foregroundStyle(Color.secondary)
            }
        }
        .frame(width: 72, height: 45)
        .clipShape(shape)
        .accessibilityHidden(true)
    }
}

/// Keeps the host list off the iPhone Duo fold while the device is partly folded: the list moves to
/// the side of the fold that `LayoutEngine.foldFreeRect` picks (laptop posture: the lower half) and the
/// other side stays empty. Without a fold, or with the book posture's vertical fold, nothing changes.
private struct FoldAvoiding: ViewModifier {
    @State private var insets: EdgeInsets = EdgeInsets()

    func body(content: Content) -> some View {
        content
            .environment(\.avoidsFold, insets != EdgeInsets())
            .padding(insets)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(FoldProbe { (bounds: CGRect, divisions: [CGRect]) in
                let free: CGRect = LayoutEngine.foldFreeRect(in: bounds, divisions: divisions)
                let next: EdgeInsets = EdgeInsets(top: free.minY - bounds.minY, leading: free.minX - bounds.minX,
                                                  bottom: bounds.maxY - free.maxY, trailing: bounds.maxX - free.maxX)
                if next != insets {
                    insets = next
                }
            })
    }
}

extension EnvironmentValues {
    /// The pages are kept to one side of a fold (`FoldAvoiding`, laptop posture).
    @Entry var avoidsFold: Bool = false
}

/// Reports its bounds and the fold regions crossing it (see `DuoHardware`).
private struct FoldProbe: UIViewRepresentable {
    let onChange: (CGRect, [CGRect]) -> Void

    func makeUIView(context: Context) -> FoldProbeView {
        let view: FoldProbeView = FoldProbeView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.onChange = onChange
        return view
    }

    func updateUIView(_ uiView: FoldProbeView, context: Context) {
        uiView.onChange = onChange
    }
}

/// Reads the reserved regions in `updateConstraints()`, which UIKit re-runs when they change, and again
/// after every layout pass (rotation changes the bounds).
final class FoldProbeView: UIView {
    var onChange: ((CGRect, [CGRect]) -> Void)?
    private var lastBounds: CGRect = .null
    private var lastDivisions: [CGRect] = []

    override class var requiresConstraintBasedLayout: Bool { true }

    override func updateConstraints() {
        report()
        super.updateConstraints()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        report()
    }

    private func report() {
        let divisions: [CGRect] = DuoHardware.reservedRegions(in: self).activeDivisions
        guard bounds != lastBounds || divisions != lastDivisions else { return }
        lastBounds = bounds
        lastDivisions = divisions
        let current: CGRect = bounds
        // Outside the SwiftUI update pass that may be running now.
        DispatchQueue.main.async { [weak self] in
            self?.onChange?(current, divisions)
        }
    }
}
