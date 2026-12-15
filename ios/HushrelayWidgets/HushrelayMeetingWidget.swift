import AppIntents
import SwiftUI
import WidgetKit

extension HushrelayMeetingWidgetEntry: TimelineEntry {}

/// Reads only the App Group snapshot Hushrelay writes (`HushrelayMeetingWidgetStore`).
struct HushrelayMeetingWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> HushrelayMeetingWidgetEntry {
        HushrelayMeetingWidgetEntry(date: Date(), snapshot: HushrelayMeetingWidgetSnapshot(isOn: true))
    }

    func getSnapshot(in context: Context, completion: @escaping (HushrelayMeetingWidgetEntry) -> Void) {
        completion(HushrelayMeetingWidgetEntry(date: Date(), snapshot: HushrelayMeetingWidgetStore().read()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<HushrelayMeetingWidgetEntry>) -> Void) {
        let entries = HushrelayMeetingWidgetTimeline.entries(HushrelayMeetingWidgetStore().read(), now: Date())
        completion(Timeline(entries: entries, policy: .never))
    }
}

/// Home Screen and Lock Screen: Record a meeting, the one being recorded, and the last one.
struct HushrelayMeetingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: HushrelayMeetingWidgetTimeline.kind, provider: HushrelayMeetingWidgetProvider()) { entry in
            HushrelayMeetingWidgetView(snapshot: entry.snapshot)
                .containerBackground(for: .widget) { Color(red: 0x11 / 255.0, green: 0x13 / 255.0, blue: 0x16 / 255.0) }
        }
        .configurationDisplayName("Meetings")
        .description("Record a meeting on this iPhone and see the last one.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryCircular])
    }
}

private struct HushrelayMeetingWidgetView: View {
    let snapshot: HushrelayMeetingWidgetSnapshot
    @Environment(\.widgetFamily) private var family

    private var isLockScreen: Bool { family == .accessoryRectangular || family == .accessoryCircular }

    var body: some View {
        if !snapshot.isOn {
            off
        } else if family == .accessoryCircular {
            circular
        } else if family == .accessoryRectangular {
            rectangular
        } else {
            home
        }
    }

    private var off: some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: "waveform.badge.mic")
                .accessibilityHidden(true)
            if !isLockScreen || family == .accessoryRectangular {
                Text("Turn on Meeting widget in Hushrelay's Labs.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isLockScreen ? .center : .topLeading)
    }

    private var circular: some View {
        Group {
            switch snapshot.recording {
            case .idle:
                Button(intent: StartHushrelayMeetingIntent()) {
                    Image(systemName: "waveform.badge.mic").font(.title3)
                }
                .accessibilityLabel("Record meeting")
            case .recording, .paused:
                Button(intent: StopHushrelayMeetingIntent()) {
                    Image(systemName: "stop.fill").font(.title3)
                }
                .accessibilityLabel("Stop meeting")
            }
        }
        .buttonStyle(.plain)
        .widgetAccentable()
    }

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 2) {
            primaryButton
            if case .idle = snapshot.recording, let last = snapshot.last {
                lastLine(last, showsTitle: snapshot.titleOnLockScreen)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var home: some View {
        VStack(alignment: .leading, spacing: 8) {
            primaryButton
            Spacer(minLength: 0)
            if let last = snapshot.last {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Last meeting")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(HushrelayTheme.textMuted)
                    lastLine(last, showsTitle: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(HushrelayTheme.textBase)
    }

    @ViewBuilder private var primaryButton: some View {
        switch snapshot.recording {
        case .idle:
            Button(intent: StartHushrelayMeetingIntent()) {
                Label("Record meeting", systemImage: "waveform.badge.mic")
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.plain)
        case .recording(let countsFrom, _):
            HStack(spacing: 6) {
                Button(intent: StopHushrelayMeetingIntent()) {
                    Image(systemName: "stop.fill")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Stop meeting")
                Text(timerInterval: countsFrom...Date.distantFuture, countsDown: false)
                    .monospacedDigit()
                    .font(.subheadline.weight(.semibold))
                    .accessibilityLabel("Recording meeting")
            }
        case .paused(let elapsed, _):
            HStack(spacing: 6) {
                Button(intent: ResumeHushrelayMeetingIntent()) {
                    Image(systemName: "play.fill")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Resume meeting")
                Text("Paused \(clock(Duration.seconds(elapsed)))")
                    .monospacedDigit()
                    .font(.subheadline.weight(.semibold))
            }
        }
    }

    /// A length as Hushrelay's meeting list shows it: 0:23, 32:05, 1:02:40.
    private func clock(_ duration: Duration) -> String {
        duration.formatted(.time(pattern: duration >= .seconds(3_600) ? .hourMinuteSecond : .minuteSecond))
    }

    /// The last meeting: its start and length always; its title only where `showsTitle` (the Home
    /// Screen, or the Lock Screen when the person turned that on), and hidden on a locked iPhone.
    private func lastLine(_ last: HushrelayMeetingWidgetSnapshot.LastMeeting, showsTitle: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            if showsTitle {
                Text(verbatim: last.title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(family == .systemSmall ? 2 : 1)
                    .privacySensitive()
            }
            Text("\(last.start, format: .dateTime.weekday(.abbreviated).hour().minute()) · \(clock(.milliseconds(last.durationMs)))")
                .font(.caption2)
                .foregroundStyle(.secondary)
            switch last.status {
            case .complete: EmptyView()
            case .summaryToWrite: Text("Summary to write").font(.caption2).foregroundStyle(.secondary)
            case .cutShort: Text("Cut short").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}
