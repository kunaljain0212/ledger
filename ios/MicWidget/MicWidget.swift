import WidgetKit
import SwiftUI

// Home-screen mic widget. A widget cannot record audio; tapping it opens the
// app at homeWidget://voice, which the Flutter side routes to /voice (which
// auto-starts recording). Static, no timeline refresh needed.

struct MicProvider: TimelineProvider {
    func placeholder(in context: Context) -> MicEntry { MicEntry(date: Date()) }

    func getSnapshot(in context: Context, completion: @escaping (MicEntry) -> Void) {
        completion(MicEntry(date: Date()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<MicEntry>) -> Void) {
        completion(Timeline(entries: [MicEntry(date: Date())], policy: .never))
    }
}

struct MicEntry: TimelineEntry { let date: Date }

private let ink = Color(red: 0.92, green: 0.95, blue: 0.93)
private let green = Color(red: 0.12, green: 0.36, blue: 0.25)

struct MicWidgetEntryView: View {
    var entry: MicProvider.Entry
    var body: some View {
        ZStack {
            green
            VStack(spacing: 4) {
                Image(systemName: "mic.fill").font(.system(size: 26)).foregroundColor(ink)
                Text("Speak").font(.system(size: 11, weight: .medium)).foregroundColor(ink)
            }
        }
        // The `homeWidget` query flag is REQUIRED — the home_widget plugin only
        // forwards URLs that carry it (see isWidgetUrl in SwiftHomeWidgetPlugin).
        .widgetURL(URL(string: "homeWidget://voice?homeWidget"))
    }
}

@main
struct MicWidget: Widget {
    let kind = "MicWidget"
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: MicProvider()) { entry in
            if #available(iOS 17.0, *) {
                MicWidgetEntryView(entry: entry).containerBackground(green, for: .widget)
            } else {
                MicWidgetEntryView(entry: entry)
            }
        }
        .configurationDisplayName("Add by voice")
        .description("Tap to speak a transaction.")
        .supportedFamilies([.systemSmall])
    }
}
