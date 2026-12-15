import SwiftUI

/// Labs › Tags and bookmark labels: a meeting's tags in its detail, and the editor that changes them. Tags
/// keep the desktop's rules (`HushrelayMeetingTags`) and travel in the meeting file (version 2).
struct MeetingTagsSection: View {
    @Bindable var controller: MeetingController
    let stored: StoredMeeting
    @State private var editing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSectionHeader(title: "Tags")
            SettingsCard {
                Button { editing = true } label: {
                    HStack(spacing: 12) {
                        if stored.meeting.tags.isEmpty {
                            Text("Add tags")
                                .foregroundStyle(HushrelayTheme.textBase)
                        } else {
                            Text(verbatim: stored.meeting.tags.map(MeetingTagChip.isolated).joined(separator: ", "))
                                .foregroundStyle(HushrelayTheme.textBase)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "tag")
                            .foregroundStyle(HushrelayTheme.textMuted)
                            .accessibilityHidden(true)
                    }
                    .font(.body)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 54)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Edit tags"))
                .accessibilityValue(Text(verbatim: stored.meeting.tags.joined(separator: ", ")))
            }
        }
        .sheet(isPresented: $editing) {
            MeetingTagEditor(
                tags: stored.meeting.tags,
                suggestions: HushrelayMeetingTags.all(in: controller.meetings.map(\.meeting))
            ) { controller.setTags($0, in: stored.id) }
        }
    }
}

/// Add, remove and reuse tags; saved as the sheet closes with Done.
struct MeetingTagEditor: View {
    @State var tags: [String]
    let suggestions: [String]
    let save: ([String]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""

    private var unused: [String] {
        suggestions.filter { suggestion in !tags.contains { HushrelayMeetingReader.bodyKey($0) == HushrelayMeetingReader.bodyKey(suggestion) } }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("New tag", text: $draft)
                            .textInputAutocapitalization(.never)
                            .submitLabel(.done)
                            .onSubmit(add)
                        Button("Add", action: add)
                            .disabled(HushrelayMeetingTags.normalize(draft) == nil || tags.count >= HushrelayMeetingTags.limit)
                    }
                } footer: {
                    Text("Up to 20 tags, each up to 64 characters. They stay on this iPhone and travel with the meeting when you export it.")
                }
                if !tags.isEmpty {
                    Section("Tags") {
                        ForEach(tags, id: \.self) { tag in
                            Text(verbatim: MeetingTagChip.isolated(tag))
                                .accessibilityAction(named: Text("Remove")) { tags.removeAll { $0 == tag } }
                        }
                        .onDelete { tags.remove(atOffsets: $0) }
                    }
                }
                if !unused.isEmpty {
                    Section("Used before") {
                        ForEach(unused, id: \.self) { tag in
                            Button {
                                tags = HushrelayMeetingTags.normalize(tags + [tag])
                            } label: {
                                Label { Text(verbatim: MeetingTagChip.isolated(tag)) } icon: { Image(systemName: "plus") }
                            }
                            .accessibilityLabel(Text("Add \(tag)"))
                        }
                    }
                }
            }
            .navigationTitle("Tags")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        add()
                        save(tags)
                        dismiss()
                    }
                }
            }
        }
    }

    private func add() {
        guard !draft.isEmpty else { return }
        tags = HushrelayMeetingTags.normalize(tags + [draft])
        draft = ""
    }
}

/// The tags the list can be filtered by: All, then every tag in use.
struct MeetingTagFilter: View {
    let tags: [String]
    @Binding var selected: String?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(String(localized: "All meetings"), isOn: selected == nil) { selected = nil }
                ForEach(tags, id: \.self) { tag in
                    chip(MeetingTagChip.isolated(tag), isOn: selected.map { HushrelayMeetingReader.bodyKey($0) } == HushrelayMeetingReader.bodyKey(tag)) {
                        selected = tag
                    }
                }
            }
            .padding(.horizontal, 16)
        }
        .accessibilityLabel(Text("Filter by tag"))
    }

    private func chip(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(.subheadline.weight(isOn ? .semibold : .regular))
                .foregroundStyle(isOn ? HushrelayTheme.textContrast : HushrelayTheme.textBase)
                .padding(.horizontal, 12)
                .frame(minHeight: 36)
                .background(isOn ? HushrelayTheme.bgContrast : HushrelayTheme.bgDeep, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

enum MeetingTagChip {
    /// A tag in its own direction-isolated run, so a right-to-left tag can't reorder the text around it.
    static func isolated(_ tag: String) -> String {
        "\u{2068}" + tag + "\u{2069}"
    }
}
