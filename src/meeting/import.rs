//! Meetings that arrive from outside: an audio file this Mac transcribes
//! (Meetings › Import audio…), or a `.hushrelaymeeting` file another
//! Hushrelay wrote (`hushrelay meetings import`).

pub mod add;
#[cfg(target_os = "macos")]
mod audio;
pub mod meeting_file;
mod sidecar;
pub mod undo;

#[cfg(target_os = "macos")]
pub(crate) use audio::import;
pub use sidecar::{ImportedFile, SIDECAR_FILE, next_step_line, recorded_on, recorder_clock};

/// The audio files Meetings › Import audio… offers and the native decoder
/// reads.
pub const AUDIO_EXTENSIONS: &[&str] = &["wav", "m4a", "mp3", "aiff", "aif", "caf"];

/// Labs › More ways to import meetings: FLAC, and video whose sound alone is
/// transcribed.
pub const MORE_EXTENSIONS: &[&str] = &["flac", "mp4", "mov", "m4v"];

/// A meeting file's extension (docs/specs/hushrelay-meeting.md).
pub const MEETING_FILE_EXTENSION: &str = "hushrelaymeeting";

/// What a dropped or chosen file is to Meetings.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Kind {
    /// Audio or video to transcribe; video and FLAC only when `more`.
    Media,
    /// A `.hushrelaymeeting` file another Hushrelay exported.
    MeetingFile,
    Other,
}

/// `path`'s kind by its extension, any case; video, FLAC, and meeting files
/// only with Labs › More ways to import meetings (`more`).
pub fn kind(path: &std::path::Path, more: bool) -> Kind {
    let Some(extension) = path.extension().and_then(std::ffi::OsStr::to_str) else {
        return Kind::Other;
    };
    let listed = |list: &[&str]| {
        list.iter()
            .any(|known| extension.eq_ignore_ascii_case(known))
    };
    if listed(AUDIO_EXTENSIONS) || (more && listed(MORE_EXTENSIONS)) {
        Kind::Media
    } else if more && extension.eq_ignore_ascii_case(MEETING_FILE_EXTENSION) {
        Kind::MeetingFile
    } else {
        Kind::Other
    }
}

#[cfg(test)]
mod tests {
    use std::path::Path;

    use super::{Kind, kind};

    #[test]
    fn video_flac_and_meeting_files_need_the_lab() {
        assert_eq!(kind(Path::new("call.M4A"), false), Kind::Media);
        assert_eq!(kind(Path::new("call.mov"), false), Kind::Other);
        assert_eq!(kind(Path::new("call.MOV"), true), Kind::Media);
        assert_eq!(kind(Path::new("call.flac"), true), Kind::Media);
        assert_eq!(kind(Path::new("a.hushrelaymeeting"), false), Kind::Other);
        assert_eq!(
            kind(Path::new("a.hushrelaymeeting"), true),
            Kind::MeetingFile
        );
        assert_eq!(kind(Path::new("notes.txt"), true), Kind::Other);
        assert_eq!(kind(Path::new("call"), true), Kind::Other);
    }
}
