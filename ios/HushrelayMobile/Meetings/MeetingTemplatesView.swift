import SwiftUI

/// Labs › Summary templates on a meeting: write its summary again as a preset or a saved prompt, and
/// manage the saved prompts. The summary it has stays until the new one is written.
struct MeetingTemplateMenu: View {
    @Bindable var controller: MeetingController
    let id: String
    @State private var managing = false
    @State private var recipes: [MeetingRecipe] = []

    var body: some View {
        Menu {
            Section("Presets") {
                ForEach(MeetingPreset.allCases, id: \.self) { preset in
                    Button {
                        summarize(.preset(preset))
                    } label: {
                        Text(verbatim: preset.name)
                        Text(verbatim: preset.detail)
                    }
                }
            }
            if !recipes.isEmpty {
                Section("Saved prompts") {
                    ForEach(recipes) { recipe in
                        Button { summarize(.recipe(recipe)) } label: { Text(verbatim: recipe.name) }
                    }
                }
            }
            Button("Edit saved prompts…", systemImage: "square.and.pencil") { managing = true }
        } label: {
            Label("Summarize again as…", systemImage: "text.badge.star")
        }
        .disabled(controller.summarizingID != nil)
        .accessibilityHint(Text("Writes this meeting's summary again on this iPhone with the template you pick."))
        .onAppear { recipes = MeetingRecipes().all }
        .sheet(isPresented: $managing, onDismiss: { recipes = MeetingRecipes().all }) {
            MeetingRecipesSheet()
        }
    }

    private func summarize(_ template: MeetingTemplate) {
        Task { await controller.summarizeAgain(id, template: template) }
    }
}

/// Settings › Labs › Meetings › Default template: what automatic summaries use, and the saved prompts.
struct MeetingDefaultTemplateRow: View {
    @State private var current = MeetingTemplateDefault().template
    @State private var recipes = MeetingRecipes().all
    @State private var managing = false

    var body: some View {
        SettingsAdaptiveRow {
            VStack(alignment: .leading, spacing: 2) {
                Text("Default template")
                    .foregroundStyle(HushrelayTheme.textBase)
                Text("Summaries written after a meeting use it.")
                    .font(.footnote)
                    .foregroundStyle(HushrelayTheme.textMuted)
            }
        } control: {
            Menu {
                Picker("Default template", selection: Binding(get: { current }, set: choose)) {
                    ForEach(MeetingPreset.allCases, id: \.self) { preset in
                        Text(verbatim: preset.name).tag(MeetingTemplate.preset(preset))
                    }
                    ForEach(recipes) { recipe in
                        Text(verbatim: recipe.name).tag(MeetingTemplate.recipe(recipe))
                    }
                }
                Divider()
                Button("Edit saved prompts…", systemImage: "square.and.pencil") { managing = true }
            } label: {
                Text(verbatim: current.name)
            }
            .accessibilityLabel(Text("Default template"))
            .accessibilityValue(Text(verbatim: current.name))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .sheet(isPresented: $managing, onDismiss: refresh) { MeetingRecipesSheet() }
    }

    private func choose(_ template: MeetingTemplate) {
        MeetingTemplateDefault().template = template
        refresh()
    }

    private func refresh() {
        recipes = MeetingRecipes().all
        current = MeetingTemplateDefault().template
    }
}

/// The saved prompts: add one with a name and what to ask for, or delete one. They stay on this iPhone.
struct MeetingRecipesSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var recipes = MeetingRecipes().all
    @State private var name = ""
    @State private var prompt = ""

    private var draft: MeetingRecipe? { MeetingRecipe(name: name, prompt: prompt) }
    private var full: Bool { recipes.count >= MeetingRecipes.limit }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                        .accessibilityLabel(Text("Saved prompt name"))
                    TextField("What should the summary cover?", text: $prompt, axis: .vertical)
                        .lineLimit(3...8)
                        .accessibilityLabel(Text("Saved prompt"))
                    Button("Save prompt") { add() }
                        .disabled(draft == nil || full)
                } header: {
                    Text("New saved prompt")
                } footer: {
                    if full {
                        Text("You have \(MeetingRecipes.limit) saved prompts. Delete one to add another.")
                    } else {
                        Text("Apple's on-device model follows it when it writes a summary, using only what was said. Saved prompts stay on this iPhone and are never in an exported file.")
                    }
                }
                if !recipes.isEmpty {
                    Section("Saved prompts") {
                        ForEach(recipes) { recipe in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: recipe.name).font(.body.weight(.semibold))
                                Text(verbatim: recipe.prompt).font(.subheadline).foregroundStyle(.secondary)
                            }
                            .accessibilityElement(children: .combine)
                        }
                        .onDelete { offsets in
                            for index in offsets { MeetingRecipes().delete(recipes[index].id) }
                            recipes = MeetingRecipes().all
                        }
                    }
                }
            }
            .navigationTitle("Saved prompts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func add() {
        guard let draft, MeetingRecipes().save(draft) else { return }
        recipes = MeetingRecipes().all
        name = ""
        prompt = ""
    }
}
