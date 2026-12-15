import SwiftUI

/// Labs › Export as text and subtitles: several finished meetings at once, one file each, in one format.
struct MeetingBulkExportSheet: View {
    let meetings: [StoredMeeting]
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: Set<String> = []
    @State private var format = HushrelayMeetingExportFormat.markdown
    @State private var items: [MeetingTextExport] = []
    @State private var failed = false

    private var finished: [StoredMeeting] { meetings.filter { $0.status == .complete } }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Format", selection: $format) {
                        ForEach(HushrelayMeetingExportFormat.allCases) { format in
                            Text(MeetingExportLabels.name(format)).tag(format)
                        }
                    }
                } footer: {
                    Text(MeetingExportLabels.disclosure(.text(format)))
                }
                Section {
                    ForEach(finished) { stored in
                        Button { toggle(stored.id) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: stored.displayTitle)
                                        .foregroundStyle(HushrelayTheme.textBase)
                                        .lineLimit(1)
                                    Text(verbatim: MeetingFormat.subtitle(stored))
                                        .font(.subheadline)
                                        .foregroundStyle(HushrelayTheme.textMuted)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 8)
                                Image(systemName: chosen.contains(stored.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(chosen.contains(stored.id) ? HushrelayTheme.success : HushrelayTheme.textMuted)
                                    .accessibilityHidden(true)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(chosen.contains(stored.id) ? .isSelected : [])
                    }
                } header: {
                    Button(chosen.count == finished.count ? String(localized: "Choose none") : String(localized: "Choose all")) {
                        chosen = chosen.count == finished.count ? [] : Set(finished.map(\.id))
                    }
                    .font(.footnote)
                }
                Section {
                    if failed {
                        Text("Hushrelay couldn't make the files. Try again.")
                            .foregroundStyle(HushrelayTheme.textMuted)
                    } else {
                        ShareLink(items: items) { item in SharePreview(item.url.lastPathComponent) } label: {
                            Label(String(localized: "Share or save \(items.count) files"), systemImage: "square.and.arrow.up")
                        }
                        .disabled(items.isEmpty)
                    }
                }
            }
            .navigationTitle("Export meetings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .task(id: [chosen.sorted().joined(separator: ","), format.rawValue]) { prepare() }
        .onDisappear { MeetingTextExport.discard(items) }
    }

    private func toggle(_ id: String) {
        if chosen.contains(id) { chosen.remove(id) } else { chosen.insert(id) }
    }

    private func prepare() {
        MeetingTextExport.discard(items)
        items = []
        failed = false
        let selected = finished.filter { chosen.contains($0.id) }
        guard !selected.isEmpty else { return }
        do { items = try MeetingTextExport.prepare(selected, format: format) } catch { failed = true }
    }
}
