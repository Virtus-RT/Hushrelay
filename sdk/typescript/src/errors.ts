export type HushrelayErrorCode =
  | "startup-failed"
  | "startup-timeout"
  | "invalid-handshake"
  | "incompatible-api"
  | "service-exited"
  | "cancelled"
  | "request-failed"
  | "invalid-response"
  | "model-prepare-failed"
  | "shutdown-failed"

export class HushrelayError extends Error {
  readonly code: HushrelayErrorCode
  readonly status: number | undefined
  readonly remoteCode: string | undefined
  override readonly cause: unknown

  constructor(
    code: HushrelayErrorCode,
    message: string,
    options?: {
      readonly cause?: unknown
      readonly status?: number
      readonly remoteCode?: string
    },
  ) {
    super(message)
    this.name = "HushrelayError"
    this.code = code
    this.status = options?.status
    this.remoteCode = options?.remoteCode
    this.cause = options?.cause
  }
}

export const isHushrelayError = (value: unknown): value is HushrelayError => value instanceof HushrelayError
