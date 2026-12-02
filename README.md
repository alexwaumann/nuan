<img src="assets/icon.svg" width="64" height="64" alt="">

# Nuan

Nuan is an iPhone app for talking with someone in another language without losing what each of you
actually means. It supports English, Thai and Spanish; any two of them work together, in either
direction (for example a Spanish speaker talking with someone in Thai).

- **Understand.** Paste a message, record or attach a voice note, or attach a video (a screen
  recording of a voice message works too). Nuan transcribes it and tells you what the person means:
  the gist, what they are doing (asking, teasing, apologizing...), their emotion and formality, what
  is implied, cultural notes, a word-by-word breakdown (with romanization for Thai), and other
  possible readings when something is ambiguous.
- **Reply.** Say what you want to say in your own language, by typing or recording. Nuan works out
  what you mean, then writes it in their language with the tone (warm, playful, sincere...) and
  formality you pick, with the right gendered particles and pronouns for Thai, and the right tú,
  vos or usted and gender agreement for Spanish. Spanish replies are written in the Spanish of the
  person's country, read from where they're from (vosotros for Spain, vos for Argentina, Uruguay
  and Paraguay), and in neutral Latin American Spanish when that isn't known. Each reply comes with
  a back-translation made without seeing your original, notes on anything that drifted from what
  you meant, and romanization when it is in Thai. Nuan can also voice the reply and give you an
  audio file plus a short video card for apps that only accept video.
- **Talk in person.** Put the phone on the table between you and someone who speaks the other
  language. The screen splits in two, the far half turned around and in their language. Each of
  you holds your half's button while you speak; the other half shows what you mean (and reads it
  aloud if that half's voice switch is on), your half shows what the phone heard. Pick a saved
  person or describe someone new in three taps; the formality can change mid-conversation. Turns
  are saved on the iPhone with their recordings and can be read again later.
- **People.** Save the people you talk with (relationship, relative age, where they are from,
  notes) so wording and formality fit each of them. Recent messages with a person are used as
  context.
- **Share extension.** Share a voice note, video or text to Nuan from another app (one item at a
  time) and the result appears right in the share sheet. The message is also saved to the app's
  History.

## How it works: Nuan's server

There is nothing to set up and no account. A new install makes two keys on the phone (one to
prove it is this iPhone, one to decrypt results), registers with Nuan's server and can be used
straight away. Each iPhone gets a plan: `standard`, with a monthly allowance, or `unlimited`.
Settings > This iPhone shows the device ID, the plan and how much of the allowance is used.

What happens to a message:

- **On the phone:** audio is extracted from videos, the message is saved in a local database,
  and the spoken reply is turned into an audio file and a video card. History, people and media
  stay on the iPhone; audio and video can be deleted automatically after a number of days you
  choose (Settings > Storage).
- **Sent to Nuan's server:** the message text, voice notes and the audio of videos, what you saved
  about the person (name, relationship, where they're from, notes), a few recent messages with
  them, and your language and gender. The server passes them to Google's Gemini API to read and
  write the message, and, only when you pick an ElevenLabs voice, sends the text of each reply you
  want spoken to ElevenLabs.
- **Talking in person:** each turn's recording, who the two of you are (as for a message) and
  the last few turns as text go to the server, which asks Gemini for what was said and what it
  means and answers at once; a translation to be read aloud goes to ElevenLabs and its audio
  streams back. Nothing of it is kept on the server except usage numbers.
- **Kept on the server:** no message content. Inputs exist only in memory while a job runs. Each
  result is stored encrypted to the iPhone's key (the server cannot read it) until the iPhone
  fetches it, or for at most 24 hours. The server keeps the device's public keys and plan, job ids
  and times, and a usage log with numbers only (tokens, characters, seconds, cost).

The voices come from the server: a curated list of Gemini and ElevenLabs voices plus any voice
the owner grants to one iPhone. Their samples are recorded ahead of time on the server, so
playing one costs nothing. The server pins the models.

There is no analytics or crash reporting. The device keys are in the iPhone's Keychain (this
device only, not synced to iCloud Keychain), in a group shared by the app and its share extension.

## Requirements

- Xcode 27 or later (the code uses an iOS 27 SDK API behind an availability check)
- Runs on iOS 26 or later, iPhone only

The only third-party dependency is [GRDB](https://github.com/groue/GRDB.swift), which Xcode fetches
through Swift Package Manager.

## Build and run

**Simulator.** Start the server (see [Server](#server)), then open `ios/Nuan.xcodeproj`, pick the
`Nuan` scheme and an iPhone simulator, and run. No signing setup is needed; the Simulator reaches
the server at `http://localhost:8080`. To try the app without a server, add the launch arguments
`-UseFakeProviders -SkipOnboarding` to the scheme: the app then runs the same jobs in process with
canned model and voice responses and makes no network calls.

**Device.** Signing needs your own team and identifiers:

1. Copy `ios/Config/Local.xcconfig.example` to `ios/Config/Local.xcconfig` (it is gitignored).
2. Set `DEVELOPMENT_TEAM` to your Apple Developer team id and `BUNDLE_PREFIX` to a reverse-DNS
   prefix you own, for example `com.yourname`.
3. To use the server on your Mac from the phone, set `NUAN_SERVER_URL` in `Local.xcconfig` to the
   Mac's network name, for example `NUAN_SERVER_URL = http:/$()/my-mac.local:8080` (the `/$()/`
   keeps the two slashes; `//` starts a comment in xcconfig files), and start the server with
   `--hostname 0.0.0.0`. The phone asks once for access to the local network. Plain HTTP is
   allowed only to local hosts (`NSAllowsLocalNetworking`) until the server has HTTPS.
4. Build to your phone. Everything is derived from the prefix:
   - app `<prefix>.nuan`, share extension `<prefix>.nuan.share`
   - App Group `group.<prefix>.nuan` (both targets)
   - Keychain group `<team id>.<prefix>.nuan.shared` (both targets)
   - background task ids `<prefix>.nuan.pipeline.*`

   With automatic signing Xcode registers the App IDs and the App Group for your team. If it
   can't, create `group.<prefix>.nuan` in the developer portal and enable it on both App IDs.

**From the terminal.** `ios/scripts/phone.sh` lists your connected phones and simulators, lets you
pick one, then builds a Release build, installs it and opens it. Pass part of a device name to skip
the list, for example `ios/scripts/phone.sh "my iphone"`.

**TestFlight.** `ios/scripts/testflight.sh` archives the app and uploads it to App Store Connect, so
a phone can update from the TestFlight app on any network. It uses the Apple account Xcode is signed
in to, so there is no API key to keep. It needs the app created in App Store Connect with your
bundle id, and `NUAN_SERVER_URL` in `Local.xcconfig` set to an https address the phone can reach
away from the Mac (the build keeps that address inside it). `ios/scripts/testflight.sh --archive`
checks the build and signing without uploading.

## Tests

The logic lives in the `TranslateKit` Swift package and is tested with Swift Testing:

```sh
ios/scripts/test.sh          # iOS Simulator via xcodebuild (default device "iPhone 17", override with SIM_DEVICE)
ios/scripts/test.sh mac      # swift test on the Mac, faster
ios/scripts/test.sh all      # both
```

Extra arguments are passed through, for example `ios/scripts/test.sh mac --filter TranslateCoreTests`.
The golden files in `ios/TranslateKit/Tests/Fixtures/parity` pin every prompt byte for byte. A case
whose `expected` is `null` fails until it is recorded with
`NUAN_RECORD_GOLDEN=1 ios/scripts/test.sh mac --filter GoldenFileTests`, which writes the current
output into the file (read it before committing).
The tests use stubbed network responses and an in-process stand-in for the server. Opt-in smoke
tests call the real services: `NUAN_LIVE_SERVER_URL` (a running server, for example
`http://127.0.0.1:8080`: one understand and one reply with speech through the app's client and
pipeline), `NUAN_LIVE_GEMINI_KEY`, or `NUAN_LIVE_ELEVENLABS_KEY_FILE` (a path to a file holding the
key). For xcodebuild, prefix those with `TEST_RUNNER_`. With `NUAN_LIVE_SERVER_URL` the live test also
sends two live turns (English made with `say`, and the Thai fixture). `NUAN_LIVE_ELEVENLABS_KEY` (or the
key file) also streams two lines of live speech from `eleven_v4_turbo` and prints the time to the first
audio.

To measure what a translation costs and how long it takes, set `NUAN_COST_GEMINI_KEY` and run
`swift test --filter LiveCostTests` in `ios/TranslateKit`. It sends a fixed set of made-up messages
through the real prompts at each thinking level (about 70 paid calls) and writes one line per call,
with tokens by kind and milliseconds, to `NUAN_COST_OUT/rows.jsonl`. `NUAN_COST_ONLY=clips` with
`NUAN_COST_CLIPS=<folder of .wav files>` runs your own recordings instead, and `NUAN_COST_ONLY=lines`
with `NUAN_COST_LINES=<JSON array of sentences>` runs written lines through the reply stages.

## Adding a language

Everything a language needs lives in `TranslateKit`; the app, the share extension and the server
pick it up from there. What Spanish needed:

1. **A profile.** `ios/TranslateKit/Sources/TranslateCore/Languages/<Language>.swift`, a
   `LanguageProfile` with every member filled in for that language: code and names,
   `needsRomanization`, `genderHint` (shown next to the gender picker), `understandingGuidance`,
   `tokenGuidance`, `renderGuidance` (register, address forms, gender agreement for the speaker and
   the contact), `speechGuidance` and `normalizeForSpeech` (chat text to a spoken script),
   `voiceSampleText`, `liveGuidance` (keep it short) and `liveStrings` (what a live conversation
   shows that side). Override `originRenderGuidance` when the contact's origin should change how
   the language is written (Spanish uses it for its national varieties, see `SpanishVariety.swift`);
   otherwise the default asks for the standard language. No other code may special-case a
   language: if something needs to differ, add a profile member.
2. **List it** in `Languages.all` (`LanguageProfile.swift`). The app's language menus, the
   server's validation and the voice catalog follow from that.
3. **Golden cases.** Add cases for the language to the files in
   `ios/TranslateKit/Tests/Fixtures/parity` (`render-guidance`, `understand-prompts`,
   `render-prompts`, `back-translation-prompts`, `drift-prompts`, `speech-text`) with
   `"expected": null`: copy an existing language's cases and change the codes, contacts and
   texts. Record them (see [Tests](#tests)), which also adds the language to `catalog.json`,
   read the recorded prompts, and update the case counts in `GoldenFileTests.swift`.
4. **Tests** for the profile's own decisions (as `SpanishTests.swift` does for varieties and
   address forms), and the language lists pinned in `CatalogAndPromptTests` and the server's
   `VoiceTests`.
5. **A real check.** Run a handful of messages in both directions, a few replies across registers
   and genders, and a live turn each way through the real model (the opt-in live tests, or the app
   against a local server), and read the output critically.
6. **Voice samples.** Restart the server with the new code and run
   `swift run nuan-server generate-samples`; it makes the samples for the new language and skips
   the ones that exist. Check that the speech providers handle the language (ElevenLabs receives
   the base language code).
7. **This README**: the supported languages at the top.

## Layout

```
assets/                 project icon
server/                 the hosted server (Vapor); API.md is the client contract
ios/
  Nuan.xcodeproj        app and share extension targets
  App/                  the app: onboarding, compose, history, people, settings, background work
  ShareExtension/       the share sheet extension
  Config/               xcconfig files (Base, and your Local copy)
  scripts/              test.sh runs the package tests; phone.sh installs on a device;
                        testflight.sh uploads a build to TestFlight
  TranslateKit/         Swift package with all the logic
    TranslateCore         models, languages, tones, prompts, JSON schemas and validation
    TranslateGemini       Gemini API client: reasoning and speech (used by the server)
    TranslateElevenLabs   ElevenLabs speech (used by the server)
    TranslateStages       the stage logic (understand, render), shared with the server
    TranslateServerClient the app's client of the server: device keys, sessions, jobs, results
    TranslateStore        SQLite database (GRDB), media files
    TranslateMedia        audio extraction, recording, speech encoding, video card rendering
    TranslatePipeline     the message pipeline, job runner, server jobs and recovery after interruptions
    TranslateUI           SwiftUI views shared by the app and the extension
    Tests/                tests for each module, plus fixtures
```

## Server

`server/` is the app's backend: it holds the provider keys, runs the understand and render stages
for registered devices, and keeps only encrypted results. It is a Swift package (Vapor, Fluent)
that shares prompts, schemas and validation with the app through `ios/TranslateKit`.
`server/API.md` is the client contract. For now it runs on the owner's Mac.

**Run it locally** (from `server/`, needs Swift 6.2):

```sh
cd server
cp .env.example .env          # then set GEMINI_API_KEY (and ELEVENLABS_API_KEY for ElevenLabs voices)
swift run nuan-server serve   # http://127.0.0.1:8080; add --hostname 0.0.0.0 to reach it from a phone
```

**Admin commands** (same executable, same directory):

```sh
swift run nuan-server devices                                         # devices, plans, voices, spending
# <device-id> is the ID in the app's Settings > This iPhone (Copy ID)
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
