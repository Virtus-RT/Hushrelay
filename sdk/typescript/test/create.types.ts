import type { Effect, Scope } from "effect"
import * as Hushrelay from "../src/index.js"
import * as EffectHushrelay from "../src/effect.js"

// Compile-only consumer checks: never start a helper from a type assertion.
export function createTypes(
  low: Hushrelay.CreateOptions,
  ready: Hushrelay.TranscriberOptions,
  ambiguous: Omit<Hushrelay.CreateOptions, "model"> & { model?: Hushrelay.ModelId },
) {
  const host: Promise<Hushrelay.HushrelayHost> = Hushrelay.create(low)
  const transcriber: Promise<Hushrelay.Transcriber> = Hushrelay.create(ready)
  const effectHost: Effect.Effect<EffectHushrelay.Host, EffectHushrelay.HushrelayError, Scope.Scope> = EffectHushrelay.create(low)
  const effectTranscriber: Effect.Effect<EffectHushrelay.Transcriber, EffectHushrelay.HushrelayError, Scope.Scope> = EffectHushrelay.create(ready)
  const invalid = { model: "fictional-model" }

  // @ts-expect-error A model-bound transcriber cannot masquerade as a low-level host.
  const widened: Hushrelay.CreateOptions = ready
  // @ts-expect-error Optional models cannot determine which resource is returned.
  Hushrelay.create(ambiguous)
  // @ts-expect-error Optional models cannot determine which resource is returned.
  EffectHushrelay.create(ambiguous)
  // @ts-expect-error Invalid model variables must not fall back to the low-level overload.
  Hushrelay.create(invalid)
  // @ts-expect-error Invalid model variables must not fall back to the low-level overload.
  EffectHushrelay.create(invalid)
  // @ts-expect-error The existing service layer deliberately provides only the low-level client.
  EffectHushrelay.layer(ready)

  return { host, transcriber, effectHost, effectTranscriber, widened }
}
