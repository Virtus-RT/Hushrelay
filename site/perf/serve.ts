// Serves the built site (Cloudflare Build Output) at the root as worker.ts does for its assets, for strobe and other
// local measurement: `bun perf/serve.ts <port>` after `bun run build`. Downloads, files and dev notes are not served.
import { join, normalize } from "node:path"

const port = Number(process.argv[2] ?? 4801)
const root = join(import.meta.dir, "../.cloudflare/output/v0/workers/default/assets")

Bun.serve({
  port,
  hostname: "127.0.0.1",
  async fetch(request) {
    const url = new URL(request.url)
    let path = normalize(decodeURIComponent(url.pathname.slice(1)))
    if (path.endsWith("/") || path.endsWith("\\")) path += "index.html"
    const file = Bun.file(join(root, path))
    if (!(await file.exists())) return new Response("Not found", { status: 404 })
    const headers = new Headers({ "Content-Type": file.type })
    if (url.pathname.startsWith("/assets/")) headers.set("Cache-Control", "public, max-age=31536000, immutable")
    return new Response(file, { headers })
  },
})
console.log(`http://127.0.0.1:${port}/`)
