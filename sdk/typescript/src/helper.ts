import { accessSync, constants } from "node:fs"
import { createRequire } from "node:module"
import { dirname, resolve } from "node:path"
import { HushrelayError } from "./errors.js"
import type { CreateOptions } from "./types.js"

const require = createRequire(import.meta.url)

const platformPackage = (): string => {
  if (process.platform === "darwin" && process.arch === "arm64") {
    return "@hushrelay-ai/service-darwin-arm64"
  }
  throw new HushrelayError(
    "startup-failed",
    `HUSHRELAY does not include a helper for ${process.platform}-${process.arch}`,
  )
}

const packagedExecutable = (): string => {
  const packageName = platformPackage()
  let manifest: string
  try {
    manifest = require.resolve(`${packageName}/package.json`)
  } catch (cause) {
    throw new HushrelayError("startup-failed", `The included HUSHRELAY helper package ${packageName} is unavailable`, {
      cause,
    })
  }
  const executable = resolve(dirname(manifest), "bin", "hushrelay-service")
  try {
    accessSync(executable, constants.X_OK)
  } catch (cause) {
    throw new HushrelayError("startup-failed", `The included HUSHRELAY helper is not executable: ${executable}`, {
      cause,
    })
  }
  return executable
}

export const resolveCommand = (
  options: Pick<CreateOptions, "command">,
): readonly [executable: string, ...arguments: readonly string[]] =>
  options.command ?? [packagedExecutable(), "service", "--embedded"]
