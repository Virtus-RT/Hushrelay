// Kit's old Hushrelay hosts, all redirected to virtusrt.ai:
// - downloads.hex.kitlangton.dev and .com (the bucket Hushrelay 2.3.1 and earlier
//   read): every path, 302, to https://virtusrt.ai/hushrelay/files, where the site
//   Worker serves the frozen 2.3.1 history from hushrelay-production-files and the
//   appcast and installers from the site build.
// - hex.kitlangton.com and .dev (the old website): 301 to https://virtusrt.ai/hushrelay,
//   with the download and installer paths kept working.
const WEBSITE = {
  "/download": "/hushrelay/download/macos-arm64-dmg",
  "/install-linux.sh": "/hushrelay/files/install-linux.sh",
  "/install-windows.ps1": "/hushrelay/files/install-windows.ps1",
}

export default {
  fetch(request) {
    const { hostname, pathname, search } = new URL(request.url)
    if (hostname.startsWith("downloads.")) {
      return Response.redirect(`https://virtusrt.ai/hushrelay/files${pathname}${search}`, 302)
    }
    const path = WEBSITE[pathname.replace(/\/+$/, "")] ?? "/hushrelay/"
    return Response.redirect(`https://virtusrt.ai${path}`, 301)
  },
}
