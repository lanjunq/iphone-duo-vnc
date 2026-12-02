import SwiftUI
import RFBCore

/// Settings, pushed from the home screen: the switches, demo mode, how-to and about.
struct SettingsView: View {
    let startDemo: () -> Void

    @EnvironmentObject private var model: AppModel

    @AppStorage(AppSettings.autoConnectKey) private var autoConnect: Bool = true
    @AppStorage(AppSettings.naturalScrollingKey) private var naturalScrolling: Bool = true
    @AppStorage(AppSettings.showsStatsKey) private var showsStats: Bool = false
    @AppStorage(AppSettings.copiesMacClipboardKey) private var copiesMacClipboard: Bool = true
    #if EXPERIMENTS
    @AppStorage(AppSettings.pictureInPictureKey) private var pictureInPicture: Bool = false
    #endif
    @AppStorage(AppSettings.pixelFormatKey) private var pixelFormat: WirePixelFormat = .bgrx8888

    var body: some View {
        Form {
            Section {
                Toggle("Connect to Last Mac on Launch", isOn: $autoConnect)
            } footer: {
                Text("Connects automatically only when the password is saved and nothing needs confirming.")
            }

            Section {
                Toggle("Show Desktop Previews", isOn: Binding<Bool>(get: { model.previewsEnabled },
                                                          set: { (on: Bool) in model.setPreviewsEnabled(on) }))
            } footer: {
                Text("When you disconnect or switch apps, the last picture is shrunk to a small image too blurry to read, kept only on this iPhone and not backed up. Turning this off deletes the saved previews.")
            }

            Section {
                Toggle("Copy Mac Text to iPhone Clipboard", isOn: $copiesMacClipboard)
            } footer: {
                Text("During a session, text you copy on the Mac can be pasted on the iPhone right away. It stays on this iPhone and isn't passed to your other devices.")
            }

            Section {
                LabeledContent("Quality") {
                    Picker("Quality", selection: $pixelFormat) {
                        Text("Full").tag(WirePixelFormat.bgrx8888)
                        Text("Data Saver").tag(WirePixelFormat.rgb565)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
            } header: {
                Text("Picture")
            } footer: {
                Text("Use Data Saver when the network is slow and the picture lags: it switches to 16-bit color, which cuts the data to between a quarter and 70% (more on gradients and photos, less on plain text). Gradients and photos show banding; text is unaffected. Takes effect at the next connection.")
            }

            Section("Trackpad") {
                Toggle("Natural Scrolling", isOn: $naturalScrolling)
            }

            Section {
                Toggle("Show Performance Data", isOn: $showsStats)
            } footer: {
                Text("Shows the frame rate, latency and the time of each stage in a corner of the picture, to tell whether a slow picture comes from the network or the phone.")
            }

            #if EXPERIMENTS
            Section {
                Toggle("Experimental: Picture in Picture in the Background", isOn: $pictureInPicture)
            } footer: {
                Text("When you switch to another app during a session, the desktop stays visible in a Picture in Picture window and the connection stays open, but you can't control the Mac; closing the window disconnects. Takes effect at the next connection.")
            }
            #endif

            Section {
                Button("Demo Mode") { startDemo() }
                NavigationLink("How to Use", value: HomeRoute.help)
            }

            Section {
                NavigationLink(value: HomeRoute.about) {
                    LabeledContent("About", value: AboutView.version)
                }
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Short gesture and toolbar guide for the trackpad mode (see spec/pointer-and-gestures.md).
struct HelpView: View {
    var body: some View {
        Form {
            Section {
                LabeledContent("Slide one finger", value: String(localized: "Move the pointer"))
                LabeledContent("Tap", value: String(localized: "Click"))
                LabeledContent("Tap twice quickly", value: String(localized: "Double-click"))
                LabeledContent("Tap, then hold and slide", value: String(localized: "Drag"))
                LabeledContent("Tap with two fingers", value: String(localized: "Right-click"))
                LabeledContent("Slide two fingers", value: String(localized: "Scroll"))
                LabeledContent("Pinch", value: String(localized: "Zoom the picture"))
            } header: {
                Text("Trackpad")
            } footer: {
                Text("The whole picture is a trackpad: clicks land where the pointer is, not where your finger is. The empty space next to the toolbar works as a trackpad too.")
            }

            Section("Add a Mac") {
                Text("Scan the QR code shown on the Mac or open its link, paste an address, pick it under “Nearby Macs”, or type the Mac’s Tailscale address or machine name.")
            }

            Section {
                LabeledContent("Gestures", value: String(localized: "Click, double-click, right-click, swipe up, swipe down"))
                LabeledContent("Keyboard", value: String(localized: "Type, fill in the password, dictate"))
                LabeledContent("Zoom Out / Zoom In", value: String(localized: "Zoom the picture around the pointer"))
                LabeledContent("Lock", value: String(localized: "Watch without controlling"))
                LabeledContent("End", value: String(localized: "Back to the list of Macs"))
            } header: {
                Text("Toolbar")
            } footer: {
                Text("Password: after Face ID, types the saved login password into the Mac’s password field and presses Return; touch and hold it to type another password or a verification code by hand. Swipe up and swipe down are Mission Control and App Exposé from the Mac’s trackpad. While you type, the bar above the keyboard has esc, tab, the arrow keys and the modifier keys; tap a modifier once for the next key only, twice to lock it, and once more to release it.")
            }
        }
        .navigationTitle("How to Use")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Version, source code and open-source licenses.
struct AboutView: View {
    static var version: String {
        let info: [String: Any] = Bundle.main.infoDictionary ?? [:]
        let short: String = info["CFBundleShortVersionString"] as? String ?? "?"
        let build: String = info["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    private static let sourceURL: URL = URL(string: "https://github.com/lanjunq/iphone-duo-vnc")!

    var body: some View {
        Form {
            Section {
                LabeledContent("Name") { Text(verbatim: "Unfold: Remote Desktop") }
                LabeledContent("Version", value: AboutView.version)
            }
            Section {
                Link("Source Code", destination: AboutView.sourceURL)
                NavigationLink("Open Source Licenses", value: HomeRoute.licenses)
            }
        }
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// `LICENSE` and `THIRD_PARTY_NOTICES.md`, bundled as resources.
struct LicensesView: View {
    var body: some View {
        Form {
            Section("Unfold") {
                Text(LicensesView.load("LICENSE"))
                    .font(.footnote)
            }
            Section("Third-Party Code") {
                Text(LicensesView.load("THIRD_PARTY_NOTICES.md"))
                    .font(.footnote)
            }
        }
        .navigationTitle("Open Source Licenses")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Plain text of a bundled file: Markdown headings and code fences stripped, hard-wrapped paragraphs
    /// joined so the text reflows to the screen width.
    static func load(_ name: String) -> String {
        guard let url = Bundle.main.url(forResource: name, withExtension: nil),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return String(localized: "(\(name) not found)") }
        var paragraphs: [String] = []
        var current: [String] = []
        for raw in text.components(separatedBy: "\n") {
            if raw.hasPrefix("```") { continue }
            var line: String = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") {
                line = line.drop(while: { (c: Character) -> Bool in c == "#" }).trimmingCharacters(in: .whitespaces)
            }
            if line.isEmpty {
                if !current.isEmpty { paragraphs.append(current.joined(separator: " ")) }
                current = []
            } else {
                current.append(line)
            }
        }
        if !current.isEmpty { paragraphs.append(current.joined(separator: " ")) }
        return paragraphs.joined(separator: "\n\n")
    }
}
