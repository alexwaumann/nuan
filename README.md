<img src="assets/icon.svg" width="64" height="64" alt="">

# Nuan

Nuan is an iPhone app for talking with someone in another language without losing what each of you
actually means. It currently supports English and Thai, in either direction.

- **Understand.** Paste a message, record or attach a voice note, or attach a video (a screen
  recording of a voice message works too). Nuan transcribes it and tells you what the person means:
  the gist, what they are doing (asking, teasing, apologizing...), their emotion and formality, what
  is implied, cultural notes, a word-by-word breakdown with romanization, and other possible
  readings when something is ambiguous.
- **Reply.** Say what you want to say in your own language, by typing or recording. Nuan works out
  what you mean, then writes it in their language with the tone (warm, playful, sincere...) and
  formality you pick, with the right gendered particles and pronouns for Thai. Each reply comes with
  a back-translation made without seeing your original, notes on anything that drifted from what
  you meant, and romanization when it is in Thai. Nuan can also voice the reply and give you an
  audio file plus a short video card for apps that only accept video.
- **People.** Save the people you talk with (relationship, relative age, where they are from,
  notes) so wording and formality fit each of them. Recent messages with a person are used as
  context.
- **Share extension.** Share a voice note, video or text to Nuan from another app (one item at a
  time) and the result appears right in the share sheet. The message is also saved to the app's
  History.

## Bring your own key

Nuan has no backend and no account. You use your own keys:

- A **Gemini API key** from [Google AI Studio](https://aistudio.google.com/apikey), required. Gemini
  does all of the reading and writing and, by default, the voice.
- An **ElevenLabs API key**, optional, if you prefer ElevenLabs voices for replies (Settings > Voice).
  The key needs the text to speech, voices: read and user: read permissions.

Both keys are stored in the iPhone's Keychain (not synced to iCloud Keychain), in a group shared by
the app and its share extension. Requests go straight from the phone to
`generativelanguage.googleapis.com` and, only if you turn on ElevenLabs voices, `api.elevenlabs.io`.
Those are the only hosts the app talks to. There is no analytics or crash reporting. Messages,
contacts and media stay in a local database on the phone; audio and video can be deleted
automatically after a number of days you choose (Settings > Storage).

The Gemini model ids can be changed in Settings > Advanced > Models.

## Requirements

- Xcode 27 or later (the code uses an iOS 27 SDK API behind an availability check)
- Runs on iOS 26 or later, iPhone only

The only third-party dependency is [GRDB](https://github.com/groue/GRDB.swift), which Xcode fetches
through Swift Package Manager.

## Build and run

**Simulator.** Open `ios/Nuan.xcodeproj`, pick the `Nuan` scheme and an iPhone simulator, and run.
No signing setup is needed. You'll be asked for a Gemini key on first launch. To try the app without
a key, add the launch arguments `-UseFakeProviders -SkipOnboarding` to the scheme: the app then
uses canned model and voice responses and makes no network calls.

**Device.** Signing needs your own team and identifiers:

1. Copy `ios/Config/Local.xcconfig.example` to `ios/Config/Local.xcconfig` (it is gitignored).
2. Set `DEVELOPMENT_TEAM` to your Apple Developer team id and `BUNDLE_PREFIX` to a reverse-DNS
   prefix you own, for example `com.yourname`.
3. Build to your phone. Everything is derived from the prefix:
   - app `<prefix>.nuan`, share extension `<prefix>.nuan.share`
   - App Group `group.<prefix>.nuan` (both targets)
   - Keychain group `<team id>.<prefix>.nuan.shared` (both targets)
   - background task ids `<prefix>.nuan.pipeline.*`

   With automatic signing Xcode registers the App IDs and the App Group for your team. If it
   can't, create `group.<prefix>.nuan` in the developer portal and enable it on both App IDs.

**From the terminal.** `ios/scripts/phone.sh` lists your connected phones and simulators, lets you
pick one, then builds a Release build, installs it and opens it. Pass part of a device name to skip
the list, for example `ios/scripts/phone.sh "my iphone"`.

## Tests

The logic lives in the `TranslateKit` Swift package and is tested with Swift Testing:

```sh
ios/scripts/test.sh          # iOS Simulator via xcodebuild (default device "iPhone 17", override with SIM_DEVICE)
ios/scripts/test.sh mac      # swift test on the Mac, faster
ios/scripts/test.sh all      # both
```

Extra arguments are passed through, for example `ios/scripts/test.sh mac --filter TranslateCoreTests`.
The tests use stubbed network responses. Two opt-in smoke tests call the real APIs: set
`NUAN_LIVE_GEMINI_KEY`, or `NUAN_LIVE_ELEVENLABS_KEY_FILE` (a path to a file holding the key). For
xcodebuild, prefix those with `TEST_RUNNER_`.

## Layout

```
assets/                 project icon
server/                 the hosted server (Vapor); API.md is the client contract
ios/
  Nuan.xcodeproj        app and share extension targets
  App/                  the app: onboarding, compose, history, people, settings, background work
  ShareExtension/       the share sheet extension
  Config/               xcconfig files (Base, and your Local copy)
  scripts/              test.sh runs the package tests; phone.sh installs on a device
  TranslateKit/         Swift package with all the logic
    TranslateCore         models, languages, tones, prompts, JSON schemas and validation
    TranslateGemini       Gemini API client: reasoning, speech, key check
    TranslateElevenLabs   optional ElevenLabs speech, voice list and key check
    TranslateStages       the stage logic (understand, render), shared with the server
    TranslateStore        SQLite database (GRDB), media files, Keychain
    TranslateMedia        audio extraction, recording, speech encoding, video card rendering
    TranslatePipeline     the message pipeline, job runner and recovery after interruptions
    TranslateUI           SwiftUI views shared by the app and the extension
    Tests/                tests for each module, plus fixtures
```

## Server

`server/` is the hosted backend the app will move to: it holds the provider keys, runs the
understand and render stages for registered devices, and keeps only encrypted results. It is a
Swift package (Vapor, Fluent) that shares prompts, schemas and validation with the app through
`ios/TranslateKit`. The app does not use it yet; `server/API.md` is the client contract.

**Run it locally** (from `server/`, needs Swift 6.2):

```sh
cd server
cp .env.example .env          # then set GEMINI_API_KEY (and ELEVENLABS_API_KEY for ElevenLabs voices)
swift run nuan-server serve   # http://127.0.0.1:8080; add --hostname 0.0.0.0 to reach it from a phone
```

**Admin commands** (same executable, same directory):

```sh
swift run nuan-server devices                                         # devices, plans, voices, spending
swift run nuan-server set-plan <device-id> unlimited                  # or standard
swift run nuan-server grant-voice <device-id> elevenlabs <voice-id> "Alex"
swift run nuan-server revoke-voice <device-id> elevenlabs <voice-id>
swift run nuan-server usage [--device <id>] [--since 2026-11-01]      # average and total cost per job kind
swift run nuan-server generate-samples [--grants] [--force]           # voice samples (calls the providers)
```

**Where things live:**

- `server/config/server.json`: pinned model ids, thinking level per stage, plan allowance, limits,
  result lifetime, price table with effective dates. `server/config/voices.json`: the voice catalog.
- `server/data/` (gitignored): the SQLite database `nuan.sqlite` and the generated voice samples.
  Set `DATABASE_URL=postgres://...` to use Postgres instead; `NUAN_DATA_DIR`, `NUAN_SQLITE_PATH`,
  `NUAN_CONFIG` and `NUAN_VOICES` override the paths.
- The ElevenLabs key needs the **text to speech** and **speech_history_write** permissions. The
  server deletes each generation from the account's speech history right after it is made; without
  `speech_history_write` that delete is refused (HTTP 401), the server logs an
  `elevenlabs_history_cleanup` warning naming the permission, the speech still succeeds, and the
  generations stay in the ElevenLabs history.
- Keys only in the environment or `server/.env` (gitignored). Message text, audio, contacts and
  results are never written in readable form: inputs stay in memory while a job runs, results are
  stored sealed to the device's key until it acknowledges them or 24 hours pass.

**Tests:** `cd server && swift test` (stubbed providers). Set `NUAN_LIVE_GEMINI_KEY` to also run a
live end-to-end check against Gemini.

## License

[MIT](LICENSE)

Created in [T3 Code](https://t3.codes).
