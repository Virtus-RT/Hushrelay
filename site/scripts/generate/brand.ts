// Renders every raster brand asset from the SVG sources in assets/brand/ (see assets/brand/README.md).
// Regenerate with `bun run generate:brand` after changing a source; commit the sources and outputs together.
import { chromium, type Page } from "playwright"
import { mkdirSync, readFileSync, writeFileSync } from "node:fs"
import { dirname } from "node:path"
import { fileURLToPath } from "node:url"

const root = new URL("../../../", import.meta.url)
const path = (relative: string) => fileURLToPath(new URL(relative, root))
const read = (relative: string) => readFileSync(path(relative), "utf8")
const font = readFileSync(new URL("../../node_modules/@fontsource-variable/inter/files/inter-latin-wght-normal.woff2", import.meta.url)).toString("base64")

const appIcon = read("assets/brand/hushrelay-app-icon.svg")
const markDark = read("assets/brand/hushrelay-logo-dark.svg")
const mono = read("assets/brand/hushrelay-logo-mono.svg")

/** The full-bleed tile inside macOS's icon grid: an 824 pt rounded tile centred on a 1024 pt canvas. */
const rounded = (size: number) => {
  const tile = size * (824 / 1024)
  return `<div style="position:absolute;inset:0;display:grid;place-items:center">
  <div style="width:${tile}px;height:${tile}px;border-radius:22.37%;overflow:hidden;box-shadow:0 ${size * 0.01}px ${size * 0.02}px rgba(0,0,0,.3)">${sized(appIcon, tile)}</div></div>`
}
const sized = (svg: string, size: number) => svg.replace("<svg ", `<svg width="${size}" height="${size}" `)

/** The menu bar's template images: black on clear, recording adds a badge cut out of the mark. */
const menubar = (recording: boolean) => {
  const body = mono.replace(/<title>.*<\/title>/, "").replace('fill="currentColor"', 'fill="#000"')
  if (!recording) return body
  return body
    .replace(/<path /, '<mask id="cut"><rect width="64" height="64" fill="#fff"/><circle cx="54" cy="53" r="13" fill="#000"/></mask><path mask="url(#cut)" ')
    .replace("</svg>", '<circle cx="54" cy="53" r="9" fill="#000"/></svg>')
}

const page = (body: string) => `<!doctype html>
<style>
  @font-face { font-family: Inter; src: url(data:font/woff2;base64,${font}) format("woff2"); font-weight: 100 900; }
  html, body { margin: 0; background: transparent; overflow: hidden; }
  svg { display: block; }
</style>${body}`

async function shoot(page_: Page, body: string, width: number, height: number, out: string, clear = true) {
  await page_.setViewportSize({ width, height })
  await page_.setContent(page(body))
  await page_.evaluate(() => document.fonts.ready)
  const png = await page_.screenshot({ omitBackground: clear, type: "png" })
  if (out) {
    mkdirSync(dirname(path(out)), { recursive: true })
    writeFileSync(path(out), png)
  }
  return png
}

/** A Windows .ico holding one PNG per size (supported since Windows Vista). */
function ico(images: [number, Buffer][]) {
  const header = Buffer.alloc(6 + 16 * images.length)
  header.writeUInt16LE(0, 0)
  header.writeUInt16LE(1, 2)
  header.writeUInt16LE(images.length, 4)
  let offset = header.length
  images.forEach(([size, png], i) => {
    const at = 6 + 16 * i
    header.writeUInt8(size >= 256 ? 0 : size, at)
    header.writeUInt8(size >= 256 ? 0 : size, at + 1)
    header.writeUInt16LE(1, at + 4)
    header.writeUInt16LE(32, at + 6)
    header.writeUInt32LE(png.length, at + 8)
    header.writeUInt32LE(offset, at + 12)
    offset += png.length
  })
  return Buffer.concat([header, ...images.map(([, png]) => png)])
}

const featureGraphic = `<div style="width:1024px;height:500px;display:flex;align-items:center;justify-content:center;gap:40px;
  background:radial-gradient(ellipse 520px 300px at 512px 250px, rgba(239,235,227,.06), transparent 70%), linear-gradient(#1c1c1c, #000 70%);
  color:#efebe3;font-family:Inter,sans-serif;font-feature-settings:'cv02','cv03','cv04','cv11','ss01';-webkit-font-smoothing:antialiased">
  ${sized(markDark, 128)}
  <span style="font-size:112px;font-weight:560;letter-spacing:-0.05em;line-height:1;margin-top:-8px">Hushrelay</span>
</div>`

// CHROMIUM_PATH points at another Chromium when Playwright's own isn't downloaded.
const browser = await chromium.launch({ headless: true, executablePath: process.env.CHROMIUM_PATH })
try {
  const tab = await browser.newPage({ deviceScaleFactor: 1 })

  for (const size of [16, 24, 32, 48, 64, 128, 256, 512]) {
    await shoot(tab, rounded(size), size, size, `packaging/linux/icons/hicolor/${size}x${size}/apps/ai.virtus.hushrelay.png`)
  }
  const windows: [number, Buffer][] = []
  for (const size of [16, 20, 24, 32, 40, 48, 64, 256]) windows.push([size, await shoot(tab, rounded(size), size, size, "")])
  writeFileSync(path("resources/windows/hushrelay.ico"), ico(windows))

  await shoot(tab, rounded(192), 192, 192, ".github/assets/hushrelay-icon.png")
  await shoot(tab, rounded(1024), 1024, 1024, "site/scripts/og/hushrelay-icon.png")
  await shoot(tab, sized(menubar(false), 36), 36, 36, "assets/icons/menubar-idle@2x.png")
  await shoot(tab, sized(menubar(true), 36), 36, 36, "assets/icons/menubar-recording@2x.png")

  // Store art is opaque: Google Play masks the 512 px icon itself; App Store Connect refuses transparency.
  await shoot(tab, sized(appIcon, 512), 512, 512, "android/play/artwork/icon.png", false)
  await shoot(tab, featureGraphic, 1024, 500, "android/play/artwork/feature-graphic.png", false)
  await shoot(tab, sized(appIcon, 1024), 1024, 1024, "assets/brand/store/app-store-icon-1024.png", false)
} finally {
  await browser.close()
}
