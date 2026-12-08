# HUSHRELAY Service for Apple Silicon

> **Status:** Private, unpublished platform artifact for Apple silicon macOS.
> This checkout does not contain `bin/hushrelay-service`.

`@hushrelay-ai/service-darwin-arm64` is a placeholder for the planned native dependency
of `@kitlangton/hushrelay`. The public client does not declare this package as a
dependency. Its platform resolver recognizes this name, but consumers currently
must supply an explicit helper command to `create()`.

The TypeScript release workflow does not build or insert `bin/hushrelay-service`.
The separate service-app scripts package the full desktop executable as
`hushrelay-service`; they do not produce a transcription-only npm payload. The service protocol lives in
[`docs/specs/local-transcription-service.md`](../../docs/specs/local-transcription-service.md),
and remaining standalone helper packaging is tracked in [`ROADMAP.md`](../../ROADMAP.md).

The service-app packager requires an explicit `HUSHRELAY_TEAM_ID` and a
matching Developer ID Application signing identity, using the same validation
as the desktop app. `prepare-service-app.sh` also requires an explicit
`HUSHRELAY_NOTARY_PROFILE`. The scripts do not assume a signing team or notarization
profile. The embedded and packaged service smoke checks expect local API 2;
passing identity guards alone does not validate a signed helper artifact.
