# Meetings on Android: research findings

Research for the phone meeting feature (record, transcribe, clean, summarize on the device, keep the raw transcript).
Nothing here is built. It feeds the `.hushrelaymeeting` format ([`docs/specs/hushrelay-meeting.md`](../../docs/specs/hushrelay-meeting.md))
and the Android recorder.

**How to read it.** Pages were read on 2026-12-12 (Google's own pages show "last updated" dates between 2026-10 and 2026-12).
Google changes these pages often and the APIs are beta, so re-check the **version and device list** before building.
Each claim has a source. **Unverified** marks what I could not confirm from an official page; **Inference** marks my own reasoning.

## The finding that shapes the design

> "GenAI API inference is permitted only when the app is the top foreground application. Using the API when the app is
> not in the foreground, including using a foreground service, will result in an `ErrorCode.BACKGROUND_USE_BLOCKED` response."
> ([ML Kit GenAI overview, Background usage](https://developers.google.com/ml-kit/genai#background-usage))

A foreground-service recorder **cannot** call Gemini Nano while the screen is off or another app is on top. The call fails with a
`GenAiException` (`BACKGROUND_USE_BLOCKED`, code 30), documented in the
[`GenAiException.ErrorCode` reference](https://developers.google.com/android/reference/com/google/mlkit/genai/common/GenAiException.ErrorCode).
`checkStatus()` still works from the background; only inference is blocked
([googlesamples/mlkit#1069](https://github.com/googlesamples/mlkit/issues/1069), a user report on Pixel 10 Pro XL, Android 17,
`genai-prompt:1.0.0-beta4`: not an official statement). So the Android flow is:

1. Record in a foreground service; transcribe chunks while recording with Whisper/Parakeet (native code, no AICore).
2. Clean fillers with `SpokenCleanup` (deterministic, no AICore).
3. **Summarize only while the app is the top foreground app**: when the person stops the recording in the app, or opens the
   meeting later. Until then the meeting shows "Summary waits until you open Hushrelay". Never retry in a loop in the background.

## On-device summarization: AICore, Gemini Nano, ML Kit GenAI

What it is: ML Kit's GenAI APIs use Gemini Nano through **AICore**, an Android system service that manages the on-device model
and "keeps user data private" ([overview](https://developers.google.com/ml-kit/genai)). Apps on a device share one
Gemini Nano download, so the model isn't in the app's size budget. AICore has no direct internet access; model downloads go through
the Private Compute Services APK ([AI Edge SDK page](https://developer.android.com/ai/gemini-nano/ai-edge-sdk)). The older
**Google AI Edge SDK is deprecated**; Google recommends the ML Kit Prompt API instead (same page).

### API surface (Kotlin/Java, Maven `com.google.mlkit`)

| API | Artifact and version read | What it does | Stage |
| --- | --- | --- | --- |
| Prompt API (direct model access, `GenerativeModel`) | `com.google.mlkit:genai-prompt:1.0.0` on the [get started](https://developers.google.com/ml-kit/genai/prompt/android/get-started) page (updated 2026-12-08). Earlier pages and a third-party article show `1.0.0-alpha1` and `1.0.0-beta4`: **the stage is inconsistent across Google's pages**, so pin and test | text or image+text prompts, client-managed multi-turn (`List<Content>`), typed structured output, `countTokens()`, `getTokenLimit()`, streaming; `Generation.getClient()` | the Prompt page says beta; the artifact says 1.0.0 |
| Summarization | `com.google.mlkit:genai-summarization:1.0.0-beta1` ([page](https://developers.google.com/ml-kit/genai/summarization/android)) | `ARTICLE` or `CONVERSATION` input, output of **one, two or three bullets** | beta, "not subject to any SLA or deprecation policy" |
| Proofreading, Rewriting, Image description | beta | not needed | |
| Agents (`AgentRunner`), Embeddings, Speech recognition | newer, preview or beta | not needed for v1 | |

Both check status the same way: `UNAVAILABLE`, `DOWNLOADABLE`, `DOWNLOADING`, `AVAILABLE`; call the download when `DOWNLOADABLE`; the first
request also triggers it. Minimum SDK **26** (both pages), Kotlin 2.0+ for Prompt API. Hushrelay's `minSdk` is 31 and
its Kotlin is 2.1.20 (`android/build.gradle.kts`), so both fit.

**Which one for meetings.** The Summarization API gives at most three bullets and no decisions or owners. The format needs a summary, decisions, and next steps with an
optional owner, so a meeting needs the **Prompt API** with a typed or schema-constrained answer (the page says "typed structured output"; the exact
schema API wasn't read, **unverified**). Use Summarization only as a fallback for a bullet-only summary.

### Context limits

- Prompt API: "Combined input (`countTokens()`) and output (`maxOutputTokens`) tokens must fit within the model's context window
  (query the active device limit with `getTokenLimit()`, typically 4,000 tokens or approximately 3,000 English words)"
  ([get started](https://developers.google.com/ml-kit/genai/prompt/android/get-started)).
- Summarization: "Input must be under 4000 tokens (or approximately 3000 English words)"; `setLongInputAutoTruncationEnabled` truncates; an
  `ARTICLE` input must be over 400 characters ([page](https://developers.google.com/ml-kit/genai/summarization/android)).
- Output: the Prompt page of 2026-12-08 says to avoid use cases that need "long output (more than 4K tokens)"; an older copy and Firebase's
  hybrid page say "more than 256 tokens" ([Firebase AI Logic](https://firebase.google.com/docs/ai-logic/hybrid/android/get-started)). **Conflict:** assume
  a few hundred tokens of output per call.
- **Inference for Hushrelay:** 4,000 tokens is about 3,000 words, a 20-minute talk. A 1-hour meeting (about 9,000 words) needs
  at least four chunks plus a combining pass, the same map-reduce the Mac does over Apple's small context (`src/apple_intelligence.rs`).
  The chunk pass must also run foreground (see above) and may hit the quota.
- Languages: the Prompt API "validated" **English and Korean** only; more are "in the process" of validation. Summarization supports **English, Japanese,
  Korean**. The speech stack covers more languages (Spanish, German, Norwegian) than the summarizer does, so a Spanish
  meeting on Android may have **no summary** (`summarizer.engine` `none`). A summary in another language is untested quality, not blocked.
- Quota: "AICore enforces an inference quota per app" (`ErrorCode.BUSY`: back off; `PER_APP_BATTERY_USE_QUOTA_EXCEEDED`: a daily-style quota, "Don't retry in a loop").
  The numbers aren't published (same overview; "Google doesn't publish the quota numbers" is a third-party claim, **unverified** from Google).
- Different Gemini Nano versions "may return different output from the same prompt" (`getBaseModelName()` returns the version): write the version
  into the file's `summarizer.model` only if a privacy review allows (see the spec's open question).

### Which devices (as listed on 2026-12-12)

Source: [ML Kit GenAI overview, Device support](https://developers.google.com/ml-kit/genai#device-support). The list changes; "Model availability and version
may vary depending on the device's RAM configuration, OS version, and AICore update status."

- **Prompt API and agents** by Gemini Nano version:
  - **Nano 4:** Pixel 10, Pixel 11 (all variants); Samsung Galaxy S25, S26 (all variants), Z Flip7 and Flip8, Z Fold7 and Fold8, Z TriFold, Tab S12;
    OnePlus 13, 13s, 15, 15R; OPPO Find N5, N6, X8 to X10; Honor Magic 7, 8 Pro, V5, V6; Motorola Edge 70 Pro and Razr models; vivo X200 to X500 and X Fold; iQOO 13 and 15; others.
  - **Nano 3:** Pixel 9 series; OPPO Reno 14 to 16 Pro; realme GT 7T; and "Googlebooks".
  - **Nano 2:** POCO F7 Ultra, F8 Pro and Ultra, X7 Pro, X8 Pro; realme GT 7; Redmi Turbo 5; vivo T4 Ultra, X200 FE; Xiaomi 15, 15T, 15 Ultra, 17, 17T, 17 Ultra.
  - (An earlier copy of the page, 2026-10-29, listed the versions as `nano-v2/v3/v4` with different devices in each: **the grouping moves between page revisions.** Don't hard-code a list; call `checkStatus()`.)
- **Summarization, Proofreading, Rewriting, Image description:** the same family of devices, listed separately, "with plans to expand support".
  A phone can have the Prompt API and not Summarization, or the reverse: check the status of **the API you will use**.
- Not a Pixel 8 or older, not most mid-range phones: this is a flagship-class feature. **Inference:** most Android phones will have no
  on-device summary, which is why the file has `summarizer.engine` `none` and the transcript alone is always valid.
- Hard requirements on the device: "This API is not supported on devices with an **unlocked bootloader**." AICore must be installed and recent
  (`AICORE_INCOMPATIBLE`), and just after setup or a reset AICore may need "a few minutes to a few hours" to fetch its configuration (`606-FEATURE_NOT_FOUND`).
- Size of the Gemini Nano download and the minimum free storage: **unverified** (not stated on the pages I read).
- Regional availability: the Prompt API page carries the line "This resource may not be available in your region." beside a video link. Whether the *API* is region-limited is **unverified**.

### Licence and terms

- [ML Kit GenAI API Additional Terms of Service](https://developers.google.com/ml-kit/genai-terms) apply on top of the Google APIs Terms of Service. What matters here:
  - You may use API clients in production, but "Google may enforce rate limits"; **Preview or Experimental** services may not be used in production.
  - "You may not use the Services to develop models or products that compete with the Services (e.g., Gemini Nano or the ML Kit GenAI API)", and may not reverse engineer, extract or replicate any component, "including ... parameter weights".
  - Use only for the features the documentation describes; follow the [Prohibited Use Policy](https://policies.google.com/terms/generative-ai/use-policy); no medical use; users must be 18 or older, and the app must not be directed at under-18s.
  - "You are responsible for informing users of your API Clients, including your app, about Google's processing of metrics data" ([ML Kit privacy](https://developers.google.com/ml-kit/terms)): this needs a line in Hushrelay's privacy page and the Play Data safety form.
  - Google claims no ownership of generated content; the app is "responsible for ... the safety of their API client".
- The model weights are **not** redistributable and are not an open licence: Hushrelay does not bundle Gemini Nano, and never copies it. It is used only through AICore.
- **Unverified:** the licence text of the ML Kit client artifacts themselves (the AAR), the Play Data safety wording for ML Kit metrics, and whether an app that targets under-18s can ship the feature.
- Product fit: on-device, no per-call cost, no network for inference. The model download uses the network once. This matches the product rule of no cloud speech and no remote LLM fallback; it does **not** mean Hushrelay needs `INTERNET` for it (the app already holds it for the speech model).

### Comparison with the Mac and with the plan

| | Mac (`src/apple_intelligence.*`) | Android (AICore) |
| --- | --- | --- |
| Model | Apple FoundationModels, on the computer, through a Swift bridge | Gemini Nano, in a system service, through ML Kit |
| Context | small; map-reduce over chunks, `exceededContextWindowSize` handled | about 4,000 tokens, `getTokenLimit()`; same map-reduce |
| Availability | Apple Intelligence on and the model ready (`Availability::{Available, DeviceNotEligible, AppleIntelligenceNotEnabled, ModelNotReady, ...}`) | `FeatureStatus.{AVAILABLE, DOWNLOADABLE, DOWNLOADING, UNAVAILABLE}`, flagship devices, locked bootloader |
| When it may run | any time, including after the meeting in the background | **foreground only** |
| Fallback | OpenCode, if the person has it | none: transcript only (no cloud) |
| Output | title and two-sentence summary today; the Mac dropped decisions and action items | summary, decisions, next steps (Prompt API) |

## Foreground-service microphone recorder

Sources: [Foreground service types](https://developer.android.com/develop/background-work/services/fgs/service-types),
[Restrictions on starting from the background](https://developer.android.com/develop/background-work/services/fgs/restrictions-bg-start),
[Foreground service types are required (Android 14)](https://developer.android.com/about/versions/14/changes/fgs-types-required),
[Android 15 behavior changes](https://developer.android.com/about/versions/15/behavior-changes-15),
[Launch a foreground service](https://developer.android.com/develop/background-work/services/fgs/launch).

### Manifest and permissions

```xml
<uses-permission android:name="android.permission.RECORD_AUDIO" />                 <!-- already declared -->
<uses-permission android:name="android.permission.FOREGROUND_SERVICE" />
<uses-permission android:name="android.permission.FOREGROUND_SERVICE_MICROPHONE" />
<uses-permission android:name="android.permission.POST_NOTIFICATIONS" />            <!-- runtime, Android 13+: unverified here -->
<service android:name=".meeting.MeetingRecorderService" android:exported="false"
         android:foregroundServiceType="microphone" />
```

- From Android 14 (API 34) a foreground service must declare its type, and the type's permission: "If you call `startForeground()` without
  declaring the appropriate foreground service type permission, the system throws a `SecurityException`". The type permissions are normal
  permissions granted at install; users cannot revoke them.
- The `microphone` type needs `FOREGROUND_SERVICE_MICROPHONE` and the **`RECORD_AUDIO` runtime permission already granted** before `startForeground()`: "Permissions must be requested and granted _before_ the app attempts to call `startForeground()`".
  If it isn't, the system throws a `SecurityException` and may remove the service from the foreground, "might cause your app to crash".
  Hushrelay already asks for `RECORD_AUDIO` for dictation; the meeting screen must re-check at Record.
- Pass the type at runtime: `ServiceCompat.startForeground(service, id, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)` (androidx-core 1.12+).
- The notification must use priority `PRIORITY_LOW` or higher, otherwise the system adds its own message to the drawer.
- Play policy (apps targeting Android 14+): declare the foreground service type and its use in Play Console (**Policy > App content**), with a description
  and a **demo video** of the user starting the recording; the use must be user-initiated or user-perceptible, stoppable by the user, and "run only for as long as necessary"
  ([Device and Network Abuse](https://support.google.com/googleplay/android-developer/answer/13315670)). Play's own table for `microphone`: "Capture audio input, for example, voice commands ... voice recording" with the demo showing the user starting the recording
  ([FGS requirements](https://support.google.com/googleplay/android-developer/answer/13392821)).

### Starting it: the background-start rules

- Apps targeting Android 12+ "can't start foreground services while the app is running in the background" (`ForegroundServiceStartNotAllowedException`), except listed cases.
- Stricter for the microphone: it is a **while-in-use** permission. "If your foreground service needs a while-in-use permission, you must call
  `Context.startForegroundService()` or `Context.bindService()` while your app has a visible activity", unless an exemption applies. From the background Android 14+
  throws as soon as you create the service.
- **Exemptions that still give microphone access** (list in the page): a system component starts it; an app widget interaction; a **notification interaction**; a `PendingIntent` from a different visible app; device-owner DPC; a `VoiceInteractionService`; the privileged START_ACTIVITIES_FROM_BACKGROUND.
- So for Hushrelay: **Record is only ever pressed in the app, a widget or a notification action** (or a Quick Settings tile: **unverified** whether a TileService start counts, test before promising it). Never start it from a scheduled job, a calendar trigger, or on boot.
- `BOOT_COMPLETED` receivers can't launch a `microphone` service ("this restriction has been in place for `microphone` since Android 14").
- Android 15 (target 35): the `SYSTEM_ALERT_WINDOW` exemption now needs a visible overlay window; irrelevant (Hushrelay uses neither).
- Android 15 also adds timeouts for `dataSync` and `mediaProcessing` (6 hours in 24); **no timeout for `microphone` is documented** (**Inference**: none applies; don't use `dataSync` or `shortService` (about 3 minutes) for recording).
- Android 17: new "background audio hardening" restricts audio **playback, audio focus and volume** from the background; it names no recording restriction ([page](https://developer.android.com/about/versions/17/changes/bg-audio)). Hushrelay's dictation requests audio focus (`MicCapture.kt` builds an `AudioFocusRequest`); the meeting recorder must do so only while a visible activity or WIU foreground service exists.
- **Not researched:** Android 16 foreground-service changes specifically (a search found nothing microphone-specific), Samsung/Xiaomi battery managers that kill services (known to differ by OEM; not an official source).

### Running and stopping

- Android 13+ shows the **Task Manager**: the person can stop an app with a foreground service, and "your **entire app stops**, not just the running foreground service"; the notification goes ([Handle user stopping](https://developer.android.com/develop/background-work/services/fgs/handle-user-stopping)). So the recorder must **write chunks to disk as it goes** and recover on next launch, as the Mac does with `final.pending`, and say so honestly if the process was killed.
- Microphone sharing: **unverified** from an official page I read: when a call or another app takes the microphone, Android may silence the recorder. Treat zero-valued audio as a signal (the desktop has `digital_silence`), warn the person, and tell them the phone records the microphone only, never the other side of a call.
- Notification: one ongoing notification with the elapsed time and a **Stop** action (a `PendingIntent` to the service). Stopping must also be possible from the app. The notification is the user-visible disclosure the Play policy wants.

### Storage

- App-specific storage needs **no storage permission** and is removed on uninstall ([Access from internal storage](https://developer.android.com/training/data-storage/app-specific)). The app already sets `allowBackup=false` and declares `data_extraction_rules`, so a meeting isn't cloud-backed-up by default.
- Audio: 16 kHz mono 16-bit PCM is about 32,000 bytes per second (the figure the ML Kit speech page uses for that format), so **115 MB an hour**. Rule from the plan: audio is **not kept by default**. Write each chunk to `cacheDir`, transcribe, **delete it once its text is stored**; the text (raw and cleaned) goes to `filesDir/meetings/<id>/`, rewritten atomically. If a chunk fails to transcribe, keep it until the next launch retries, then delete it.
- Free space: query before Record (`StorageManager.allocateBytes` is the documented check) and stop with a clear message rather than lose text.
- Exports go through a `FileProvider` (as the words file does in `AndroidManifest.xml`), granted per share, never a persistable URI.

## Compared with Hushrelay's existing Android speech stack

From [`android/README.md`](../README.md), `AndroidManifest.xml` and `speech/`:

| | Today (dictation) | What meetings need |
| --- | --- | --- |
| Capture | `AudioRecord` in `MicCapture.kt`, 16 kHz mono, in the keyboard/app process; a recording stops at **1 minute** (`ShortArray(rate * 60)`) | a foreground service with `foregroundServiceType="microphone"`; hours; chunked to disk |
| Engines | Whisper small Q5_1 (190 MB, downloaded) by default, tiny Q5_1 bundled; optional Parakeet TDT-CTC 110M (135 MB, English); native `libhushrelayspeech.so` and `libhushrelayenglish.so`; `arm64-v8a` only; 344 MiB peak native RSS on short clips | the same engines on 30 to 60 s chunks; confirm memory and heat over a long meeting (**not measured**) |
| Cleanup | `SpokenCleanup.kt`, **off by default** for dictation (deterministic: hesitations and self-corrections; Spanish, German, Norwegian and English) | on for meetings, with the cleaned text saved **beside** the raw, never instead |
| Summaries | none | Prompt API (Gemini Nano) where AICore allows, foreground only |
| Services | none (the keyboard is an `InputMethodService`) | one new `Service`, new permissions, a Play Console declaration |
| Permissions | `RECORD_AUDIO`, `INTERNET`, `ACCESS_NETWORK_STATE`, `VIBRATE`, `MODIFY_AUDIO_SETTINGS` | adds `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_MICROPHONE`, `POST_NOTIFICATIONS` |
| SDK | `minSdk 31`, `targetSdk 36`, `compileSdk 36` | Prompt API needs 26; everything above fits |

**One alternative worth noting:** ML Kit also has a GenAI **Speech Recognition** API (beta; "Advanced" mode on Pixel 10/11 and listed chipsets, "Basic" on API 31+;
[page](https://developers.google.com/ml-kit/genai/speech-recognition/android)). It would run in AICore, so by the rule above it is **probably foreground-only too (unverified)**, and it would add a second
speech stack with different languages. The existing Whisper/Parakeet engines already run in native code with no such limit, so I recommend **keeping them**.

## Open questions

1. Is writing the Gemini Nano version (`getBaseModelName()`) into `summarizer.model` acceptable, or should Android always write only the engine? (Privacy: it names a model version, not a person.)
2. Does a Quick Settings tile or a home-screen widget count as an exempt start for a microphone foreground service on every supported Android version? Needs a device test on Android 14, 15, 16 and 17.
3. Which Android API is the minimum for meetings: summaries need AICore devices, while transcription runs on `minSdk 31`. Is "transcript only" acceptable on every other phone? (The plan says yes.)
4. Does the Prompt API's typed output reliably return decisions and next steps with owners at Nano 2 and 3 quality? Needs an on-device evaluation, and the languages other than English and Korean are not validated by Google.
5. Long-meeting memory and heat with Whisper small on a mid-range arm64 phone: needs a one-hour test.
6. Android 16's foreground-service changes were not read; check them before the first Play submission.
