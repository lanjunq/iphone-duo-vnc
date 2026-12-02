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
                Toggle("打开时连接上次的 Mac", isOn: $autoConnect)
            } footer: {
                Text("密码已保存、连接时不需要再确认任何提示，才会自动连接。")
            }

            Section {
                Toggle("在首页显示桌面预览", isOn: Binding<Bool>(get: { model.previewsEnabled },
                                                          set: { (on: Bool) in model.setPreviewsEnabled(on) }))
            } footer: {
                Text("断开或切到后台时，把最后的画面缩成看不清文字的小图，只存在这台手机上，不进备份。关掉会删除已存的预览。")
            }

            Section {
                Toggle("Mac 上拷贝的文字放进手机剪贴板", isOn: $copiesMacClipboard)
            } footer: {
                Text("连接期间在 Mac 上拷贝文字，手机上就能直接粘贴。只在这台手机上，不经通用剪贴板传到别的设备。")
            }

            Section {
                LabeledContent("画质") {
                    Picker("画质", selection: $pixelFormat) {
                        Text("完整").tag(WirePixelFormat.bgrx8888)
                        Text("省流量").tag(WirePixelFormat.rgb565)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
            } header: {
                Text("画面")
            } footer: {
                Text("网络慢、画面跟不上时用省流量：改用 16 位色，数据量大约降到四分之一到七成（渐变、照片多的画面省得多，纯文字省得少）。渐变和照片上会有色带，文字不受影响。下次连接时生效。")
            }

            Section("触控板") {
                Toggle("自然滚动", isOn: $naturalScrolling)
            }

            Section {
                Toggle("显示性能数据", isOn: $showsStats)
            } footer: {
                Text("在画面一角显示帧率、延迟和各段耗时，用来看卡顿是网络慢还是手机慢。")
            }

            #if EXPERIMENTS
            Section {
                Toggle("试验：切到后台时画中画", isOn: $pictureInPicture)
            } footer: {
                Text("已连接时切到别的 app，桌面缩成画中画浮窗继续显示，期间保持连接、不能操作；关掉浮窗就断开。下次连接时生效。")
            }
            #endif

            Section {
                Button("演示模式") { startDemo() }
                NavigationLink("使用方法", value: HomeRoute.help)
            }

            Section {
                NavigationLink(value: HomeRoute.about) {
                    LabeledContent("关于", value: AboutView.version)
                }
            }
        }
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Short gesture and toolbar guide for the trackpad mode (see spec/pointer-and-gestures.md).
struct HelpView: View {
    var body: some View {
        Form {
            Section {
                LabeledContent("单指滑动", value: "移动光标")
                LabeledContent("轻点", value: "单击")
                LabeledContent("快速点两下", value: "双击")
                LabeledContent("点一下再按住滑动", value: "拖拽")
                LabeledContent("双指轻点", value: "右键")
                LabeledContent("双指滑动", value: "滚动")
                LabeledContent("双指捏合", value: "放大画面")
            } header: {
                Text("触控板")
            } footer: {
                Text("整个画面就是触控板，在光标所在处点击，和手指在哪里无关。工具栏旁的空白处也能当触控板用。")
            }

            Section("添加 Mac") {
                Text("扫 Mac 上出的二维码或点链接、粘贴地址、在“附近的 Mac”里选，或手动填 Mac 的 Tailscale 地址或机器名。")
            }

            Section {
                LabeledContent("手势", value: "单击、双击、右键、上滑、下滑")
                LabeledContent("键盘", value: "打字、填入密码、口述")
                LabeledContent("缩小 / 放大", value: "以光标为中心缩放画面")
                LabeledContent("锁定", value: "只看不操作")
                LabeledContent("断开", value: "回到首页")
            } header: {
                Text("工具栏")
            } footer: {
                Text("密码：过面容 ID 后，在 Mac 的密码框里填入已保存的登录密码并回车；长按可以手动输入其他密码或验证码。上滑、下滑是 Mac 触控板的调度中心和 App 窗口一览。打字时键盘上方有 esc、tab、方向键和修饰键；修饰键点一次只作用于下一个键，点两次锁定，再点一次松开。")
            }
        }
        .navigationTitle("使用方法")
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
                LabeledContent("名称", value: "Unfold: Remote Desktop")
                LabeledContent("版本", value: AboutView.version)
            }
            Section {
                Link("源代码", destination: AboutView.sourceURL)
                NavigationLink("开源许可", value: HomeRoute.licenses)
            }
        }
        .navigationTitle("关于")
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
            Section("第三方代码") {
                Text(LicensesView.load("THIRD_PARTY_NOTICES.md"))
                    .font(.footnote)
            }
        }
        .navigationTitle("开源许可")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Plain text of a bundled file: Markdown headings and code fences stripped, hard-wrapped paragraphs
    /// joined so the text reflows to the screen width.
    static func load(_ name: String) -> String {
        guard let url = Bundle.main.url(forResource: name, withExtension: nil),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "（找不到 \(name)）" }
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
