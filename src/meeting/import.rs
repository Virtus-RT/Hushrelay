//! Meetings that arrive from outside: an audio file this Mac transcribes
//! (Meetings › Import audio…), or a `.hushrelaymeeting` file another
//! Hushrelay wrote (`hushrelay meetings import`).

pub mod add;
#[cfg(target_os = "macos")]
mod audio;
pub mod meeting_file;
mod sidecar;

#[cfg(target_os = "macos")]
pub(crate) use audio::import;
pub use sidecar::{ImportedFile, SIDECAR_FILE, next_step_line, recorded_on, recorder_clock};
