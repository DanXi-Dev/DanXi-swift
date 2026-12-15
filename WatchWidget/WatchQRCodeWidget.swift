import SwiftUI
import WidgetKit

private struct WatchQRCodeWidgetEntry: TimelineEntry {
    let date: Date
}

private struct WatchQRCodeWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> WatchQRCodeWidgetEntry {
        WatchQRCodeWidgetEntry(date: .now)
    }

    func getSnapshot(in context: Context, completion: @escaping (WatchQRCodeWidgetEntry) -> Void) {
        completion(WatchQRCodeWidgetEntry(date: .now))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<WatchQRCodeWidgetEntry>) -> Void) {
        completion(Timeline(entries: [WatchQRCodeWidgetEntry(date: .now)], policy: .never))
    }
}

struct WatchQRCodeWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "qrcode.fudan.edu.cn", provider: WatchQRCodeWidgetProvider()) { _ in
            WatchQRCodeWidgetView()
                .widgetURL(URL(string: "fduhole://navigation/campus?section=pay")!)
        }
        .configurationDisplayName("Fudan QR Code")
        .description("Open the Fudan QR Code page.")
        .supportedFamilies([
            .accessoryCircular,
            .accessoryCorner,
            .accessoryInline,
            .accessoryRectangular,
        ])
    }
}

private struct WatchQRCodeWidgetView: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        content
            .accessibilityLabel("Fudan QR Code")
    }

    @ViewBuilder
    private var content: some View {
        switch family {
        case .accessoryCircular:
            GeometryReader { proxy in
                let side = min(proxy.size.width, proxy.size.height)
                ZStack {
                    AccessoryWidgetBackground()
                    Image(systemName: "qrcode")
                        .font(.system(size: side * 0.52, weight: .medium))
                        .widgetAccentable()
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
            .containerBackground(.clear, for: .widget)

        case .accessoryCorner:
            GeometryReader { proxy in
                let side = min(proxy.size.width, proxy.size.height)
                ZStack {
                    AccessoryWidgetBackground()
                    Image(systemName: "qrcode")
                        .font(.system(size: side * 0.55, weight: .medium))
                        .widgetAccentable()
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
            .widgetLabel {
                Text("Fudan QR Code")
            }
            .containerBackground(.clear, for: .widget)

        case .accessoryInline:
            Label("Fudan QR Code", systemImage: "qrcode")
                .containerBackground(.clear, for: .widget)

        case .accessoryRectangular:
            HStack(spacing: 10) {
                Image(systemName: "qrcode")
                    .font(.system(size: 28, weight: .medium))
                    .widgetAccentable()

                VStack(alignment: .leading, spacing: 2) {
                    Text("Fudan QR Code")
                        .font(.headline)
                        .lineLimit(1)
                        .widgetAccentable()
                    Text("Open the Fudan QR Code page.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .containerBackground(.fill.tertiary, for: .widget)

        @unknown default:
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "qrcode")
                    .font(.system(size: 24, weight: .medium))
                    .widgetAccentable()
            }
            .containerBackground(.clear, for: .widget)
        }
    }
}

#Preview("Circular", as: .accessoryCircular) {
    WatchQRCodeWidget()
} timeline: {
    WatchQRCodeWidgetEntry(date: .now)
}

#Preview("Corner", as: .accessoryCorner) {
    WatchQRCodeWidget()
} timeline: {
    WatchQRCodeWidgetEntry(date: .now)
}

#Preview("Inline", as: .accessoryInline) {
    WatchQRCodeWidget()
} timeline: {
    WatchQRCodeWidgetEntry(date: .now)
}

#Preview("Rectangular", as: .accessoryRectangular) {
    WatchQRCodeWidget()
} timeline: {
    WatchQRCodeWidgetEntry(date: .now)
}
