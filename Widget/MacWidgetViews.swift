import SwiftUI
import WidgetKit
import DuoVNCKit

// The widgets' views (spec/widgets.md). Compiled into the widget extension, and into the app only for the
// Debug and Profile gallery page that renders them for screenshots (`-DuoVNCPage widgets`).

/// What one widget shows at one moment.
struct MacWidgetContent {
    /// nil when no Mac is saved.
    var host: WidgetHost?
    /// The host's desktop preview; nil when there is none, it cannot be read, or previews are off.
    var preview: UIImage?
    /// The time the entry is for: "today" and "yesterday" are relative to it.
    var date: Date

    /// What a tap opens: the connect link, or just the app when no Mac is saved.
    var url: URL? {
        host.map { (h: WidgetHost) -> URL in AppLink.connectURL(hostID: h.id) }
    }

    var lastConnected: String? {
        LastConnectedText.describe(host?.lastConnectedAt, now: date, calendar: Calendar.current)
    }
}

/// systemSmall: one tap connects. The Mac symbol, the name and what a tap does.
struct ConnectWidgetView: View {
    let content: MacWidgetContent

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Image(systemName: "desktopcomputer")
                .font(.title2)
                .foregroundStyle(.tint)
                .widgetAccentable()
            Spacer(minLength: 0)
            Text(content.host?.name ?? "Unfold")
                .font(.headline)
                .lineLimit(2)
            content.host == nil ? Text("Add Mac") : Text("Connect")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

/// systemMedium: the last desktop seen, laid out like the home-screen row: a 16:10 picture on the left,
/// the name and the last connection on the right.
struct DesktopWidgetView: View {
    let content: MacWidgetContent

    var body: some View {
        HStack(spacing: 12) {
            // The picture takes the full height first; the text column gets what is left.
            PreviewTile(image: content.preview)
                .frame(maxHeight: .infinity)
                .layoutPriority(1)
            VStack(alignment: .leading, spacing: 2) {
                Text(content.host?.name ?? "Unfold")
                    .font(.headline)
                    .lineLimit(2)
                if let subtitle = content.host == nil ? String(localized: "Add Mac") : content.lastConnected {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

/// The 16:10 picture, or the home screen's placeholder (system fill and the Mac symbol) without one.
private struct PreviewTile: View {
    let image: UIImage?

    var body: some View {
        Rectangle()
            .fill(.fill.tertiary)
            .aspectRatio(16.0 / 10.0, contentMode: .fit)
            .overlay {
                if let image = image {
                    Image(uiImage: image)
                        .resizable()
                        .widgetAccentedRenderingMode(.accentedDesaturated)
                        .aspectRatio(contentMode: .fill)
                        .privacySensitive()
                } else {
                    Image(systemName: "desktopcomputer")
                        .font(.title)
                        .foregroundStyle(.secondary)
                        .widgetAccentable()
                }
            }
            .clipShape(ContainerRelativeShape())
    }
}
