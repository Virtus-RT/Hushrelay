pub(crate) mod airpods;
pub(crate) mod annotate_overlays;
pub(crate) mod app;
pub(crate) mod atspi;
pub(crate) mod audio_control;
pub(crate) mod background;
pub(crate) mod clipboard;
pub(crate) mod context;
pub(crate) mod dictation;
pub(crate) mod dictation_helpers;
pub(crate) mod gnome_shortcuts;
pub(crate) mod gsettings;
pub(crate) mod icons;
// Keep `linux_input::tests` in the test path for check-linux.yml's Xvfb filter.
#[path = "linux/input.rs"]
pub(crate) mod linux_input;
pub(crate) use linux_input as input;
pub(crate) mod live_typing;
pub(crate) mod login_item;
pub(crate) mod meeting_capsules;
pub(crate) mod output;
pub(crate) mod paste;
pub(crate) mod pipewire;
pub(crate) mod pointer_output;
pub(crate) mod portal;
pub(crate) mod remote_desktop;
pub(crate) mod rune_hud;
pub(crate) mod service;
pub(crate) mod session;
pub(crate) mod tray;
pub(crate) mod typed_text;

use std::path::PathBuf;
use std::sync::atomic::AtomicBool;

use clap::{CommandFactory, Parser, Subcommand};
use color_eyre::Result;

use crate::control::cli::ControlCli;
use crate::linux::service::{Activation, Launch};

#[derive(Parser)]
#[command(
    name = "hushrelay",
    version = crate::VERSION,
    long_version = option_env!("HUSHRELAY_LOCAL_LONG_VERSION"),
    about = "Local, observable voice recognition (Linux beta)",
    long_about = "Local, observable voice recognition (Linux beta).\n\n\
        Control commands (status, dictation, settings, model, window, …) drive the one running \
        Hushrelay over its owner-only socket and never launch it, except `start` and `restart`. Every \
        one takes --json for a versioned reply (docs/cli.md). Exit codes: 0 done or nothing to \
        change, 1 refused or failed, 2 usage, 3 Hushrelay isn't running.",
    after_help = "Run `hushrelay <command> --help` for details, or `hushrelay settings list` for every setting."
)]
struct Cli {
    #[command(subcommand)]
    command: Option<Command>,
}

#[derive(Subcommand)]
enum Command {
    #[command(flatten)]
    Control(ControlCli),
    /// Open the Hushrelay window, starting Hushrelay when it is not running (the default).
    App {
        /// Start Hushrelay in the background without opening the window.
        #[arg(long)]
        hidden: bool,
        /// Arguments for a headless render, such as `--snap out.png --scene dark`.
        #[arg(last = true)]
        rune_args: Vec<String>,
    },
    /// Run Hushrelay in the foreground without opening the window (systemd's entry point).
    Service {
        /// Run only the local API as a direct child whose stdin is owned by
        /// the host application (the TypeScript SDK).
        #[arg(long, hide = true)]
        embedded: bool,
    },
    /// Quit Hushrelay after its accepted work finishes (same as `hushrelay quit`).
    #[command(hide = true)]
    Stop,
    /// Run X11 or Wayland hotkey dictation and automatic paste until interrupted.
    Dictate {
        /// Select an input device by a case-insensitive name fragment.
        #[arg(long)]
        device: Option<String>,
    },
    /// List microphone devices visible through ALSA.
    Devices,
}

/// What a command adopts from this desktop before it starts any thread.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
enum SessionAdoption {
    /// The service and the foreground listener also adopt with no display at
    /// all (#756).
    Service,
    /// A launcher adopts only behind Xwayland's `DISPLAY`, so the session it
    /// computes and writes to `session.env` is the one its service reports.
    /// The adopted `WAYLAND_DISPLAY` is what makes winit choose Wayland,
    /// matching `LinuxSession::detect`, even when `DISPLAY` is also set.
    Launcher,
}

/// The service and the foreground `hushrelay dictate` listener adopt the session's
/// Wayland display when their unit or shell has none (#756, #1506). A
/// launcher adopts only behind Xwayland's `DISPLAY`, before it computes or
/// writes the session environment; with no display at all it keeps today's
/// behavior, including "Start Hushrelay from your graphical login session" when it
/// would start the unit. The window, commands that only forward or read, and
/// the embedded service keep whatever display their parent gave them.
fn session_adoption(command: &Command) -> Option<SessionAdoption> {
    match command {
        Command::Service { embedded: false } | Command::Dictate { .. } => {
            Some(SessionAdoption::Service)
        }
        // `hushrelay start` spawns `hushrelay app --hidden`, which is the launcher that
        // writes session.env; `hushrelay restart` writes it itself.
        Command::App { rune_args, .. } if rune_args.is_empty() => Some(SessionAdoption::Launcher),
        Command::Control(ControlCli::Restart { .. }) => Some(SessionAdoption::Launcher),
        _ => None,
    }
}

pub(crate) fn run(shutdown: &'static AtomicBool) -> Result<()> {
    let activation = crate::linux::service::Activation::take_from_environment();
    crate::linux::service::refresh_x_authority();
    color_eyre::install()?;
    let command = Cli::parse().command.unwrap_or(Command::App {
        hidden: false,
        rune_args: Vec::new(),
    });
    // Before the log, which starts a thread, and before `hushrelay restart` writes
    // session.env: a launcher and the service it talks to must agree on the
    // session (#756, #1506).
    let adopted = match session_adoption(&command) {
        Some(SessionAdoption::Service) => crate::linux::service::adopt_wayland_display(),
        Some(SessionAdoption::Launcher) => {
            crate::linux::service::adopt_wayland_display_for_launcher()
        }
        None => None,
    };
    // Control and read commands talk to the running Hushrelay or read files: no
    // log, lock, or Hushrelay of their own.
    let command = match command {
        Command::Control(command) => {
            crate::control::cli::finish(crate::control::cli::run(command, Cli::command))
        }
        Command::Stop => crate::control::cli::finish(crate::control::cli::send(
            crate::control::ControlCommand::Quit { force: false },
            Default::default(),
        )),
        command => command,
    };
    // Rune reads its own flags (`--snap`, `--scene`, …) from the process
    // arguments. A render draws fixtures: no log or data folder of its own.
    if let Command::App { rune_args, .. } = &command
        && !rune_args.is_empty()
    {
        crate::rune_ui::render();
        return Ok(());
    }
    let log_dir = crate::app_paths::init_process_logging(shutdown)?;
    if let Some(wayland_display) = adopted {
        tracing::info!(%wayland_display, "adopted the session's Wayland display");
    }
    // 2.3.1's updater installed this build into its own folder.
    if matches!(
        command,
        Command::App { .. } | Command::Service { embedded: false }
    ) && crate::updater::legacy::take_over()
    {
        return Ok(());
    }

    let event_path = log_dir.join("live.ndjson");
    match command {
        Command::App { hidden, .. } => launch(&activation, !hidden, event_path, shutdown),
        Command::Service { embedded: true } => {
            crate::local_api::run_service(&log_dir, event_path, true, shutdown)
        }
        Command::Service { embedded: false } => {
            match crate::linux::app::run(event_path, shutdown, None) {
                // A unit start that lost the race to another launch has nothing to do.
                Err(_) if crate::linux::service::another_instance_answers() => Ok(()),
                result => result,
            }
        }
        Command::Dictate { device } => {
            let _instance = crate::desktop::instance::acquire("listener")?;
            crate::labs::log_launch();
            let settings = crate::app_settings::AppSettings::load()?;
            crate::linux::dictation::initialize_feedback(&settings);
            crate::linux::dictation::run(
                &event_path,
                device.as_deref(),
                shutdown,
                &settings,
                crate::linux::dictation::DictationOutput::from_settings(
                    &settings,
                    crate::history::History::open_default(settings.history_retention).ok(),
                ),
                None,
                Default::default(),
                // Only shortcuts drive a foreground listener: the service's
                // `hushrelay` commands can't reach it.
                crate::linux::input::CommandQueue::disconnected(),
                Default::default(),
                std::sync::mpsc::channel().1,
            )
        }
        Command::Devices => {
            for device in crate::audio::input_device_names()? {
                println!("{device}");
            }
            Ok(())
        }
        Command::Control(_) | Command::Stop => unreachable!("handled before logging"),
    }
}

/// Forwards to the running Hushrelay, starts its systemd unit, or becomes Hushrelay.
fn launch(
    activation: &Activation,
    show: bool,
    event_path: PathBuf,
    shutdown: &'static AtomicBool,
) -> Result<()> {
    loop {
        match crate::linux::service::launch(activation, show)? {
            Launch::Forwarded => return Ok(()),
            Launch::BecomeInstance => {}
        }
        match crate::linux::app::run(
            event_path.clone(),
            shutdown,
            show.then(|| activation.clone()),
        ) {
            // Another launch claimed the data root first; forward to it.
            Err(_) if crate::linux::service::another_instance_answers() => continue,
            result => return result,
        }
    }
}

#[cfg(test)]
mod tests {
    use clap::{CommandFactory, Parser};

    use super::{Cli, Command, ControlCli, SessionAdoption, session_adoption};

    #[test]
    fn the_cli_prints_completion_scripts() {
        use clap_complete::Shell;

        for shell in [Shell::Bash, Shell::Zsh, Shell::Fish] {
            let mut script = Vec::new();
            clap_complete::generate(shell, &mut Cli::command(), "hushrelay", &mut script);
            let script = String::from_utf8(script).expect("a completion script is UTF-8");
            assert!(
                script.contains("dictation"),
                "{shell:?} script has no dictation"
            );
            assert!(
                script.contains("service"),
                "{shell:?} script has no Linux-only service command"
            );
        }
    }

    #[test]
    fn the_service_adopts_any_display_and_launchers_only_xwayland() {
        assert_eq!(
            session_adoption(&Command::Service { embedded: false }),
            Some(SessionAdoption::Service)
        );
        assert_eq!(
            session_adoption(&Command::Dictate { device: None }),
            Some(SessionAdoption::Service)
        );
        assert_eq!(session_adoption(&Command::Service { embedded: true }), None);
        assert_eq!(
            session_adoption(&Command::App {
                hidden: true,
                rune_args: Vec::new(),
            }),
            Some(SessionAdoption::Launcher)
        );
        assert_eq!(
            session_adoption(&Command::Control(ControlCli::Restart {
                force: false,
                output: Default::default(),
            })),
            Some(SessionAdoption::Launcher)
        );
        // `hushrelay start` sends the detached `hushrelay app --hidden` that adopts.
        assert_eq!(
            session_adoption(&Command::Control(ControlCli::Start {
                output: Default::default(),
            })),
            None
        );
        assert_eq!(
            session_adoption(&Command::App {
                hidden: true,
                rune_args: vec!["--snap".into(), "out.png".into()],
            }),
            None
        );
        assert_eq!(session_adoption(&Command::Devices), None);
    }

    #[test]
    fn the_shared_control_commands_parse_beside_linuxs_own() {
        Cli::command().debug_assert();
        let parse = |arguments: &[&str]| Cli::try_parse_from(arguments).map(|cli| cli.command);
        for arguments in [
            &["hushrelay", "status", "--json"][..],
            &["hushrelay", "dictation", "stop", "--print"],
            &["hushrelay", "paste-last"],
            &["hushrelay", "typed-text"],
            &["hushrelay", "settings", "set", "sound_effects", "off"],
            &[
                "hushrelay",
                "model",
                "use",
                "parakeet_v3",
                "--language",
                "pl",
            ],
            &["hushrelay", "model", "install"],
            &["hushrelay", "model", "status"],
            &["hushrelay", "window", "show", "history"],
            &["hushrelay", "vocabulary", "add", "Rune"],
            &["hushrelay", "history", "clear", "--yes"],
            &["hushrelay", "check-for-updates"],
            &["hushrelay", "launch-at-login", "on"],
            &["hushrelay", "logs", "-n", "5"],
            &["hushrelay", "meetings", "list"],
            &["hushrelay", "mcp"],
            &["hushrelay", "commands", "check"],
            &["hushrelay", "onboarding", "reset"],
            &["hushrelay", "annotate", "status"],
            &["hushrelay", "capture", "draw"],
            &["hushrelay", "labs"],
            &["hushrelay", "restart", "--force"],
            &["hushrelay", "start"],
        ] {
            assert!(
                matches!(parse(arguments), Ok(Some(Command::Control(_)))),
                "{arguments:?}"
            );
        }
        assert!(matches!(
            parse(&["hushrelay", "quit", "--force"]),
            Ok(Some(Command::Control(ControlCli::Quit { force: true, .. })))
        ));
        assert!(matches!(
            parse(&["hushrelay", "stop"]),
            Ok(Some(Command::Stop))
        ));
        assert!(matches!(
            parse(&["hushrelay", "app", "--hidden"]),
            Ok(Some(Command::App { hidden: true, .. }))
        ));
        assert!(matches!(parse(&["hushrelay"]), Ok(None)));
    }
}
