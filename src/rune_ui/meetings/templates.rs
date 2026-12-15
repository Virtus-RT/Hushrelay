//! Labs › Summary templates (macOS): the Template menu on a finished
//! recording's summary, which writes it again with another template, and
//! Meetings › Settings' default template and saved prompts.

use super::super::controls::{CardRow, button_enabled, icon_described_row};
use super::super::settings::toggle_menu;
use super::*;
use crate::app_settings::{MeetingSummaries, SummaryPrompt};
use crate::meeting::templates::{self as model, Preset, Template};

/// What is typed for a new saved prompt.
#[derive(Default)]
pub(in crate::rune_ui) struct Drafts {
    pub(super) name: TextEdit,
    pub(super) prompt: TextEdit,
}

/// Whether summaries use templates: the lab on, and Apple Intelligence
/// writing them on this Mac.
pub(super) fn on(ui: &Ui) -> bool {
    cfg!(target_os = "macos")
        && crate::labs::Feature::MeetingTemplates.on(&ui.settings)
        && ui.settings.meetings.summaries == MeetingSummaries::Mac
        && ui.platform.notes.is_available()
}

/// A template's name as the pane shows it: a preset's translated, a saved
/// prompt's as written.
fn shown(template: &Template) -> &str {
    match template {
        Template::Preset(preset) => tr(preset.name()),
        Template::Prompt(prompt) => &prompt.name,
    }
}

/// A menu of every preset and saved prompt with `current` checked;
/// choosing one calls `chosen` with its key.
fn picker(
    ui: &Ui,
    p: Paint,
    layer: &mut Vec<El>,
    menu: &'static str,
    current: &Template,
    chosen: fn(&mut Ui, String),
) -> El {
    let menu = Menu::Pick(menu);
    let open = ui.open == Some(menu);
    let prompts = &ui.settings.meetings.summary_prompts;
    let mut labels: Vec<&str> = Preset::ALL.iter().map(|preset| tr(preset.name())).collect();
    labels.extend(prompts.iter().map(|prompt| prompt.name.as_str()));
    let trigger = rune_kit::Select::new(format!("{}-control", menu_key(menu)), &labels)
        .appearance(rune_kit::SelectAppearance::Inline)
        .current(Some(shown(current)))
        .open(open)
        .on_toggle(move |ui: &mut Ui| toggle_menu(ui, menu))
        .trigger(p.k)
        .label(tr("Template"))
        .a11y_value(shown(current));
    let mut picker = KitMenu::new(format!("{}-menu", menu_key(menu)))
        .trigger(trigger)
        .placement(Placement::BottomEnd)
        .gutter(4.0)
        .min_width(340.0)
        .open(open)
        .on_close(|ui: &mut Ui| ui.open = None);
    for preset in Preset::ALL {
        let item = MenuItem::new(tr(preset.name()))
            .description(tr(preset.detail()))
            .checked(*current == Template::Preset(preset));
        picker = picker.item(item.on_select(move |ui: &mut Ui| {
            ui.open = None;
            chosen(ui, preset.id().to_owned());
        }));
    }
    if !prompts.is_empty() {
        picker = picker.separator();
    }
    for prompt in prompts {
        let key = prompt.name.clone();
        let item = MenuItem::new(&prompt.name)
            .description(&prompt.prompt)
            .checked(*current == Template::Prompt(prompt.clone()));
        picker = picker.item(item.on_select(move |ui: &mut Ui| {
            ui.open = None;
            chosen(ui, key.clone());
        }));
    }
    picker.build(p.k, layer)
}

fn menu_key(menu: Menu) -> &'static str {
    match menu {
        Menu::Pick(key) => key,
        _ => "meeting-template",
    }
}

/// The Template menu under a finished recording's summary: picking one keeps
/// it for this recording and writes the summary again with it.
pub(super) fn summary_menu(
    ui: &Ui,
    p: Paint,
    meeting: &Meeting,
    layer: &mut Vec<El>,
) -> Option<El> {
    if !on(ui) || meeting.status != Status::Complete || meeting.notes_running {
        return None;
    }
    let settings = &ui.settings.meetings;
    let current = model::resolve(
        meeting
            .summary_template
            .as_deref()
            .unwrap_or(&settings.summary_template),
        &settings.summary_prompts,
    );
    Some(
        row()
            .key("meeting-template")
            .gap(8.0)
            .center_y()
            .child(text(tr("Template")).font(DESCRIPTION).color(p.faint()))
            .child(picker(
                ui,
                p,
                layer,
                "meeting-template",
                &current,
                summarize_as,
            )),
    )
}

fn summarize_as(ui: &mut Ui, template: String) {
    let Some(id) = ui.meetings.selected.clone() else {
        return;
    };
    ask(ui, MeetingRequest::SummarizeAs { id, template });
}

/// Meetings › Settings under Summaries: the default template and the saved
/// prompts, while summaries use templates.
pub(in crate::rune_ui) fn settings_rows(ui: &Ui, p: Paint, layer: &mut Vec<El>) -> Vec<CardRow> {
    if !on(ui) {
        return Vec::new();
    }
    let settings = &ui.settings.meetings;
    let current = model::resolve(&settings.summary_template, &settings.summary_prompts);
    let mut rows: Vec<CardRow> = vec![
        icon_described_row(
            p,
            "meeting-default-template",
            &super::super::icons::SPARKLES,
            tr("Default template"),
            Some((
                tr("Summaries written after a meeting use it").to_owned(),
                p.muted(),
            )),
            picker(
                ui,
                p,
                layer,
                "meeting-default-template",
                &current,
                |ui: &mut Ui, key| {
                    ui.update(|settings| settings.meetings.summary_template = key);
                },
            )
            .mr(-8.0),
        )
        .into(),
    ];
    for (index, prompt) in settings.summary_prompts.iter().enumerate() {
        rows.push(saved_row(p, index, prompt).into());
    }
    rows.push(add_row(ui, p).into());
    rows
}

fn saved_row(p: Paint, index: usize, prompt: &SummaryPrompt) -> El {
    row()
        .key(format!("saved-prompt-{index}"))
        .gap(12.0)
        .center_y()
        .px(16.0)
        .py(10.0)
        .child(
            col()
                .grow(1.0)
                .shrink()
                .min_w(0.0)
                .gap(2.0)
                .child(text(&prompt.name).font(p.label()).color(p.text()))
                .child(
                    text(&prompt.prompt)
                        .font(DESCRIPTION)
                        .color(p.muted())
                        .wrap(),
                ),
        )
        .child(button(
            p,
            &format!("saved-prompt-remove-{index}"),
            tr("Remove"),
            ButtonKind::Secondary,
            move |ui: &mut Ui, _| remove(ui, index),
        ))
}

fn add_row(ui: &Ui, p: Paint) -> El {
    let drafts = &ui.meetings.templates;
    let ready = model::saved_prompt(&drafts.name.text, &drafts.prompt.text).is_some()
        && ui.settings.meetings.summary_prompts.len() < model::MAX_PROMPTS;
    row()
        .key("saved-prompt-add")
        .gap(8.0)
        .center_y()
        .px(16.0)
        .py(10.0)
        .child(
            TextInput::new(&drafts.name)
                .label(tr("Prompt name"))
                .placeholder(tr("Name"))
                .width(Some(140.0))
                .on_edit(|ui: &mut Ui| &mut ui.meetings.templates.name)
                .build(p.k)
                .key("saved-prompt-name"),
        )
        .child(
            col().grow(1.0).shrink().min_w(0.0).child(
                TextInput::new(&drafts.prompt)
                    .label(tr("Saved prompt"))
                    .placeholder(tr("What should the summary cover?"))
                    .on_edit(|ui: &mut Ui| &mut ui.meetings.templates.prompt)
                    .on_submit(|ui: &mut Ui, _| save(ui))
                    .build(p.k)
                    .key("saved-prompt-text"),
            ),
        )
        .child(button_enabled(
            p,
            "saved-prompt-save",
            tr("Save prompt"),
            ButtonKind::Secondary,
            ready,
            |ui: &mut Ui, _| save(ui),
        ))
}

/// Saves the typed prompt, replacing one with the same name.
fn save(ui: &mut Ui) {
    let drafts = &ui.meetings.templates;
    let Some(prompt) = model::saved_prompt(&drafts.name.text, &drafts.prompt.text) else {
        return;
    };
    let prompts = saved_with(&ui.settings.meetings.summary_prompts, prompt);
    if prompts.len() > model::MAX_PROMPTS {
        return;
    }
    ui.update(|settings| settings.meetings.summary_prompts = prompts);
    ui.meetings.templates = Drafts::default();
}

fn remove(ui: &mut Ui, index: usize) {
    let mut prompts = ui.settings.meetings.summary_prompts.clone();
    if index < prompts.len() {
        prompts.remove(index);
        ui.update(|settings| settings.meetings.summary_prompts = prompts);
    }
}

/// `prompts` with `prompt` replacing the one of its name (ignoring case), or
/// added last.
fn saved_with(prompts: &[SummaryPrompt], prompt: SummaryPrompt) -> Vec<SummaryPrompt> {
    let mut prompts = prompts.to_vec();
    match prompts
        .iter_mut()
        .find(|saved| saved.name.eq_ignore_ascii_case(&prompt.name))
    {
        Some(saved) => *saved = prompt,
        None => prompts.push(prompt),
    }
    prompts
}

#[cfg(test)]
mod tests {
    use super::*;

    fn prompt(name: &str, text: &str) -> SummaryPrompt {
        SummaryPrompt {
            name: name.into(),
            prompt: text.into(),
        }
    }

    #[test]
    fn saving_a_prompt_replaces_one_of_the_same_name() {
        let saved = vec![prompt("Risks", "Old."), prompt("Retro", "Keep.")];
        assert_eq!(
            saved_with(&saved, prompt("risks", "New.")),
            vec![prompt("risks", "New."), prompt("Retro", "Keep.")]
        );
        assert_eq!(saved_with(&saved, prompt("Wins", "Add.")).len(), 3);
    }
}
