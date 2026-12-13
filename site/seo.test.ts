// The site's search and agent surface: the below-the-fold page a crawler reads
// without JavaScript, its structured data, the MCP page, the llms files, the
// sitemap, and the header that keeps dev.virtusrt.ai out of the index.
import { expect, test } from "bun:test"
import { existsSync, readFileSync } from "node:fs"
import worker from "./worker"
import { canonicalOriginForMode, originForMode, PRODUCTION_HOST } from "./src/base"
import { escape } from "./src/labs"
import { CONFIG_OPENCODE, MCP_PATH, renderMcp } from "./src/mcp"
import { render } from "./src/prerender"

const read = (path: string) => readFileSync(new URL(path, import.meta.url), "utf8")
const html = read("./index.html")
const rendered = render()

function textOf(markup: string): string {
  return markup
    .replace(/<[^>]+>/g, " ")
    .replace(/&#x27;/g, "'")
    .replace(/&quot;/g, '"')
    .replace(/&amp;/g, "&")
    .replace(/\s+/g, " ")
    .replace(/\s+([,.])/g, "$1")
    .trim()
}

const details = rendered.slice(rendered.indexOf('<section class="details"'), rendered.indexOf("<footer"))
const detailsText = textOf(details)
const footer = rendered.slice(rendered.indexOf("<footer"))
const words = (text: string) => text.split(" ").filter(Boolean).length

test("the landing page says what it is below the fold, in real headings", () => {
  for (const [id, heading] of [
    ["dictation", "Offline dictation"],
    ["meetings", "Meetings without bots"],
    ["annotate", "Annotate &amp; transforms"],
    ["cli", "CLI &amp; MCP"],
  ]) {
    expect(details).toContain(`<h2 id="${id}">${heading}</h2>`)
  }
  expect(details).toContain('<h2 class="stack__title" id="faq">Questions</h2>')
  expect(details.match(/<h2/g)).toHaveLength(5)
})

test("the below-the-fold copy names the product category and its facts", () => {
  for (const phrase of [
    "Open source",
    "MIT licensed",
    "Offline",
    "Private",
    "Free",
    "A local model types what you said",
    "Parakeet",
    "Whisper",
    "Apple Speech",
    "your mic and system audio",
    "No bot joins the call",
    "hushrelay.config.ts",
    "hushrelay transcribe",
    "hushrelay mcp",
  ]) {
    expect(detailsText).toContain(phrase)
  }
})

// The section is a spec sheet, not an essay: a wall of prose here fails.
test("the below-the-fold copy stays short enough to scan", () => {
  expect(words(detailsText)).toBeLessThanOrEqual(260)
  const paragraphs = [...details.matchAll(/<p>([\s\S]*?)<\/p>/g)].map((match) => textOf(match[1]))
  expect(paragraphs).toHaveLength(10)
  for (const paragraph of paragraphs) expect(words(paragraph)).toBeLessThanOrEqual(22)
})

test("the questions are closed <details> that need no script", () => {
  expect(details.match(/<details>/g)).toHaveLength(6)
  expect(details).not.toContain("<details open")
  expect(details.match(/<summary>/g)).toHaveLength(6)
})

test("the structured data is one graph with the app, site, video, and FAQ", () => {
  const block = html.match(/<script type="application\/ld\+json">([\s\S]*?)<\/script>/)?.[1]
  expect(block).toBeDefined()
  const graph = (JSON.parse(block as string) as { "@graph": Array<Record<string, unknown>> })["@graph"]
  const type = (node: Record<string, unknown>) => node["@type"]
  expect(graph.map(type)).toEqual(["SoftwareApplication", "Organization", "WebSite", "VideoObject", "FAQPage"])
  const app = graph[0]
  expect(app["isAccessibleForFree"]).toBe(true)
  expect(app["sameAs"]).toEqual(["https://github.com/Virtus-RT/Hushrelay"])
  expect(Array.isArray(app["featureList"])).toBe(true)
  // Google requires a video's upload date.
  expect(String(graph[3]["uploadDate"])).toMatch(/^\d{4}-\d{2}-\d{2}T/)
  const faq = graph[4] as { mainEntity: Array<{ name: string; acceptedAnswer: { text: string } }> }
  expect(faq.mainEntity).toHaveLength(6)
  for (const question of faq.mainEntity) {
    // The visible question and answer are the structured ones, word for word.
    expect(detailsText).toContain(`${question.name} ${question.acceptedAnswer.text}`)
  }
})

test("canonicals and the sitemap always name production, even in a dev build", () => {
  expect(PRODUCTION_HOST).toBe("virtusrt.ai")
  expect(originForMode("dev")).toBe("https://dev.virtusrt.ai/hushrelay")
  expect(canonicalOriginForMode("dev")).toBe("https://virtusrt.ai/hushrelay")
  expect(canonicalOriginForMode("production")).toBe("https://virtusrt.ai/hushrelay")
})

test("the landing page links the MCP page from the copy and every page from the footer", () => {
  expect(details.match(/href="\/hushrelay\/mcp"/g)?.length).toBeGreaterThanOrEqual(2)
  for (const href of ["/hushrelay/changelog", "/hushrelay/meetings/", "/hushrelay/mcp", "/hushrelay/iphone", "/hushrelay/android", "https://github.com/Virtus-RT/Hushrelay", "/hushrelay/llms.txt"]) {
    expect(footer).toContain(`href="${href}"`)
  }
})

test("the MCP page is prerendered, complete, and truthful about the tools", () => {
  const page = renderMcp("https://virtusrt.ai/hushrelay")
  expect(page).toContain("<title>Hushrelay MCP: meeting transcripts for your agent</title>")
  expect(page).toContain('<link rel="canonical" href="https://virtusrt.ai/hushrelay/mcp">')
  expect(page).toContain('<meta name="description" content="hushrelay mcp is Hushrelay')
  expect(page).toContain("Your meetings, readable by your agent.")
  for (const tool of ["list_meetings", "search_transcripts", "get_transcript", "get_meeting_notes", "get_chapters"]) {
    expect(page).toContain(tool)
  }
  for (const client of ["OpenCode", "Claude Code", "Claude Desktop", "Cursor"]) expect(page).toContain(client)
  expect(page).toContain("claude mcp add hushrelay -- hushrelay mcp")
  expect(page).toContain("mcpServers")
  expect(page).toContain("hushrelay-meeting://")
  // OpenCode's config nests servers under mcp.servers.
  expect(JSON.parse(CONFIG_OPENCODE)).toEqual({ mcp: { servers: { hushrelay: { type: "local", command: ["hushrelay", "mcp"] } } } })
  expect(page.includes(`<pre><code>${escape(CONFIG_OPENCODE)}</code></pre>`)).toBe(true)
  expect(page.includes("opencode mcp add hushrelay -- hushrelay mcp")).toBe(true)
  // Names the server does not have.
  expect(page).not.toContain("get_meeting<")
  expect(page).not.toContain("search_meetings")
  const ld = page.match(/<script type="application\/ld\+json">([\s\S]*?)<\/script>/)?.[1]
  expect((JSON.parse(ld as string) as { "@type": string })["@type"]).toBe("SoftwareApplication")
})

test("the MCP page says where hushrelay is on macOS, Windows, and Linux", () => {
  const page = renderMcp("https://virtusrt.ai/hushrelay")
  for (const path of ["/Applications/Hushrelay.app/Contents/MacOS/hushrelay", "%APPDATA%\\hushrelay\\bin\\hushrelay.com", "~/.local/bin/hushrelay", "/usr/bin/hushrelay", "%APPDATA%\\Claude\\", "~/Library/Application Support/Claude/", "%USERPROFILE%"]) {
    expect([path, page.includes(path)]).toEqual([path, true])
  }
  for (const os of ["macOS", "Windows", "Linux"]) expect([os, page.includes(`<span class="row__label">${os}</span>`)]).toEqual([os, true])
})

test("the MCP page works without scripts: CSS tabs, and copy buttons only a script reveals", () => {
  const page = renderMcp("https://virtusrt.ai/hushrelay")
  expect(page.match(/<input type="radio" name="client"/g)).toHaveLength(4)
  expect(page.match(/<input type="radio" name="client"[^>]* checked>/g)).toHaveLength(1)
  const buttons = page.match(/<button [^>]*>/g) ?? []
  expect(buttons).toHaveLength(7)
  for (const button of buttons) expect(button).toMatch(/ hidden>$/)
  expect(page.match(/<script>/g)).toHaveLength(1)
})

test("every agent file exists and points at every new page", () => {
  expect(existsSync(new URL("./public/llms.txt", import.meta.url))).toBe(true)
  expect(existsSync(new URL("./public/llms-full.txt", import.meta.url))).toBe(true)
  expect(existsSync(new URL("./public/skill.md", import.meta.url))).toBe(true)
  const index = read("./public/llms.txt")
  const full = read("./public/llms-full.txt")
  const skill = read("./public/skill.md")
  for (const page of ["https://virtusrt.ai/hushrelay/", "https://virtusrt.ai/hushrelay/meetings/", "https://virtusrt.ai/hushrelay/mcp", "https://virtusrt.ai/hushrelay/changelog", "https://virtusrt.ai/hushrelay/iphone", "https://virtusrt.ai/hushrelay/android", "https://virtusrt.ai/hushrelay/docs/transforms.md", "https://virtusrt.ai/hushrelay/docs/admin.md", "https://virtusrt.ai/hushrelay/llms-full.txt", "https://virtusrt.ai/hushrelay/skill.md"]) {
    expect(index).toContain(page)
  }
  // Meetings ships in the sidebar on every desktop OS, not Mac-only or in Labs.
  for (const file of [index, full, skill]) {
    expect(/macOS, (Windows|Linux), and (Linux|Windows)/.test(file.replace(/\s+/g, " "))).toBe(true)
    expect(/on the Mac today|Mac feature today|hushrelay labs on meetings/.test(file)).toBe(false)
  }
  expect(index).toContain("open-source")
  expect(index).toContain("offline")
  expect(full).toContain("hushrelay mcp")
  expect(skill).toStartWith("---\nname: hushrelay\n")
  expect(skill).toContain("list_meetings")
  expect(skill).toContain("claude mcp add")
})

test("the sitemap names the new routes", () => {
  const sitemap = read("./public/sitemap.xml")
  for (const path of ["/meetings/", "/mcp", "/docs/transforms", "/docs/admin", "/llms.txt", "/llms-full.txt", "/skill.md"]) {
    expect(sitemap).toContain(`<loc>__ORIGIN__${path}</loc>`)
  }
  expect(read("./scripts/build.ts")).toContain("scripts/mcp.ts")
})

const environment = {
  ASSETS: { fetch: () => Promise.resolve(new Response("Not found", { status: 404 })) },
  FILES: { get: () => Promise.resolve(null), head: () => Promise.resolve(null) },
  CANONICAL_HOST: "virtusrt.ai",
} as unknown as Parameters<typeof worker.fetch>[1]

test("dev.virtusrt.ai answers noindex on every response", async () => {
  const dev = { ...(environment as object), CANONICAL_HOST: "dev.virtusrt.ai" } as unknown as Parameters<typeof worker.fetch>[1]
  const page = await worker.fetch(new Request("https://dev.virtusrt.ai/hushrelay/"), dev)
  expect(page.headers.get("X-Robots-Tag")).toBe("noindex, nofollow")
  const redirect = await worker.fetch(new Request("https://dev.virtusrt.ai/hushrelay/meetings"), dev)
  expect(redirect.status).toBe(301)
  expect(redirect.headers.get("X-Robots-Tag")).toBe("noindex, nofollow")
  const production = await worker.fetch(new Request("https://virtusrt.ai/hushrelay/"), environment)
  expect(production.headers.get("X-Robots-Tag")).toBeNull()
})

test("markdown and text routes carry their charset", async () => {
  const markdown = await worker.fetch(new Request("https://virtusrt.ai/hushrelay/skill.md"), environment)
  expect(markdown.headers.get("Content-Type")).toBe("text/markdown; charset=utf-8")
  const text = await worker.fetch(new Request("https://virtusrt.ai/hushrelay/llms-full.txt"), environment)
  expect(text.headers.get("Content-Type")).toBe("text/plain; charset=utf-8")
  expect(MCP_PATH).toBe("/hushrelay/mcp")
})