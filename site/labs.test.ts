// The Labs pages: what each lab's page links and says, and the index's order.
import { expect, test } from "bun:test"
import { readFileSync } from "node:fs"
import { join } from "node:path"
import { cardLine, cardVersion, inSource, type Lab, newestFirst, renderIndex, renderLab, STABLE_SOURCE_PATH } from "./src/labs"
import catalog from "./src/labs.json"

const origin = "https://dev.virtusrt.ai/hushrelay"
const labs = catalog.labs as Lab[]
const yolo = labs.find((lab) => lab.id === "yolo-mode")!

test("a lab's page opens it in Hushrelay and offers the Dev build until stable has it", () => {
  const html = renderLab(yolo, { dev: true }, origin)
  expect(html).toContain('href="hushrelay://labs/yolo-mode">Open in Hushrelay</a>')
  expect(html).toContain('href="/hushrelay/download/dev">Get Hushrelay Dev for Mac</a>')
  expect(html).toContain('href="/hushrelay/download/dev/windows-x64-setup">Windows</a>')
  expect(html).toContain("In the Dev build, not yet in a stable release.")
  expect(html).toContain('<meta property="og:url" content="https://dev.virtusrt.ai/hushrelay/labs/yolo-mode">')
  expect(html).toContain(`<meta property="og:image" content="https://dev.virtusrt.ai/hushrelay/labs/yolo-mode.png?v=${cardVersion(yolo)}">`)
  expect(html).toContain('<meta name="twitter:card" content="summary_large_image">')
  expect(html).toContain("<title>YOLO mode · Hushrelay Labs</title>")

  const stable = renderLab(yolo, { stable: "3.5.0" }, origin)
  expect(stable).toContain('href="/hushrelay/">Get Hushrelay</a>')
  expect(stable).toContain("In Hushrelay 3.5.0 and later.")
})

test("a lab the Mac doesn't have offers no deep link", () => {
  const windows = labs.find((lab) => !lab.oses.includes("macos"))!
  const html = renderLab(windows, { dev: true }, origin)
  expect(html).not.toContain("hushrelay://")
  expect(html).toContain(`hushrelay labs on ${windows.id}`)
})

test("the stable release has a lab when its source names it", () => {
  expect(inSource(yolo, 'Self::YoloMode => "yolo-mode",')).toBe(true)
  expect(inSource(yolo, 'Self::Yolo => "yolo",')).toBe(false)
  const source = readFileSync(join(import.meta.dirname, "..", STABLE_SOURCE_PATH), "utf8")
  for (const lab of labs) expect(inSource(lab, source)).toBe(true)
})

test("the index lists every lab, newest first", () => {
  const ordered = newestFirst(labs)
  expect(ordered).toHaveLength(labs.length)
  for (let index = 1; index < ordered.length; index++) {
    expect(ordered[index - 1].added >= ordered[index].added).toBe(true)
  }
  const html = renderIndex(labs, origin)
  for (const lab of labs) expect(html).toContain(`href="/hushrelay/labs/${lab.id}"`)
  // The site leaves some labs out, so the index points to Settings › Labs for the rest.
  expect(html).toContain("For the full list on your device, open Settings › Labs.")
  expect(renderLab(yolo, { dev: true }, origin)).not.toContain("Every lab")
})

test("a card's line keeps the first sentence of a long one", () => {
  expect(cardLine("Send dictations automatically")).toBe("Send dictations automatically.")
  expect(cardLine(`${"a".repeat(140)}. More`)).toBe(`${"a".repeat(140)}.`)
})
