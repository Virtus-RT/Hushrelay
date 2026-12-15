use std::cell::RefCell;
use std::path::{Path, PathBuf};

use super::*;
use crate::meeting::import::meeting_file;

fn file() -> MeetingFile {
    let path = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures/hushrelay-meeting/files/valid-phone.hushrelaymeeting");
    let mut file = meeting_file::read(&fs::read(path).unwrap()).unwrap();
    file.start.utc_ms = crate::desktop::events::now_ms() - 3_600_000;
    file
}

struct Root(PathBuf);

impl Root {
    fn new(name: &str) -> Self {
        let path = std::env::temp_dir().join(format!(
            "hushrelay-meeting-undo-{name}-{}",
            std::process::id()
        ));
        let _ = fs::remove_dir_all(&path);
        fs::create_dir_all(&path).unwrap();
        Self(path)
    }
}

impl Drop for Root {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

/// A Trash that keeps what it was given, by name, under the test root.
struct Trash(RefCell<Vec<String>>, PathBuf);

impl Trash {
    fn new(root: &Path) -> Self {
        let place = root.join("..trash");
        fs::create_dir_all(&place).unwrap();
        Self(RefCell::new(Vec::new()), place)
    }

    fn take(&self) -> impl FnMut(&Path) -> Result<()> + '_ {
        |path: &Path| {
            let name = path.file_name().unwrap().to_string_lossy().into_owned();
            fs::rename(path, self.1.join(&name))?;
            self.0.borrow_mut().push(name);
            Ok(())
        }
    }

    fn names(&self) -> Vec<String> {
        self.0.borrow().clone()
    }
}

fn now() -> u64 {
    crate::desktop::events::now_ms()
}

fn add_file(root: &Path, replace: bool, trash: &Trash) -> (Outcome, Option<Undo>) {
    add_in(
        root,
        &file(),
        replace,
        MeetingRetention::Week,
        now(),
        trash.take(),
    )
    .unwrap()
}

#[test]
fn undo_moves_an_added_meeting_to_the_trash() {
    let root = Root::new("added");
    let trash = Trash::new(&root.0);
    let (outcome, undo) = add_file(&root.0, false, &trash);
    let Outcome::Added(id) = outcome else {
        panic!("added: {outcome:?}")
    };
    let undo = undo.unwrap();
    assert_eq!(undo.added, id);
    assert_eq!(undo.previous, None);
    assert!(undo.lines > 0);
    // It survives a restart: a fresh read finds it.
    assert_eq!(current(&root.0, trash.take()), Some(undo));
    undo_in(&root.0, &trash);
    assert_eq!(trash.names(), std::slice::from_ref(&id));
    assert!(!root.0.join(&id).exists());
    assert_eq!(current(&root.0, trash.take()), None);
    assert!(super::undo(&root.0, trash.take()).is_err(), "nothing left");
}

fn undo_in(root: &Path, trash: &Trash) {
    super::undo(root, trash.take()).unwrap();
}

#[test]
fn undoing_a_replace_puts_the_earlier_meeting_back() {
    let root = Root::new("replace");
    let trash = Trash::new(&root.0);
    let (Outcome::Added(first), _) = add_file(&root.0, false, &trash) else {
        panic!("added")
    };
    // The same file again keeps yours, and leaves the first add's Undo alone
    // ending: a Keep mine adds nothing and offers no Undo of its own.
    let (outcome, undo) = add_file(&root.0, false, &trash);
    assert_eq!(outcome, Outcome::KeptMine(first.clone()));
    assert_eq!(undo, None);
    let (outcome, undo) = add_file(&root.0, true, &trash);
    let Outcome::Replaced { id, previous } = outcome else {
        panic!("replaced: {outcome:?}")
    };
    assert_eq!(previous, first);
    assert_eq!(undo.unwrap().previous.as_deref(), Some(first.as_str()));
    assert!(
        trash.names().is_empty(),
        "the earlier meeting waits, not trashed"
    );
    assert!(!root.0.join(&first).exists());
    assert_eq!(here(&root.0), Here::Imported(id.clone()));

    undo_in(&root.0, &trash);
    assert_eq!(trash.names(), [id]);
    assert!(root.0.join(&first).join("manifest.json").is_file());
    assert_eq!(here(&root.0), Here::Imported(first));
}

fn here(root: &Path) -> Here {
    crate::meeting::import::add::here(root, &file().id)
}

#[test]
fn an_edit_ends_the_undo_and_trashes_the_replaced_meeting() {
    let root = Root::new("edited");
    let trash = Trash::new(&root.0);
    let (Outcome::Added(first), _) = add_file(&root.0, false, &trash) else {
        panic!("added")
    };
    let (Outcome::Replaced { id, .. }, Some(_)) = add_file(&root.0, true, &trash) else {
        panic!("replaced")
    };
    let manifest = root.0.join(&id).join("manifest.json");
    let mut text = fs::read_to_string(&manifest).unwrap();
    text.push(' ');
    fs::write(&manifest, text).unwrap();
    assert_eq!(current(&root.0, trash.take()), None);
    assert_eq!(trash.names(), [first]);
    assert!(root.0.join(&id).exists(), "the edited meeting stays");
}

#[test]
fn adding_another_file_ends_the_last_undo() {
    let root = Root::new("another");
    let trash = Trash::new(&root.0);
    let (Outcome::Added(first), _) = add_file(&root.0, false, &trash) else {
        panic!("added")
    };
    let (Outcome::Replaced { id, .. }, _) = add_file(&root.0, true, &trash) else {
        panic!("replaced")
    };
    let mut other = file();
    other.id = "another-meeting".into();
    let (outcome, undo) = add_in(
        &root.0,
        &other,
        false,
        MeetingRetention::Week,
        now(),
        trash.take(),
    )
    .unwrap();
    assert!(matches!(outcome, Outcome::Added(_)));
    assert_eq!(
        trash.names(),
        [first],
        "the replaced meeting went with the old Undo"
    );
    assert_eq!(undo.unwrap().previous, None);
    assert!(root.0.join(&id).exists());
}

#[test]
fn the_sweep_trashes_only_held_meetings_no_undo_names() {
    let root = Root::new("stranded");
    let trash = Trash::new(&root.0);
    let (Outcome::Added(first), _) = add_file(&root.0, false, &trash) else {
        panic!("added")
    };
    let (Outcome::Replaced { .. }, Some(_)) = add_file(&root.0, true, &trash) else {
        panic!("replaced")
    };
    // The meeting the Undo names stays held, so Undo can put it back.
    let stray = root.0.join(HELD).join("stray");
    fs::create_dir_all(&stray).unwrap();
    assert_eq!(sweep_stranded(&root.0, trash.take()).unwrap(), 1);
    assert_eq!(trash.names(), ["stray"]);
    assert!(
        root.0
            .join(HELD)
            .join(&first)
            .join("manifest.json")
            .is_file()
    );

    // With its record gone (a quit before it was written), the held meeting goes.
    fs::remove_file(root.0.join(RECORD)).unwrap();
    assert_eq!(sweep_stranded(&root.0, trash.take()).unwrap(), 1);
    assert_eq!(trash.names(), ["stray".to_owned(), first.clone()]);
    assert!(!root.0.join(HELD).join(&first).exists());
    assert_eq!(sweep_stranded(&root.0, trash.take()).unwrap(), 0);
}

#[test]
fn the_sweep_has_nothing_to_do_without_a_held_folder() {
    let root = Root::new("no-held");
    let trash = Trash::new(&root.0);
    assert_eq!(sweep_stranded(&root.0, trash.take()).unwrap(), 0);
    assert!(trash.names().is_empty());
}
