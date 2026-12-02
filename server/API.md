# Nuan server API (v1)

This is the contract between the iPhone app and the Nuan server. It is enough to build the client
without reading the server code. The server runs the same stages as the app does today
(understand, then render with back-translation, drift check and optional speech), using the
prompts, schemas and validation in `TranslateCore`. The phone sends structured inputs, never
prompts, and gets results that only it can decrypt.

## Conventions

- Base URL: `http://127.0.0.1:8080` locally. All paths below start with `/v1`, except `/healthz`.
- Bodies are JSON (`Content-Type: application/json`), UTF-8.
- Binary values (keys, nonces, signatures, audio, ciphertext) are **standard base64 with padding**
  (Swift's `Data.base64EncodedString()`; `JSONEncoder`'s default `Data` encoding).
- Dates are ISO 8601 in UTC without fractional seconds: `"2026-11-30T01:42:38Z"`
  (`JSONDecoder.dateDecodingStrategy = .iso8601`).
- UUIDs: the server accepts any case. It writes device ids and challenge ids in upper case
  (`UUID.uuidString`) and job ids in lower case. Compare them case-insensitively.
- Enum values are the same strings as in `TranslateCore` (`Direction`, `Register`, `ToneID`,
  `ToneChoice`, `SpeakerGender`, `RelativeAge`, ...).
- Errors always look like this, with a stable `code` (see [Errors](#errors)) and a message
  that can be shown as is:

  ```json
  { "error": { "code": "allowance_exhausted", "message": "This device has used its allowance for now." } }
  ```

## Device identity

There are no accounts. Each install creates two P-256 key pairs and keeps the private keys on
the phone (Keychain or Secure Enclave):

| Key | CryptoKit type | Used for |
| --- | --- | --- |
| signing key | `P256.Signing.PrivateKey` (or `SecureEnclave.P256.Signing.PrivateKey`) | proving it is this device |
| encryption key | `P256.KeyAgreement.PrivateKey` | decrypting results (HPKE) |

Public keys are sent in X9.63 uncompressed form, 65 bytes (`publicKey.x963Representation`).
Two keys, not one, so a signing key is never used for key agreement.

### Signatures

Signatures are ECDSA P-256 with SHA-256 over the UTF-8 bytes of a message (CryptoKit's
`signature(for: Data)` hashes with SHA-256 itself). Send `signature.rawRepresentation` (64 bytes,
r‖s); DER (`derRepresentation`) is accepted too.

Messages are lines joined with `\n` (no trailing newline). The base64 strings inside them are
the canonical encodings of the bytes (exactly what the server gets back by decoding and
re-encoding what you sent, so use `base64EncodedString()` for both).

- Registration: `nuan-register-v1\n<base64 nonce>\n<base64 signingKey>\n<base64 encryptionKey>`
- Session: `nuan-session-v1\n<base64 nonce>\n<deviceId in lower case>`

### `POST /v1/challenges`

No body. Returns a single-use nonce, valid for 5 minutes. Limited to 30 per minute per IP address.

```json
{ "challengeId": "42E55890-EAF1-47A8-A916-46F9828E90A4", "nonce": "q/hYIw...Khio=", "expiresAt": "2026-11-30T01:42:38Z" }
```

A challenge is used up by the first registration or session attempt that names it, whether
that attempt succeeds or not.

### `POST /v1/devices` — register

```json
{
  "signingKey": "<base64, 65 bytes>",
  "encryptionKey": "<base64, 65 bytes>",
  "challengeId": "<uuid>",
  "signature": "<base64 signature of the registration message>",
  "attestation": null
}
```

- `201 Created` with `{ "deviceId": "<uuid>", "plan": "standard" }` for a new device.
- `200 OK` with the same shape when this signing key is already registered (same encryption key).
- Limited to 10 registrations per hour per IP address.

`attestation` is where App Attest and DeviceCheck go (optional now, see below):

```json
{ "keyId": "<App Attest key id>", "attestationObject": "<base64>", "assertion": "<base64>", "deviceCheckToken": "<base64>" }
```

The server currently runs in **development mode**: it ignores `attestation` and accepts any
device that signs correctly (the Simulator cannot use App Attest). Production mode will require,
at registration, an App Attest attestation of `keyId` whose client data hash is
SHA-256 of the challenge nonce plus a DeviceCheck token, and at each session an App Attest
assertion over the session nonce. That verification is not implemented yet, and the server
refuses to start in that mode until it is. Clients should already send `attestation` when App
Attest is available on the device; it does no harm today.

### `POST /v1/sessions` — sign in

```json
{ "deviceId": "<uuid>", "challengeId": "<uuid>", "signature": "<base64 signature of the session message>", "attestation": null }
```

`200 OK`:

```json
{ "token": "nT3...base64url...", "expiresAt": "2026-11-30T02:42:38Z" }
```

Send the token on every other request as `Authorization: Bearer <token>`. It lasts 60 minutes.
When any request answers `401` with code `unauthorized`, get a new challenge and session and
repeat the request. If a session request answers `unknown_device` (the server lost its
database), register again with the same keys.

## Me

### `GET /v1/me`

```json
{
  "deviceId": "<uuid>",
  "plan": "standard",
  "allowance": {
    "limitUSD": 1.0, "spentUSD": 0.0314, "heldUSD": 0.02, "period": "month",
    "periodStart": "2026-11-01T00:00:00Z"
  },
  "limits": {
    "maxConcurrentJobs": 3, "maxAudioSeconds": 600, "maxTextCharacters": 5000, "maxHistoryEntries": 6,
    "maxJobRequestBytes": 29360128, "longPollMaxSeconds": 30, "resultTTLHours": 24
  }
}
```

`allowance` is `null` on the `unlimited` plan. `spentUSD` is provider cost recorded in the
period; `heldUSD` is an estimate held by this device's running jobs. A `standard` device gets
`402 allowance_exhausted` when spent + held + the new job's estimate is over the limit.

## Voices

### `GET /v1/voices`

The curated catalog plus voices granted to this device only (for example the owner's own
ElevenLabs voice). Voices whose provider is not configured on the server are left out.

```json
{
  "languages": [
    { "code": "en", "name": "English", "nativeName": "English" },
    { "code": "th", "name": "Thai", "nativeName": "ไทย" },
    { "code": "es", "name": "Spanish", "nativeName": "Español" }
  ],
  "defaultVoice": { "provider": "gemini", "voiceId": "Achird" },
  "voices": [
    {
      "provider": "gemini", "voiceId": "Kore", "label": "Kore", "description": "firm", "sound": "female",
      "granted": false,
      "samples": { "en": "/v1/voices/gemini/Kore/samples/en", "th": "/v1/voices/gemini/Kore/samples/th", "es": "/v1/voices/gemini/Kore/samples/es" }
    },
    { "provider": "elevenlabs", "voiceId": "AbC...", "label": "Alex", "description": null, "sound": null, "granted": true, "samples": {} }
  ]
}
```

`languages` are the supported languages (`Languages.all` in `TranslateCore`); any two of them work
together, in either direction. `provider` is `gemini` or `elevenlabs`. `sound` is a by-ear hint
(`male`, `female`), not a gender. `samples` lists only the languages that have a pre-generated
sample; after a language is added, `generate-samples` makes the missing ones.

### `GET /v1/voices/{provider}/{voiceId}/samples/{lang}`

Returns `audio/wav` (16-bit PCM). Samples are generated ahead of time by the owner; playing one
never calls a provider and never costs the user anything. `404 sample_missing` when there is
none yet; `403 voice_not_allowed` for a voice this device may not use. Cacheable for a day.

## Jobs

There are two kinds of job: `understand` (returns an `Intent`) and `render` (returns the
rendered message, its checks and optional speech). Both run in the background on the server,
so the phone can leave after creating one and come back for the result.

### `POST /v1/jobs` — create

```json
{
  "id": "<a UUID the phone generates>",
  "kind": "understand",
  "understand": { ... }
}
```

or `"kind": "render", "render": { ... }`. Exactly one of the two objects must be present and
match `kind`.

**Idempotent by `id`.** If this device already has a job with this id, the server answers
`200 OK` with that job and creates nothing (no new provider calls, no new charge), even if the
body is different. A new job answers `202 Accepted`. Both return a [job](#job-status). So: create
the id once, store it with the message, and on any network failure resubmit the same request
with the same id.

Body limit: `maxJobRequestBytes` (28 MiB, base64 audio included).

#### `understand`

```json
{
  "direction": "understand",
  "owner": { "lang": "en", "gender": "male" },
  "sourceLang": "th",
  "targetLang": "en",
  "text": "คิดถึงนะ",
  "audio": { "mimeType": "audio/mp4", "data": "<base64>" },
  "contact": {
    "name": "Ploy", "lang": "th", "gender": "female", "relativeAge": "peer",
    "relationship": "friend", "origin": "Chiang Mai", "notes": "..."
  },
  "history": [ { "direction": "understand", "said": "...", "sent": null, "gist": "..." } ],
  "smart": false
}
```

| Field | |
| --- | --- |
| `direction` | `understand`: someone else's message, explained to the owner. `reply`: the owner's own draft, to be rendered later. |
| `owner` | The owner's language and gender (`Settings.ownerLang`, `Settings.ownerGender`). |
| `sourceLang`, `targetLang` | As `Defaults.langs` resolves them on the phone today. |
| `text` | Optional. Typed text, at most 5000 characters. |
| `audio` | Optional. At least one of `text` and `audio` is required. See [Audio](#audio). |
| `contact` | Optional. The person (`Contact` without id, register and audio defaults). `relationship`, `origin`, `notes` are optional; each field at most 2000 characters. |
| `history` | Optional. Recent messages with this contact, oldest first, at most 6 (`options.historySize`). For each message: `direction`; `said` = the intent's transcript, else the typed text; `sent` = for replies, the text of the last render; `gist` = the intent's gist or `""`. This is `HistoryEntry(message)` in `TranslateCore`. |
| `smart` | Optional, default `false`. The stronger model (costs about twice as much). |

#### `render`

```json
{
  "direction": "reply",
  "owner": { "lang": "en", "gender": "male" },
  "targetLang": "th",
  "intent": { ... },
  "contact": { ... },
  "history": [ ... ],
  "tone": "auto",
  "register": "casual",
  "speech": { "provider": "gemini", "voiceId": "Kore" },
  "smart": false
}
```

| Field | |
| --- | --- |
| `direction` | The message's direction. For `reply` the owner is the speaker and the contact's name is read as "you" in the back-translation; for `understand` (re-rendering someone else's message) the intent's speaker gender is kept. |
| `intent` | The `Intent` from the understand job, with the user's edits applied. It must pass `Intent` validation, else `400 invalid_intent`. |
| `tone` | `ToneChoice`: `"auto"` (the intent's `suggestedTone`) or a tone id. Default `"auto"`. |
| `register` | Required. Resolve it on the phone as today (`Defaults.register`: request, contact default, settings). |
| `speech` | The voice to speak with, or `null`/absent for no audio. It must be in `GET /v1/voices` for this device, else `403 voice_not_allowed`. |

#### Audio

Send audio inline as base64 in `audio.data`, with `audio.mimeType` one of:

- `audio/mp4` (also `audio/m4a`, `audio/x-m4a`): what `MediaIngest.prepare` produces (AAC in M4A).
- `audio/ogg` (also `audio/opus`): Ogg Opus or Vorbis, the passthrough case.
- `audio/wav`.

Other formats answer `415 unsupported_audio`. The server reads the duration from the container
(it does not decode audio): over 600 seconds answers `413 audio_too_long`; a file it cannot read
answers `400 audio_unreadable`. The raw audio must fit one model request
(`RequestLimits.audioFits`, about 15 MB), else `413 audio_too_large`.

### Job status

`POST /v1/jobs`, `GET /v1/jobs/{id}` return:

```json
{
  "id": "0f9c0519-8d82-45c2-916c-5d3793d40c7a",
  "kind": "understand",
  "status": "succeeded",
  "createdAt": "2026-11-30T01:35:16Z",
  "finishedAt": "2026-11-30T01:35:23Z",
  "expiresAt": "2026-12-01T01:35:23Z",
  "errorCode": null,
  "result": { "encapsulatedKey": "<base64, 65 bytes>", "ciphertext": "<base64>" }
}
```

| `status` | Meaning | What the phone does |
| --- | --- | --- |
| `running` | In progress. | Poll again. |
| `succeeded` | Done; `result` holds the sealed result. | Decrypt, store, then acknowledge. |
| `failed` | Done with an error; `errorCode` says what kind, and `result` holds the sealed error details (with a message to show). | Decrypt, show, acknowledge. |
| `lost` | The server restarted while the job ran (`errorCode: "server_restarted"`). | Submit again with a **new** id. |
| `expired` | Not acknowledged within `resultTTLHours` (24 h); the result was deleted. | Submit again with a new id if still needed. |
| `acknowledged` | The phone acknowledged it; the result was deleted. | Nothing. |

Failure codes (`errorCode` when `failed`):

| Code | Meaning |
| --- | --- |
| `invalid_output` | The model returned invalid output twice (the server already retried once). |
| `provider_unavailable` | The model provider was unreachable or overloaded after retries. Worth retrying later with a new id. |
| `provider_error` | The provider refused the request. |
| `input_too_large` | The request to the model was too large. |
| `server_misconfigured` | The server's provider key is missing or rejected. |
| `internal_error` | Anything else. |

### `GET /v1/jobs/{id}?wait=<seconds>` — poll

Long polling: with `wait` (0 to 30), a running job's answer is held until it finishes or the
wait runs out, whichever comes first; then the current status is returned. Without `wait` it
answers at once. `404 not_found` when this device has no job with that id (another device's
jobs are invisible); in that case the create never reached the server, so resubmit it with the
same id.

Recommended loop: create, then `GET ?wait=25` until the status is not `running`. Typical times
with the default models: understand about 7 s, render about 11 s (with speech).

If the app is suspended, keep the job id with the message and poll again when it resumes; the
result waits on the server (encrypted) for 24 hours.

### `POST /v1/jobs/{id}/ack` — acknowledge

Deletes the stored result. `204 No Content`; acknowledging again, or a lost or expired job, is
also `204`. A running job answers `409 job_running`. Acknowledge as soon as the result is
safely stored on the phone.

## Live conversations

Two people talking face to face over one phone, one turn at a time. Unlike jobs, these are
direct requests: the answer comes back on the same connection and nothing is stored on the
server except usage. Audio, transcripts, translations and the text to speak exist in memory only
while the request runs. Results are not encrypted to the device key (there is nothing stored to
protect); the connection's TLS protects them once the server has HTTPS.

Both requests need the session token. Both count against the plan allowance like jobs (see
[Me](#me)), and their usage rows have `job_kind` `live`.

### `POST /v1/live/turns` — interpret one turn

```json
{
  "speaker": "owner",
  "owner": { "lang": "en", "gender": "male" },
  "other": {
    "name": "Fah", "lang": "th", "gender": "female", "relativeAge": "peer",
    "relationship": "girlfriend", "origin": "Chiang Mai", "notes": "..."
  },
  "register": "casual",
  "audio": { "mimeType": "audio/mp4", "data": "<base64>" },
  "context": [ { "speaker": "other", "transcript": "หิวยัง", "translation": "Hungry yet?" } ]
}
```

| Field | |
| --- | --- |
| `speaker` | Who is talking in `audio`: `owner` (the phone's owner) or `other` (the person across the table). The audio is in that person's language and is interpreted into the other one's. |
| `owner` | The owner's language and gender, as for jobs. |
| `other` | The other person (`LivePerson` in `TranslateCore`): `lang`, `gender` (`male`, `female`, `neutral`) and `relativeAge` (to the owner: `older`, `peer`, `younger`, `unknown`) are required; `name`, `relationship`, `origin`, `notes` are optional (`name` is absent for someone new). Each text field at most 2000 characters. `other.lang` must differ from `owner.lang`. |
| `register` | Required. The formality of the owner's words (`intimate`, `casual`, `polite`, `formal`). The other person's words keep the formality heard in the audio. |
| `audio` | Required. The turn, at most 60 seconds (one second of slack for container rounding) and 4 MB before base64. Same formats as [Audio](#audio). |
| `context` | Optional. Earlier turns, oldest first, at most 6. `transcript` and `translation` at most 1000 characters each. |

Body limit 6 MB (base64 audio included). The server makes one model call (`gemini-4-hydrogen`,
thinking level `low`, both from `config/server.json` under `live`), with one corrective retry if
the output is invalid. Typical time: about 3 to 4 seconds.

`200 OK`:

```json
{ "heard": true, "transcript": "Shall we eat?", "translation": "ไปกินข้าวกันไหม", "sourceLang": "en", "targetLang": "th" }
```

| Field | |
| --- | --- |
| `heard` | `false` when there was no intelligible speech; then `transcript` and `translation` are empty. Not an error. |
| `transcript` | What was said, in `sourceLang` (the speaker's language). |
| `translation` | What the speaker means, in `targetLang` (the listener's language). |

Errors: `400 invalid_request`, `400 unsupported_language`, `400 audio_unreadable`,
`413 request_too_large`, `413 audio_too_large`, `413 audio_too_long`, `415 unsupported_audio`,
`402 allowance_exhausted`, `429 rate_limited` (with `Retry-After`), `429 too_many_requests`
(more than 3 live requests at once from this device), `503 server_busy`, and for the model:
`503 server_misconfigured`, `503 provider_unavailable` (busy or unreachable; worth retrying),
`502 invalid_output` (invalid output twice), `502 provider_error`, `413 input_too_large`. Model
errors carry fixed wording, never the provider's.

### `POST /v1/live/speech` — speak a translation, streamed

```json
{ "text": "ไปกินข้าวกันไหม", "lang": "th", "voice": { "provider": "elevenlabs", "voiceId": "CwhRBWXzGAHq8TQ4Fs17" }, "register": "casual" }
```

| Field | |
| --- | --- |
| `text` | Required, not blank, at most 1000 UTF-16 units. Cleaned up as all speech text is (`Languages.prepareSpeechText`: chat laughter becomes a laugh, emoji are removed), then sent without any tags. |
| `lang` | The text's language. |
| `voice` | An ElevenLabs voice listed by `GET /v1/voices` for this device (catalog or granted). Other providers answer `400 invalid_request`; a voice the device may not use `403 voice_not_allowed`; no ElevenLabs key on the server `503 speech_unavailable`. |
| `register` | Optional; steadies delivery for the polite and formal registers. |

`200 OK` with the audio **streamed as it is generated** (chunked transfer, no `Content-Length`):

- `Content-Type: audio/pcm; rate=24000; channels=1`, `X-Sample-Rate: 24000`, `Cache-Control: no-store`.
- The body is raw PCM, signed 16-bit **little-endian**, mono, at `X-Sample-Rate` Hz. No header.
  Network chunks may split a sample; keep an odd trailing byte for the next chunk.
- Speech starts arriving after about 0.2 seconds (`eleven_v4_turbo`, from `live.speechModel`).
- If generation fails after the answer started, the connection is closed without a proper end of
  the chunked body; treat it as speech that broke off.
- After each generation the server deletes it from the ElevenLabs history (as for jobs).

Errors before any audio use the usual JSON shape: the codes above, `402 allowance_exhausted`
(estimated from the text's characters at the current price), `429 rate_limited`,
`429 too_many_requests`, `503 provider_unavailable`, `502 provider_error`.

### Live limits

Defaults (`config/server.json`, `live`): per device 30 turns a minute and 1500 a day, 40 speech
requests a minute, 3 live requests at once; 64 at once on the server. A running turn holds an
allowance estimate of $0.01 until it ends.

## Result encryption

Every finished job's result is sealed to the device's encryption key with **HPKE** (RFC 9180),
base mode, ciphersuite **DHKEM(P-256, HKDF-SHA256), HKDF-SHA256, AES-256-GCM**
(CryptoKit `HPKE.Ciphersuite.P256_SHA256_AES_GCM_256`, iOS 17+), with:

- `info` = UTF-8 `nuan result v1`
- additional authenticated data = UTF-8 `nuan-job:` + the job id **exactly as the server returns
  it** in `id` (lower case)

The server keeps only `encapsulatedKey` and `ciphertext` (the AES-GCM tag is appended to the
ciphertext, as CryptoKit produces and expects it). Nothing else about the result is stored.

```swift
import CryptoKit

func openResult(_ job: Job, with key: P256.KeyAgreement.PrivateKey) throws -> Data {
    var recipient = try HPKE.Recipient(
        privateKey: key, ciphersuite: .P256_SHA256_AES_GCM_256,
        info: Data("nuan result v1".utf8), encapsulatedKey: job.result.encapsulatedKey)
    return try recipient.open(job.result.ciphertext, authenticating: Data("nuan-job:\(job.id)".utf8))
}
```

The plaintext is JSON:

**understand**

```json
{ "kind": "understand", "intent": { ...Intent... } }
```

`intent` decodes with `JSONDecoder` into `TranslateCore.Intent`. As in the app, learner tokens
are empty when the message is in the owner's own language.

**render**

```json
{
  "kind": "render",
  "render": {
    "targetLang": "th", "tone": "warm", "toneAuto": true, "register": "casual",
    "text": "...", "textForSpeech": "...", "romanization": "...",
    "backTranslation": "...", "driftNotes": [], "choices": ["..."], "alternates": [ { "label": "shorter", "text": "..." } ],
    "audioError": null,
    "voice": { "provider": "gemini", "voiceId": "Kore", "label": "Kore · Gemini" }
  },
  "audio": { "mimeType": "audio/wav", "seconds": 3.1, "data": "<base64 WAV>" }
}
```

These are the fields of `Render` without ids, media ids or dates. `romanization` is present only
for languages that need it. `audio` is absent when no speech was asked for or speech failed; then
`audioError` explains why (as the app's `Render.audioError`), and the render itself still
succeeded. The WAV is 16-bit PCM, mono, 24 kHz; encode it to m4a and build the video card on the
phone as today (`SpeechAudioEncoder`, `AudioCardRenderer`). `voice` is set only when there is audio.

**error** (a `failed` job)

```json
{ "kind": "error", "error": { "code": "invalid_output", "message": "The model returned an invalid understand result twice (...)." } }
```

## Errors

| HTTP | `code` | When |
| --- | --- | --- |
| 400 | `invalid_request` | Malformed body, missing or wrong fields, limits on text, history or profile fields. The message names the field, never echoes values. |
| 400 | `unsupported_language` | A language code the server does not support (`en`, `th`, `es` today; the `languages` of `GET /v1/voices`). A region tag such as `es-MX` is accepted as its base language. |
| 400 | `invalid_intent` | The render's intent fails validation. |
| 400 | `audio_unreadable` | The audio's container could not be read. |
| 401 | `unauthorized` | Missing, unknown or expired session token. |
| 401 | `challenge_invalid` | Unknown, used or expired challenge. |
| 401 | `signature_invalid` | The signature does not verify. |
| 401 | `unknown_device` | Session for a device id the server does not know. |
| 402 | `allowance_exhausted` | A `standard` device used its allowance for the period. |
| 403 | `voice_not_allowed` | The voice is neither in the catalog nor granted to this device. |
| 403 | `attestation_failed` | (Production mode) App Attest or DeviceCheck refused. |
| 404 | `not_found` | No such job (for this device) or route. |
| 404 | `sample_missing` | No pre-generated sample for this voice and language. |
| 409 | `job_running` | Acknowledging a job that has not finished. |
| 409 | `device_exists` | The signing key is registered with a different encryption key. |
| 413 | `request_too_large` | The body is over `maxJobRequestBytes` (6 MB for live turns, 64 KB for other endpoints). |
| 413 | `audio_too_large`, `audio_too_long` | See [Audio](#audio). |
| 415 | `unsupported_audio` | See [Audio](#audio). |
| 429 | `rate_limited` | Too many requests; wait `Retry-After` seconds. |
| 429 | `too_many_jobs` | This device already has 3 running jobs. |
| 429 | `too_many_requests` | This device already has 3 live requests running. |
| 503 | `server_busy` | The server is at its overall job limit. Retry shortly. |
| 503 | `speech_unavailable` | The voice's provider is not configured on the server. |
| 502 | `invalid_output`, `provider_error` | (Live only) The model or voice service could not do it. |
| 503 | `provider_unavailable`, `server_misconfigured` | (Live only) The model or voice service is busy, unreachable or not set up. |
| 500 | `internal_error` | Anything else. |

## Limits

Defaults (from `server/config/server.json`; `GET /v1/me` reports the ones the phone needs):

- 3 running jobs per device, 32 on the server.
- Per device: 120 requests per minute, 12 new jobs per minute, 400 per day.
- Per IP address: 30 challenges per minute, 10 registrations per hour.
- Text 5000 characters; history 6 entries; audio 600 seconds and about 15 MB.
- Speech text over 4000 UTF-16 units is not spoken (`audioError`), as in the app.

## What the server keeps

- Devices: public keys, plan, attestation mode, registration and last-seen times.
- Jobs: ids, kind, status, failure code, times, cost summary, and the sealed result until it is
  acknowledged or expires. Never the inputs: text, audio, contact and history exist only in
  memory while the job runs.
- Usage: one row per provider call (tokens, characters, audio seconds, time, attempts, outcome,
  cost), live calls included (`job_kind` `live`). No content.
- Live conversations: nothing besides usage. No turn ids, no audio, no text.
- Logs: event names with ids, numbers and short codes only.
