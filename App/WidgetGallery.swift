#if DEBUG || TESTHOOKS
import SwiftUI
import DuoVNCKit

/// Debug and Profile only (`-DuoVNCPage widgets`, `widgets-dark`): the widgets' views at an iPhone's widget
/// sizes, with and without a preview and with no Mac saved, in one screen for a screenshot. Adding a real
/// widget to the simulator's home screen needs taps. Tinted and clear appearances exist only on the home
/// screen itself.
struct WidgetGallery: View {
    @EnvironmentObject var model: AppModel
    let colorScheme: ColorScheme

    /// The widget sizes of a 6.3-inch iPhone, in points.
    private static let small: CGSize = CGSize(width: 170, height: 170)
    private static let medium: CGSize = CGSize(width: 364, height: 170)

    var body: some View {
        gallery
            .environment(\.colorScheme, colorScheme)
            .navigationTitle("Widgets")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var gallery: some View {
        let now: Date = Date()
        let hosts: [WidgetHost] = WidgetSnapshot(savedHosts: model.hosts, previewsEnabled: true).hosts
        let first: MacWidgetContent = MacWidgetContent(host: hosts.first, preview: hosts.first.flatMap { (h: WidgetHost) -> UIImage? in model.previews[h.id] }, date: now)
        let second: MacWidgetContent = MacWidgetContent(host: hosts.dropFirst().first, preview: nil, date: now)
        let none: MacWidgetContent = MacWidgetContent(host: nil, preview: nil, date: now)
        return VStack(spacing: 16) {
            HStack(spacing: 16) {
                tile(Self.small) { ConnectWidgetView(content: first) }
                tile(Self.small) { ConnectWidgetView(content: none) }
            }
            tile(Self.medium) { DesktopWidgetView(content: first) }
            tile(Self.medium) { DesktopWidgetView(content: second) }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(uiColor: .systemGroupedBackground))
    }

    /// Stands in for the widget container: the default content margins, background and corner shape.
    private func tile<Content: View>(_ size: CGSize, @ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(16)
            .frame(width: size.width, height: size.height)
            .background(.fill.tertiary)
            .background(Color(uiColor: .secondarySystemGroupedBackground))
            .containerShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}
#endif
