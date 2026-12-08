# Hushrelay Custom Transformations

<!-- Hushrelay writes this file and replaces it when it changes. -->

This folder configures custom text transformations for Hushrelay. Edit `hushrelay.config.ts` (or `hushrelay.config.js`; keep only one). `hushrelay.d.ts` types `@hushrelay/commands` and is managed by Hushrelay.

Hushrelay runs the config in an embedded QuickJS engine and hot-reloads after local `.ts`/`.js`/`.json` edits (type annotations are erased in place; enums, namespaces, parameter properties, and `import x = require()` are unsupported). No Node, Bun, or npm packages are used.

- Allowed imports: `@hushrelay/commands`, `node:child_process` (`exec`, `execFile`), `node:util` (`promisify`), and relative files (`./lib.ts`, `./data.json`).
- `fetch` and `node:child_process` run only after you approve the config in Hushrelay's Output pane (pass dictated text via `execFile` args/`input`, never a shell string).
- Check types locally with `npx -y -p typescript tsc`. Full contract, limits, and examples: https://virtusrt.ai/hushrelay/docs/transforms

```ts
import { defineHushrelayConfig } from "@hushrelay/commands"

export default defineHushrelayConfig({
  transformations: {
    "trim-whitespace": {
      name: "Trim whitespace",
      description: "Remove leading and trailing whitespace",
      transform: (text) => text.trim(),
    },
  },
})
```

Do not reuse built-in IDs (`lowercase`, `spongebob-case`, `no-trailing-punctuation`).
