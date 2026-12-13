# Hushrelay brand

The mark is two rounded pillars with a dot between them. It reads as an **H**,
and as two relay towers passing one quiet signal. It follows the Virtus logo's
pattern: a letterform in ink and one coral dot.

## Sources

| File | Use |
|---|---|
| `hushrelay-logo.svg` | Mark for light backgrounds: ink pillars, coral dot |
| `hushrelay-logo-dark.svg` | Mark for dark backgrounds: ivory pillars, coral dot |
| `hushrelay-logo-mono.svg` | One colour (`currentColor`), for templates, tinting and themed icons |
| `hushrelay-app-icon.svg` | Full-bleed 1024 px app icon tile, the source for every flat raster |
| `../../app/AppIcon.icon` | Icon Composer source for the macOS and iOS app icons (`pillars.svg` and `dot.svg` layers) |

Geometry, on a 64-unit grid: the pillars are 14 × 48 with fully rounded ends,
at x = 3 and x = 47, y = 8. The dot has radius 10 and sits at the centre (32, 32).
The app icon scales the grid by 10.5 and centres it on 1024, so the glyph
covers 57% of the tile's width. These copies draw the same geometry and change
with it:
`HushrelayMarkView` (`ios/HushrelayShared/HushrelayTheme.swift`), the Android
`hushrelay_mark` and `ic_launcher_foreground` drawables, and the site's marks
(`site/src/App.tsx`, `site/src/labs.ts`, `site/public/meetings/index.html`,
`site/scripts/generate/og-meetings.ts`, `site/public/favicon.svg`).

## Colours

The values below come from source, not from a guess:

| Role | Value | Token | Source |
|---|---|---|---|
| Dot (logo accent) | `#eb5e42` | `brand-coral` = `theme-logo-accent` (light and dark) | Virtus `web/lib/shared/tokens/{primitives,semantic-*}.json` |
| Pillars on dark | `#efebe3` | `ivory-07` = `text-05` / `theme-primary-05` (dark) | Virtus tokens |
| Pillars on light | `#1c1c1c` | `virtus-ink-95` | Virtus tokens |
| Tile | `#1c1c1c` to `#000000` at 70% | `virtus-ink-95` to `virtus-ink-100` | Virtus tokens. The stops match the old Icon Composer fill |

The desktop theme's brand colour, `rune_theme_opencode::brand()` (ember step 9,
`#fc533a`), is the same hue in a brighter tone. It stays the colour for brand
highlights inside the app. The logo uses Virtus's own logo accent.

## Generated files

Run `bun run generate:brand` (then `generate:og` and `generate:og-meetings`) from
`site/` after a source changes, and commit the sources and the outputs together.

- `packaging/linux/icons/hicolor/*/apps/ai.virtus.hushrelay.png`: 16 to 512 px, on the macOS rounded tile
- `resources/windows/hushrelay.ico`: 16, 20, 24, 32, 40, 48, 64 and 256 px, stored as PNG
- `assets/icons/menubar-{idle,recording}@2x.png`: 36 px macOS template images
- `.github/assets/hushrelay-icon.png`: 192 px
- `android/play/artwork/icon.png` (512 px, opaque) and `feature-graphic.png` (1024 × 500)
- `assets/brand/store/app-store-icon-1024.png`: 1024 px, opaque, for App Store Connect and press use. The app's own icon comes from `app/AppIcon.icon` in the build
- `site/scripts/og/hushrelay-icon.png`: 1024 px on the macOS rounded tile, the icon the site's cards and OG video load
- `site/public/og.png` and `site/public/meetings/og-meetings.png`

Store screenshots (`android/play/screenshots/`) are captures of the signed app.
Capture them again from a build that carries the new mark. Do not draw them.
