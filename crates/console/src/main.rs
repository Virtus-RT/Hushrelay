//! `hushrelay.com`, the console entry point of Hushrelay on Windows. `hushrelay.exe` is a GUI
//! program so launching Hushrelay opens no console window (#850), but shells don't
//! wait for a GUI program or capture its output. A terminal resolves `hushrelay` to
//! `hushrelay.com` first (PATHEXT lists .COM before .EXE), and this runs `hushrelay.exe`
//! with the same arguments, standard handles, and console, waits for it, and
//! exits with its code. Opening the app (`hushrelay`, `hushrelay app [--hidden]`) doesn't
//! wait: the app stays resident, so the terminal returns once it starts, as
//! it would for a GUI program.
//!
//! It finds `hushrelay.exe` beside itself (`versions\<version>\hushrelay.com`), or, as
//! the copy in `%APPDATA%\hushrelay\bin` that PATH names, the version
//! `current-version` points at.

#[cfg(windows)]
fn main() {
    use windows_sys::Win32::Foundation::{FALSE, TRUE};
    use windows_sys::Win32::System::Console::{
        CTRL_BREAK_EVENT, CTRL_C_EVENT, SetConsoleCtrlHandler,
    };

    // Ctrl+C reaches every process on the console: hushrelay.exe handles it, and
    // this stays to report its exit code. Closing the console still ends it.
    unsafe extern "system" fn wait_for_hushrelay(event: u32) -> i32 {
        if event == CTRL_C_EVENT || event == CTRL_BREAK_EVENT {
            TRUE
        } else {
            FALSE
        }
    }
    // SAFETY: registers a handler that lives for the whole process.
    unsafe { SetConsoleCtrlHandler(Some(wait_for_hushrelay), TRUE) };

    let hushrelay = match std::env::current_exe().map(|path| locate(&path)) {
        Ok(Some(hushrelay)) => hushrelay,
        _ => {
            eprintln!(
                "hushrelay: couldn't find hushrelay.exe; reinstall Hushrelay from virtusrt.ai/hushrelay"
            );
            std::process::exit(1);
        }
    };
    let arguments: Vec<_> = std::env::args_os().skip(1).collect();
    let mut command = std::process::Command::new(&hushrelay);
    command.args(&arguments);
    keep_standard_handles_to_hushrelay_exe();
    let result = if opens_app(&arguments) {
        command.spawn().map(|_| 0)
    } else {
        command.status().map(|status| status.code().unwrap_or(1))
    };
    match result {
        Ok(code) => std::process::exit(code),
        Err(error) => {
            eprintln!("hushrelay: couldn't start {}: {error}", hushrelay.display());
            std::process::exit(1);
        }
    }
}

/// Windows hands a child every inheritable handle its parent holds. std
/// gives `hushrelay.exe` inheritable copies of these standard handles as its own,
/// but the originals (inheritable when a shell passed in a pipe) would reach
/// `hushrelay.exe` too, under values it never sees as standard handles, and from
/// there the resident Hushrelay that `hushrelay start` and `hushrelay restart` open: the
/// caller's pipe would stay open, and the shell reading it waiting, for as
/// long as Hushrelay runs. So only the copies cross into `hushrelay.exe`.
#[cfg(windows)]
fn keep_standard_handles_to_hushrelay_exe() {
    use windows_sys::Win32::Foundation::{
        HANDLE_FLAG_INHERIT, INVALID_HANDLE_VALUE, SetHandleInformation,
    };
    use windows_sys::Win32::System::Console::{
        GetStdHandle, STD_ERROR_HANDLE, STD_INPUT_HANDLE, STD_OUTPUT_HANDLE,
    };
    for id in [STD_INPUT_HANDLE, STD_OUTPUT_HANDLE, STD_ERROR_HANDLE] {
        // SAFETY: reads this process's standard handle and clears only its
        // inherit flag; the handle stays open and usable here.
        unsafe {
            let handle = GetStdHandle(id);
            if !handle.is_null() && handle != INVALID_HANDLE_VALUE {
                SetHandleInformation(handle, HANDLE_FLAG_INHERIT, 0);
            }
        }
    }
}

/// `hushrelay`, `hushrelay app`, or `hushrelay app --hidden`: the resident app, not a command
/// that finishes. A headless render (`hushrelay app -- --snap …`) or `--help` does.
#[cfg_attr(not(windows), allow(dead_code))]
fn opens_app(arguments: &[std::ffi::OsString]) -> bool {
    match arguments.split_first() {
        None => true,
        Some((first, rest)) => first == "app" && rest.iter().all(|argument| argument == "--hidden"),
    }
}

#[cfg(not(windows))]
fn main() {
    eprintln!("hushrelay-console is Hushrelay's Windows console entry point");
    std::process::exit(2);
}

/// `hushrelay.exe` beside `console`, or in the version `current-version` beside
/// its folder names.
#[cfg_attr(not(windows), allow(dead_code))]
fn locate(console: &std::path::Path) -> Option<std::path::PathBuf> {
    let folder = console.parent()?;
    let beside = folder.join("hushrelay.exe");
    if beside.is_file() {
        return Some(beside);
    }
    let support = folder.parent()?;
    let version = std::fs::read_to_string(support.join("current-version")).ok()?;
    let version = version.trim();
    let named = !version.is_empty()
        && version
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || b".+_-".contains(&byte));
    let current = support.join("versions").join(version).join("hushrelay.exe");
    (named && current.is_file()).then_some(current)
}

#[cfg(test)]
mod tests {
    use super::{locate, opens_app};

    #[test]
    fn only_opening_the_app_returns_without_waiting() {
        let opens =
            |arguments: &[&str]| opens_app(&arguments.iter().map(Into::into).collect::<Vec<_>>());
        assert!(opens(&[]));
        assert!(opens(&["app"]));
        assert!(opens(&["app", "--hidden"]));
        assert!(!opens(&["app", "--", "--snap", "out.png"]));
        assert!(!opens(&["app", "--help"]));
        assert!(!opens(&["status", "--json"]));
        assert!(!opens(&["listen"]));
        assert!(!opens(&["--version"]));
    }

    #[test]
    fn finds_hushrelay_beside_it_or_through_current_version() {
        let root = std::env::temp_dir().join(format!("hushrelay-console-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let version = root.join("versions").join("3.4.0");
        std::fs::create_dir_all(&version).unwrap();
        std::fs::create_dir_all(root.join("bin")).unwrap();
        std::fs::write(version.join("hushrelay.exe"), b"").unwrap();

        assert_eq!(
            locate(&version.join("hushrelay.com")),
            Some(version.join("hushrelay.exe"))
        );
        let bin = root.join("bin").join("hushrelay.com");
        assert_eq!(locate(&bin), None, "no current-version yet");
        std::fs::write(root.join("current-version"), "3.4.0\n").unwrap();
        assert_eq!(locate(&bin), Some(version.join("hushrelay.exe")));
        std::fs::write(root.join("current-version"), "..\\..\\elsewhere").unwrap();
        assert_eq!(
            locate(&bin),
            None,
            "a pointer that leaves versions is ignored"
        );
        let _ = std::fs::remove_dir_all(root);
    }
}
