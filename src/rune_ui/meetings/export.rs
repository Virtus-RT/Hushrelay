//! Labs › Export meetings as text and subtitles in a meeting's detail: the
//! ⋯ menu's Export as submenu, the save dialog, and the request that writes
//! the file (`crate::meeting::export_formats`).

use rune_kit::MenuEntry;

use super::*;
use crate::meeting::export_formats::Format;

/// The save dialog while it is open: for which meeting, in which format.
pub(in crate::rune_ui) struct Chooser {
    pending: Pending,
    id: String,
    format: Format,
}

fn label(format: Format) -> &'static str {
    match format {
        Format::Markdown => tr("Markdown"),
        Format::Text => tr("Plain text"),
        Format::TextTimestamps => tr("Text with timestamps"),
        Format::TextSpeakers => tr("Text with speakers"),
        Format::Srt => tr("SRT subtitles"),
        Format::Vtt => tr("WebVTT subtitles"),
    }
}

fn extension(format: Format) -> &'static [&'static str] {
    match format {
        Format::Markdown => &["md"],
        Format::Text | Format::TextTimestamps | Format::TextSpeakers => &["txt"],
        Format::Srt => &["srt"],
        Format::Vtt => &["vtt"],
    }
}

/// Export as and its formats, for a finished meeting while the lab is on.
pub(super) fn menu_items(ui: &Ui, meeting: &Meeting, menu: KitMenu, items: &mut usize) -> KitMenu {
    if !crate::labs::Feature::MeetingExportFormats.on(&ui.settings)
        || meeting.status != Status::Complete
    {
        return menu;
    }
    let entries = Format::ALL
        .into_iter()
        .map(|format| {
            let id = meeting.id.clone();
            let start_ms = meeting.start_ms;
            MenuEntry::item(
                MenuItem::new(label(format))
                    .key(format!("meeting-export-{}", format.key()))
                    .on_select(move |ui: &mut Ui| {
                        ui.open = None;
                        ui.meetings.export_open = false;
                        choose(ui, id.clone(), start_ms, format);
                    }),
            )
        })
        .collect();
    *items += 1;
    menu.item(
        MenuItem::new(tr("Export as"))
            .key("meeting-export-as")
            .submenu(entries, ui.meetings.export_open)
            .on_submenu(|ui: &mut Ui, open| ui.meetings.export_open = open),
    )
}

/// The save dialog, offering the meeting file's name with the format's
/// suffix.
fn choose(ui: &mut Ui, id: String, start_ms: u64, format: Format) {
    if ui.meetings.export_chooser.is_some() {
        return;
    }
    ui.meetings.action_error = None;
    let waker = ui.modes.waker.clone();
    let wake = move || {
        if let Some(waker) = &waker {
            waker();
        }
    };
    let pending = crate::desktop::file_dialog::open(
        Dialog {
            title: tr("Export meeting").into(),
            target: Target::Save {
                filters: vec![Filter {
                    label: label(format).into(),
                    extensions: extension(format),
                }],
                file_name: crate::meeting::export_formats::file_name(start_ms, format),
            },
            directory: crate::app_paths::document_dir(),
        },
        wake,
    );
    ui.meetings.export_chooser = Some(Chooser {
        pending,
        id,
        format,
    });
}

/// The save dialog's answer: a chosen path is written where meetings are
/// carried out. True when the answer changed what the pane shows.
pub(in crate::rune_ui) fn poll(ui: &mut Ui) -> bool {
    // A submenu left open by an item that closed the menu itself would
    // reopen with it.
    if ui.open != Some(Menu::MeetingActions) {
        ui.meetings.export_open = false;
    }
    let Some(choice) = ui
        .meetings
        .export_chooser
        .as_ref()
        .and_then(|chooser| chooser.pending.poll())
    else {
        return false;
    };
    let Some(chooser) = ui.meetings.export_chooser.take() else {
        return false;
    };
    match choice {
        Ok(Some(path)) => {
            ask(
                ui,
                MeetingRequest::Export {
                    id: chooser.id,
                    format: chooser.format,
                    path,
                },
            );
        }
        Ok(None) => {}
        Err(error) => ui.meetings.action_error = Some(error),
    }
    true
}
