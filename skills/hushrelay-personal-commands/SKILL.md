---
name: hushrelay-personal-commands
description: Configure Hushrelay personal deterministic transcript transformations in `~/.config/hushrelay/hushrelay.config.ts`. Use when the user wants to add or change custom text transformations for the Hushrelay voice app.
license: MIT
---

# Hushrelay Personal Transformations

This skill targets current Hushrelay (dev builds now, and the next stable release).
Hushrelay 2.3.1 uses an older runtime; its matching skill installs with
`npx skills add Virtus-RT/Hushrelay#app-v2.3.1 --skill hushrelay-personal-commands`.

Hushrelay runs `~/.config/hushrelay/hushrelay.config.ts` itself, in an embedded JavaScript
engine. There is no package to install and no build step.

1. Check for `~/.config/hushrelay/hushrelay.config.ts` (or `hushrelay.config.js`). If it is
   missing, ask the user to open Hushrelay's Modes pane and choose Create Config,
   or run `hushrelay commands init` if the `hushrelay` CLI is available.
2. Read `~/.config/hushrelay/AGENTS.md` for the current API and limits, and
   `hushrelay.d.ts` for exact types. Hushrelay owns both and rewrites them; do not edit
   them.
3. Edit only the config and files it imports. Scripts are plain TypeScript or
   JavaScript: they can import `@hushrelay/commands` and files in the folder, not
   npm packages, Effect, or Node APIs, and they have no filesystem, network,
   or timer access. Enums, namespaces, and constructor parameter properties are
   rejected.
4. Use `defineHushrelayConfig` from `@hushrelay/commands` and declare pure `transformations`
   entries (`{ id, name, description?, transform(text, context) }`).
5. Transformations must be selected in the mode's Transformations section.
   They run after mode corrections and optional AI rewriting, not for meetings.
6. Run `hushrelay commands check` (macOS) after editing. It loads the config as Hushrelay
   does and prints what it registers or the error with file, line, and column.
   Optionally type-check with `npx -y -p typescript tsc` in `~/.config/hushrelay`. A
   running Hushrelay reloads the config on save and shows load errors in Modes'
   Transformations section.
   If `hushrelay` reports `commands check` as an unrecognized subcommand, stop: the
   user is on an older Hushrelay (such as 2.3.1). Tell them to install the matching
   skill with `npx skills add Virtus-RT/Hushrelay#app-v2.3.1 --skill hushrelay-personal-commands`,
   or to switch to the dev build (https://github.com/Virtus-RT/Hushrelay#downloads).

Completion criterion: the requested behavior is represented in the config,
`hushrelay commands check` succeeds (or, without the CLI, the reload succeeded in
Hushrelay), and any verification gap is reported.
