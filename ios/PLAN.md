# Between for iPhone: build plan

Port of the web app + server in this repo to a fully native iPhone app. This file is the contract for
everyone working on the port. The TypeScript code (`server/`, `web/`, `shared/`) is the reference for
behavior and wording until it is deleted in WP10.

## Fixed decisions

- Swift 6 / SwiftUI, iPhone only, minimum iOS 26, iOS 26 design language (Liquid Glass, standard system
  components: `TabView` with `Tab`, `.buttonStyle(.glass)` / `.glassProminent`, `List`, `Form`, sheets).
- BYOK: the user's own Gemini API key, stored in the Keychain (shared access group, not synchronizable,
  `kSecAttrAccessibleAfterFirstUnlock`). The only network host is `generativelanguage.googleapis.com`,
  plus `api.elevenlabs.io` when the owner turns on ElevenLabs voices.
  No analytics, no crash reporters, no SDK that makes network calls.
- Optional ElevenLabs voices (`TranslateElevenLabs`): Settings > Voice picks Gemini (default) or
  ElevenLabs for the audio of replies and voice samples. Gemini stays the only provider for
  understanding and writing. The ElevenLabs key is a second Keychain item (service
  `Between.ElevenLabsAPIKey`, same access group); the choice, voice and model live in the
  `voicePreferences` table. With ElevenLabs on, the text of each reply the owner generates audio for
  (and the fixed voice-sample sentences) is sent to ElevenLabs with the owner's own key and is kept in
  their ElevenLabs history; nothing else is sent there. A missing ElevenLabs key or voice gives an
  audio error on the render; it never falls back to Gemini.
- One third-party dependency: GRDB 7 (local SQLite wrapper, no networking). Nothing else.
- All data local, in the App Group container. iCloud device backup only; no CloudKit.
- Share extension shows the result inside the share sheet. It never opens the app (no `openURL`
  responder-chain hack). "Done" closes it; the message is already in History.
- Feature parity with the web app: same screens, same pipeline behavior, same prompts, same wording.
  Prompts must match the TypeScript output byte for byte (parity fixtures, below).
- No data import from the server. No Shortcut ingest, no connectors, no HTTP layer, no auth.
- Never log request bodies, message content or the API key.

## Layout

```
ios/
  PLAN.md
  Config/Base.xcconfig        BUNDLE_PREFIX, MARKETING_VERSION, IPHONEOS_DEPLOYMENT_TARGET = 26.0
  Config/Local.xcconfig       gitignored; DEVELOPMENT_TEAM (Local.xcconfig.example is committed)
  Between.xcodeproj           checked in; folder-synchronized groups so adding files never edits it
  App/                        app target: @main, screens, Info.plist, entitlements, PrivacyInfo.xcprivacy
  ShareExtension/             share extension target
  TranslateKit/               local Swift package holding all logic
    Sources/TranslateCore       models, validation, languages, tones, voices, defaults, prompts, schemas,
                                provider protocols, progress/intent-patch/reply-default/format helpers
    Sources/TranslateGemini     Interactions API client
    Sources/TranslateElevenLabs optional ElevenLabs speech, voices, plan/credits, key check
    Sources/TranslateStore      GRDB database, repositories, MediaStore, KeychainStore, AppPaths
    Sources/TranslateMedia      AVFoundation replacements for ffmpeg, recorder
    Sources/TranslatePipeline   Pipeline, JobRunner, leases, recovery
    Sources/TranslateUI         SwiftUI views shared by app and extension
    Tests/<Module>Tests         Swift Testing; Tests/Fixtures/parity/ holds the golden files
  scripts/test.sh             runs the package tests
  scripts/export-parity-fixtures.ts   regenerates golden files from the TypeScript code
```

Ids: app `$(BUNDLE_PREFIX).between`, extension `$(BUNDLE_PREFIX).between.share`, App Group
`group.$(BUNDLE_PREFIX).between`, keychain group `$(AppIdentifierPrefix)$(BUNDLE_PREFIX).between.shared`,
background task ids `$(BUNDLE_PREFIX).between.pipeline.*`. Only WP0 edits `Package.swift` and the
`.pbxproj`; if a later package needs a change there, report it instead of editing.

## Parity fixtures

`scripts/export-parity-fixtures.ts` runs against the existing TypeScript and writes
`Tests/Fixtures/parity/`: the four model JSON schemas; golden system and prompt strings for a matrix of
direction x owner gender x register x tone x contact (none / with origin / without) x audio or text,
plus back-translation and drift prompts; `prepareSpeechText` input/output pairs; `ttsStyleFor` for every
tone and register; `stagesFor` cases. Swift tests compare byte for byte. The schemas ship as JSON
resources frozen from this output. Prompts embed JSON, so Core needs an ordered JSON writer that matches
`JSON.stringify` exactly (key order, separators, escaping) and string slicing on UTF-16 units.

## Persistence

GRDB `DatabasePool` (WAL) at `<group>/Library/Application Support/Between/app.db`, used by both
processes: busy timeout 5 s, short transactions, `observesSuspensionNotifications = true` with the
suspend notification posted on app background and on extension resign-active (avoids the 0xdead10cc
kill). After every commit post a Darwin notification so the other process refetches. Tables follow
`server/src/db/schema.ts` minus `connector_id`, plus message columns `pendingInputPath`,
`pendingRenderJSON` (replaces `autoRenderJson`), `leaseOwner`, `leaseUntil`, `resumeCount`. Settings live
in the database, not `UserDefaults`. History pages by a `(createdAt, id)` cursor.

Files under the same folder: `Media/source` and `Media/audio` (backed up); `Media/cards`, `Inbox`, `Tmp`
and the voice-sample cache (excluded from backup; cards are rebuilt from the audio when missing). File
protection `completeUntilFirstUserAuthentication`. Retention sweep on app activation (at most hourly)
and when the setting changes: purge media files older than `retentionDays` (0 keeps everything), keep
text, always clear `Inbox`/`Tmp` entries older than 6 hours.

## Media

Streaming only; memory stays flat (target under 40 MB so the extension is safe).
- Probe: `AVURLAsset` track loading decides audio / video / neither. Error wording as on the server.
- Extract: `AVAssetReader` (mono 24 kHz Float32) into `AVAssetWriter` (.m4a AAC, 48 kbps,
  `shouldOptimizeForNetworkUse`). Peak measured in the same pass with `vDSP_maxmgv`; below -70 dBFS
  fails with the server's silent-track message. The original is deleted afterwards.
- Size guard before any network call: estimated base64 size against 19.5 MB, server wording.
- Speech output: accept WAV or raw `audio/L16;rate=...` PCM; encode to AAC 64 kbps mono .m4a.
- Audio card: one 720x720 pixel buffer drawn with CoreGraphics (background #1E1B2E, box #2A2540 at
  x 40, y 210, 640x300, centered 600x220 sqrt-scaled waveform #F4A261), H.264 Main at 30 fps and at least 3 s long (Instagram rejects slower or shorter video), keyframe
  interval 30, AAC passed through, duration rounded up to a whole frame.
- Ogg/Opus (WhatsApp voice notes): try AVFoundation; if it cannot read the file on iOS, send the
  original bytes to Gemini as `audio/ogg`, skip the silence check and show "Playback isn't available
  for this format." WebM gets "This audio format isn't supported. Share it as m4a, mp3 or a video."
- Recorder: `AVAudioRecorder`, AAC mono 24 kHz 48 kbps, 10-minute cap.

## Networking

`GeminiClient`: `POST /v1beta/interactions`, header `x-goog-api-key`, `store: false`, ephemeral
`URLSession`, same wire format as `server/src/providers/gemini.ts`. The JSON body is streamed to a temp
file (base64 in chunks) and sent with `upload(for:fromFile:)` so a 20 MB body is never in memory.
Timeouts 240 s reasoning, 180 s speech. Retries after 1.5 s and 4 s on network errors, timeouts, 429,
5xx and `status: "failed"`; honour `Retry-After` up to 12 s. `generateValidated` keeps the single retry
that appends "Your previous answer was rejected: ...". Model ids default to the server's
(`gemini-4-hydrogen`, `gemini-4-neon`, `gemini-3.8-flash-tts`) and can be overridden in
Settings > Advanced > Models. The key is read from the Keychain per request.

## Jobs, suspension, recovery

Statuses as now: `queued`, `extractingAudio`, `understanding`, `ready`, `failed`. One `JobRunner.run`
per message does, in order: ingest if `pendingInputPath` is set; understand if there is no intent;
render if `pendingRenderJSON` is set. Manual renders also go through `pendingRenderJSON`. A render row
is inserted atomically and then the pending request is cleared. Every stage is checkpointed and safe to
run again. Concurrency 3, one job per message.

Cross-process lease: `leaseOwner` (`app` or `ext:<uuid>`), `leaseUntil` now + 30 s, renewed every 10 s;
a process only claims a message whose lease has expired.

Suspension: no background `URLSession`. In the app every user-started job submits a
`BGContinuedProcessingTaskRequest` (falls back to `beginBackgroundTask`). On app launch and activation,
in-flight messages with an expired lease are re-enqueued automatically while `resumeCount < 2`,
otherwise failed with "Interrupted before it finished. Tap Try again."

UI observes the database (GRDB `ValueObservation` plus the Darwin ping); no polling.

## Share extension

Accepts at most one item: `public.audio`, `public.movie` or plain text. Copies the attachment into
`Inbox/` at once with `loadFileRepresentation`. Compact controls: Understand / Reply, person (defaults
to the last one used), and for replies tone, formality and "Generate audio". Runs the pipeline in the
extension and shows the stage list, then the intent card or render card with Copy and Share. If the
sheet is dismissed mid-job the lease expires and the app resumes it later. Failure wording:
- No key: "Add your Gemini API key in the Between app first."
- Offline: "No internet connection. The message is saved; it will finish when you open Between."
- Too large / unsupported / silent: the media messages above, before any network call.

## Onboarding and key

1. Welcome with explicit consent: "Messages, voice notes and the audio of videos you add are sent to
   Google's Gemini API using your own key. If you turn on ElevenLabs voices, the text of each reply you
   generate audio for is also sent to ElevenLabs using your own ElevenLabs key, and ElevenLabs keeps it
   in your account's history. Nothing else is sent to ElevenLabs, and nothing else leaves this iPhone."
2. Key: `SecureField` with Paste and a link to aistudio.google.com/apikey. Validate with
   `GET /v1beta/models/{reasoningModel}`: invalid key "Google didn't accept that key. Check that you
   copied all of it."; 403 "This key can't use the Gemini API. Enable the Generative Language API for
   its Google Cloud project."; 404 "This key can't use the model the app needs (...)."; 429 saves with
   "The key works but is over its rate limit right now."; offline "Couldn't reach Google. Check your
   connection." with "Save without checking".
3. You: your language, their language, your gender (server defaults).
Settings shows "Key ending in ....abcd" with Test, Replace and Remove. A rejected key at runtime reads
"Your Gemini API key was rejected. Update it in Settings."

## Work packages

Each package owns disjoint paths. Do not commit; do not touch paths you do not own.

| WP | Owns | Needs | Done when |
|---|---|---|---|
| 0 Scaffold | `ios/` skeleton, xcconfig, entitlements, empty modules, GRDB dependency, scripts, parity fixtures | - | app + extension build for the simulator; `scripts/test.sh` passes; fixtures generated |
| 1 Core | `Sources/TranslateCore`, its tests | 0 | ports of the unit tests pass; golden prompts, schemas, speech text match byte for byte |
| 2 Gemini | `Sources/TranslateGemini`, its tests | 0 | `URLProtocol` stub tests pass (retries, size guard, error mapping, audio output) |
| 3 Store | `Sources/TranslateStore`, its tests | 1 | migrations, repositories, media store, retention, keychain, two-pool lease race pass |
| 4 Media | `Sources/TranslateMedia`, its tests | 0 | extract, peak, encode, card tests pass against the fixtures |
| 5 Pipeline | `Sources/TranslatePipeline`, its tests | 1-4 | ported pipeline cases from `server/test/http.test.ts` pass with fake providers, plus resume and cancel |
| 6a Shared UI | `Sources/TranslateUI` | 1 | every card and state has a preview, light and dark, large Dynamic Type |
| 6b App | `ios/App` | 5, 6a | all screens work end to end in the simulator |
| 7 Share extension | `ios/ShareExtension` | 5, 6a | audio, video and text shared from Files/Photos give an inline result and land in History |
| 8 Background | `ios/App/Background` | 6b | continued-processing task, recovery on relaunch |
| 9 Release | icons, privacy manifests, policy page, store metadata | 6b, 7 | archive validates |
| 10 Removal | repo root | owner sign-off on parity | `web/`, `server/`, `shared/` and the pnpm/TS root files deleted; README updated; fixtures stay |

## Open items for the owner

- Bundle prefix and Apple team id (needed to run on a phone; not for simulator builds).
- Retention hint: the web UI says messages are deleted, the server only deletes media. The port keeps
  the server's behavior and words the hint "Audio and video older than this are deleted; text stays."
- Real-device checks that cannot be done in the simulator: share-in from WhatsApp/LINE, extension
  memory on a long video, backgrounding mid-request, posting the video card into chat apps, Ogg read.
