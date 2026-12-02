import Foundation
import Testing
import TranslateCore
@testable import TranslateGemini

private let costKey: String? = {
    let env = ProcessInfo.processInfo.environment
    return (env["NUAN_COST_GEMINI_KEY"] ?? env["TEST_RUNNER_NUAN_COST_GEMINI_KEY"]).flatMap { $0.isEmpty ? nil : $0 }
}()

/// Opt-in measurement of what a translation costs and how long it takes. Runs the real prompts
/// against the real API for a fixed set of made-up messages, at each thinking level, and writes
/// one JSON line per call (tokens by kind, milliseconds) to `NUAN_COST_OUT/rows.jsonl`, plus the
/// model outputs to `outputs.jsonl` for reading.
///
/// Runs only when `NUAN_COST_GEMINI_KEY` is set. It makes about 70 paid calls.
@Suite(.enabled(if: costKey != nil, "set NUAN_COST_GEMINI_KEY to run"))
struct LiveCostTests {

    struct Row: Codable {
        var scenario: String
        var stage: String
        var model: String
        var level: String
        var rep: Int
        var ms: Int
        var inText = 0
        var inAudio = 0
        var outText = 0
        var outAudio = 0
        var thought = 0
        var total = 0
        var valid = true
        var outChars = 0
        var audioSeconds: Double?
        var attempts = 1
    }

    actor Sink {
        let rows: FileHandle
        let outputs: FileHandle

        init(directory: URL) throws {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let r = directory.appending(path: "rows.jsonl")
            let o = directory.appending(path: "outputs.jsonl")
            FileManager.default.createFile(atPath: r.path, contents: nil)
            FileManager.default.createFile(atPath: o.path, contents: nil)
            rows = try FileHandle(forWritingTo: r)
            outputs = try FileHandle(forWritingTo: o)
        }

        func write(_ row: Row, output: String?) throws {
            try rows.write(contentsOf: JSONEncoder().encode(row) + Data("\n".utf8))
            if let output {
                let line: [String: Any] = [
                    "scenario": row.scenario, "stage": row.stage, "model": row.model, "level": row.level, "rep": row.rep,
                    "output": output,
                ]
                try outputs.write(contentsOf: JSONSerialization.data(withJSONObject: line) + Data("\n".utf8))
            }
            print("ROW \(row.scenario) \(row.stage) \(row.model) \(row.level) #\(row.rep): \(row.ms) ms, in \(row.inText)+\(row.inAudio)a, out \(row.outText)+\(row.outAudio)a, thought \(row.thought)\(row.valid ? "" : " INVALID")")
        }
    }

    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    // MARK: Fixed test material

    static let settings = Settings.defaults
    static let contact = Contact(
        id: "c1", name: "Ploy", lang: "th", gender: .female, relativeAge: .peer, relationship: "girlfriend",
        origin: "Chiang Mai", defaultRegister: .casual,
        notes: "Works as a nurse, often on night shifts. Teases a lot. We met two years ago in Bangkok.")

    static let history: [Message] = {
        let lines: [(Direction, String)] = [
            (.understand, "วันนี้เข้าเวรดึกอีกแล้ว ง่วงมากเลย"),
            (.reply, "Poor you. Did you manage to sleep at all this afternoon?"),
            (.understand, "นอนได้แค่สองชั่วโมงเอง ข้างบ้านเขาซ่อมหลังคา เสียงดังมาก"),
            (.reply, "That sounds awful. I'll order you some food so you don't have to cook."),
            (.understand, "ไม่ต้องหรอก เกรงใจ แต่ถ้าสั่งก็ขอข้าวมันไก่นะ 555"),
            (.reply, "Done, chicken rice is on the way. Eat before your shift!"),
        ]
        return lines.enumerated().map { i, line in
            Message(
                id: "h\(i)", contactId: "c1", direction: line.0, sourceLang: line.0 == .understand ? "th" : "en",
                targetLang: line.0 == .understand ? "en" : "th", inputKind: .text, inputText: line.1, status: .ready,
                createdAt: "2026-11-29T10:0\(i):00.000Z")
        }
    }()

    static let thaiText =
        "เมื่อกี้เลิกงานแล้วนะ เหนื่อยมากเลย วันนี้คนไข้เยอะสุดๆ ว่าแต่ตัวเองกินข้าวยัง อย่าลืมกินนะ เดี๋ยวจะปวดท้องอีก 555"

    static let thaiShortSpeech =
        "ฮัลโหล ถึงบ้านแล้วนะ วันนี้รถติดมากเลย กว่าจะถึงก็เกือบสองทุ่ม เดี๋ยวอาบน้ำก่อนแล้วจะโทรหานะ อย่าเพิ่งนอนล่ะ"

    static let thaiLongSpeech = """
        ฮัลโหล ตัวเอง ฟังอยู่ไหม วันนี้มีเรื่องจะเล่าให้ฟังเยอะเลย ตอนเช้าไปถึงโรงพยาบาลก็เจอหัวหน้าเรียกประชุมด่วน \
        บอกว่าเดือนหน้าจะเปลี่ยนตารางเวรใหม่ทั้งหมด เราอาจจะต้องเข้าเวรดึกเพิ่มอีกอาทิตย์ละสองวัน ฟังแล้วก็เหนื่อยใจนะ \
        แต่เขาบอกว่าจะได้เงินเพิ่มด้วย ก็เลยยังไม่รู้ว่าจะดีใจหรือเสียใจดี พอตอนเที่ยงก็ไปกินข้าวกับพี่แอนที่ร้านก๋วยเตี๋ยวหน้าโรงพยาบาล \
        พี่เขาถามถึงตัวเองด้วยนะ ถามว่าเมื่อไหร่จะมาเมืองไทยอีก เราก็บอกไปว่าน่าจะช่วงสงกรานต์ ถ้าตัวเองลางานได้ \
        ว่าแต่เรื่องตั๋วเครื่องบินดูหรือยัง ถ้ายังไม่ได้จองก็รีบจองนะ เพราะช่วงนั้นตั๋วแพงมาก แล้วก็อย่าลืมบอกแม่ด้วยว่าจะมากี่วัน \
        แม่จะได้เตรียมห้องไว้ให้ อ้อ แล้วก็ขอบคุณสำหรับข้าวมันไก่เมื่อวานนะ อร่อยมาก คิดถึงนะ ดูแลตัวเองด้วย อย่านอนดึกล่ะ
        """

    static let englishReply =
        "Hey, sorry I didn't reply earlier, work was crazy today. I'm glad you got home safe. Get some rest tonight and let's video call tomorrow after your shift, okay? I miss you."

    // MARK: The run

    @Test func measure() async throws {
        let key = try #require(costKey)
        let env = ProcessInfo.processInfo.environment
        let out = URL(fileURLWithPath: env["NUAN_COST_OUT"] ?? env["TEST_RUNNER_NUAN_COST_OUT"] ?? NSTemporaryDirectory() + "nuan-cost")
        let sink = try Sink(directory: out)
        let run = Run(key: key, sink: sink, directory: out)
        let only = Set((env["NUAN_COST_ONLY"] ?? "").split(separator: ",").map(String.init))
        func wanted(_ name: String) -> Bool { only.isEmpty || only.contains(name) }

        let hydrogen = GeminiModels.defaultReasoning
        let neon = GeminiModels.defaultReasoningSmart
        let levels: [ReasoningEffort?] = [nil, .low, .medium, .high]

        if wanted("understand-text") {
            for level in levels {
                for rep in 1...3 {
                    _ = try await run.understand("understand-text", direction: .understand, text: Self.thaiText, audio: nil, model: hydrogen, level: level, rep: rep)
                }
            }
            for rep in 1...2 {
                _ = try await run.understand("understand-text", direction: .understand, text: Self.thaiText, audio: nil, model: neon, level: nil, rep: rep)
            }
        }

        if wanted("understand-audio") {
            let short = try await run.speak("make-audio-short", text: Self.thaiShortSpeech, rep: 1)
            let long = try await run.speak("make-audio-long", text: Self.thaiLongSpeech, rep: 1)
            let triple = out.appending(path: "audio-triple.wav")
            try WAVFile.repeating(long.url, times: 3, to: triple)
            let clips: [(String, URL, [ReasoningEffort?], Int)] = [
                ("understand-audio-short", short.url, [nil, .low, .medium], 2),
                ("understand-audio-long", long.url, [nil, .low], 2),
                ("understand-audio-triple", triple, [nil, .low], 2),
            ]
            for (name, url, clipLevels, reps) in clips {
                let seconds = try WAVFile.seconds(url)
                for level in clipLevels {
                    for rep in 1...reps {
                        _ = try await run.understand(name, direction: .understand, text: nil, audio: url, audioSeconds: seconds, model: hydrogen, level: level, rep: rep)
                    }
                }
            }
            _ = try await run.understand("understand-audio-long", direction: .understand, text: nil, audio: long.url, audioSeconds: try WAVFile.seconds(long.url), model: neon, level: nil, rep: 1)
        }

        // Real recordings: every .wav in NUAN_COST_CLIPS, understood with no contact or history.
        // Not part of the default run.
        if only.contains("clips"), let dir = env["NUAN_COST_CLIPS"] {
            let files = try FileManager.default.contentsOfDirectory(atPath: dir).filter { $0.hasSuffix(".wav") }.sorted()
            for file in files {
                let url = URL(fileURLWithPath: dir).appending(path: file)
                let name = String(file.dropLast(4))
                let seconds = try WAVFile.seconds(url)
                for (model, level) in [(neon, nil), (hydrogen, nil), (hydrogen, .low)] as [(String, ReasoningEffort?)] {
                    _ = try await run.understand(name, direction: .understand, text: nil, audio: url, audioSeconds: seconds, model: model, level: level, rep: 1, bare: true)
                }
            }
        }

        // Written English lines (a JSON array of strings in NUAN_COST_LINES) through the reply chain as
        // the app runs it today, for a plain contact with no history. Not part of the default run.
        if only.contains("lines"), let path = env["NUAN_COST_LINES"] {
            let lines = try JSONDecoder().decode([String].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
            let plain = Contact(
                id: "c2", name: "Fah", lang: "th", gender: .female, relativeAge: .peer, relationship: "girlfriend",
                defaultRegister: .casual)
            for (i, line) in lines.enumerated() {
                try await run.reply(
                    String(format: "line%02d", i + 1), text: line, model: hydrogen, level: nil, rep: 1, speak: false,
                    contact: plain, history: [])
            }
        }

        if wanted("reply") {
            for level in [nil, .low, .medium] as [ReasoningEffort?] {
                for rep in 1...3 {
                    try await run.reply("reply", text: Self.englishReply, model: hydrogen, level: level, rep: rep, speak: level == nil)
                }
            }
        }
    }

    // MARK: Calls

    struct Run {
        let key: String
        let sink: Sink
        let directory: URL

        func levelName(_ level: ReasoningEffort?) -> String { level?.rawValue ?? "default" }

        /// One Interactions call. Returns the raw response and the time of the attempt that worked.
        func call(_ body: JSONBody) async throws -> (json: [String: Any], raw: Data, ms: Int, attempts: Int) {
            guard case .object(var members) = body else { throw Failure(description: "body is not an object") }
            members.append(("store", .bool(false)))
            let file = directory.appending(path: "request-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: file) }
            try JSONBody.object(members).write(to: file)

            var request = URLRequest(url: GeminiClient.interactionsURL)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "content-type")
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            request.timeoutInterval = 300

            var last = ""
            for attempt in 1...4 {
                let start = ContinuousClock.now
                do {
                    let (data, response) = try await URLSession.shared.upload(for: request, fromFile: file)
                    let elapsed = ContinuousClock.now - start
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    if status == 200, let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                       (json["status"] as? String) == "completed"
                    {
                        return (json, data, Int(elapsed.seconds * 1000), attempt)
                    }
                    last = "HTTP \(status): \(String(decoding: data.prefix(400), as: UTF8.self))"
                    if status != 429 && status < 500 && status != 200 { break }
                } catch {
                    last = "\(error)"
                }
                try await Task.sleep(for: .seconds(Double(attempt) * 5))
            }
            throw Failure(description: last.replacingOccurrences(of: key, with: "[key]"))
        }

        func fill(_ row: inout Row, from json: [String: Any]) {
            guard let usage = json["usage"] as? [String: Any] else { return }
            func modality(_ key: String, _ name: String) -> Int {
                ((usage[key] as? [[String: Any]]) ?? []).filter { ($0["modality"] as? String) == name }
                    .reduce(0) { $0 + (($1["tokens"] as? Int) ?? 0) }
            }
            row.inText = modality("input_tokens_by_modality", "text")
            row.inAudio = modality("input_tokens_by_modality", "audio")
            row.outText = modality("output_tokens_by_modality", "text")
            row.outAudio = modality("output_tokens_by_modality", "audio")
            row.thought = (usage["total_thought_tokens"] as? Int) ?? 0
            row.total = (usage["total_tokens"] as? Int) ?? 0
            // Anything not broken out by modality still shows up in the totals.
            if row.inText + row.inAudio == 0 { row.inText = (usage["total_input_tokens"] as? Int) ?? 0 }
            if row.outText + row.outAudio == 0 { row.outText = (usage["total_output_tokens"] as? Int) ?? 0 }
        }

        /// One structured call; returns the validated value when the output passes validation.
        func structured<T: ModelOutput>(
            _ type: T.Type, scenario: String, stage: String, request: StructuredRequest, model: String, rep: Int,
            audioSeconds: Double? = nil
        ) async throws -> T? {
            let models = GeminiModels(reasoning: model, reasoningSmart: model)
            let result = try await call(GeminiReasoning.body(for: request, models: models))
            var row = Row(scenario: scenario, stage: stage, model: model, level: levelName(request.effort), rep: rep, ms: result.ms)
            row.attempts = result.attempts
            row.audioSeconds = audioSeconds
            fill(&row, from: result.json)
            let response = try JSONDecoder().decode(InteractionResponse.self, from: result.raw)
            let text = response.outputText
            row.outChars = text.count
            var value: T?
            if let json = GeminiReasoning.jsonObjectText(text) { value = try? T.validated(from: json) }
            row.valid = value != nil
            try await sink.write(row, output: text)
            return value
        }

        func understand(
            _ scenario: String, direction: Direction, text: String?, audio: URL?, audioSeconds: Double? = nil,
            model: String, level: ReasoningEffort?, rep: Int, bare: Bool = false, contact: Contact? = LiveCostTests.contact,
            history: [Message] = LiveCostTests.history
        ) async throws -> Intent? {
            let th = try Languages.require("th")
            let en = try Languages.require("en")
            let source = direction == .understand ? th : en
            let target = direction == .understand ? en : th
            let prompt = Prompts.understand(
                direction: direction, settings: LiveCostTests.settings, source: source, owner: en, target: target,
                contact: bare ? nil : contact, history: bare ? [] : history, text: text,
                hasAudio: audio != nil)
            let request = StructuredRequest(
                system: prompt.system, prompt: prompt.prompt,
                audio: audio.map { AudioInput(fileURL: $0, mimeType: "audio/wav") },
                schemaJSON: ModelSchema.intent.compactJSON, effort: level, label: "understand")
            return try await structured(
                Intent.self, scenario: scenario, stage: "understand", request: request, model: model, rep: rep,
                audioSeconds: audioSeconds)
        }

        /// Text to speech; the WAV is kept so it can be used as a voice note.
        func speak(_ scenario: String, text: String, rep: Int, tone: ToneID = .warm) async throws -> (url: URL, seconds: Double) {
            let request = SpeechRequest(
                text: text, style: Tones.ttsStyle(for: tone, register: .casual), voice: Voices.defaultVoice, lang: "th")
            let model = GeminiModels.defaultTTS
            let result = try await call(GeminiSpeech.body(for: request, model: model))
            let response = try JSONDecoder().decode(InteractionResponse.self, from: result.raw)
            guard let audio = response.outputAudio, let bytes = Data(base64Encoded: audio.data, options: .ignoreUnknownCharacters)
            else { throw Failure(description: "speech returned no audio") }
            let wav = try WAV.normalize(bytes, mimeType: audio.mimeType)
            let url = directory.appending(path: "\(scenario)-\(rep).wav")
            try wav.write(to: url)
            let seconds = try WAVFile.seconds(url)
            var row = Row(scenario: scenario, stage: "speech", model: model, level: "-", rep: rep, ms: result.ms)
            row.attempts = result.attempts
            row.audioSeconds = seconds
            row.outChars = text.count
            fill(&row, from: result.json)
            try await sink.write(row, output: nil)
            return (url, seconds)
        }

        /// The reply chain the app runs: understand, write, then back-translation and drift check
        /// (always at low, as in the app) and optionally speech.
        func reply(
            _ scenario: String, text: String, model: String, level: ReasoningEffort?, rep: Int, speak wantSpeech: Bool,
            contact: Contact = LiveCostTests.contact, history: [Message] = LiveCostTests.history
        ) async throws {
            let th = try Languages.require("th")
            let en = try Languages.require("en")
            guard let intent = try await understand(
                scenario, direction: .reply, text: text, audio: nil, model: model, level: level, rep: rep, contact: contact,
                history: history)
            else { return }
            let tone = ToneChoice.auto.resolved(suggested: intent.suggestedTone)
            let register = Register.casual
            let prompt = Prompts.render(
                intent: intent, settings: LiveCostTests.settings, owner: en, target: th, contact: contact,
                history: history, tone: tone, register: register, speakerGender: LiveCostTests.settings.ownerGender)
            guard let draft = try await structured(
                RenderDraft.self, scenario: scenario, stage: "render",
                request: StructuredRequest(
                    system: prompt.system, prompt: prompt.prompt, schemaJSON: ModelSchema.render.compactJSON, effort: level,
                    label: "render"),
                model: model, rep: rep)
            else { return }

            let bt = Prompts.backTranslation(text: draft.text, from: th, to: en, recipientName: contact.name)
            let back = try await structured(
                BackTranslation.self, scenario: scenario, stage: "back-translation(\(levelName(level)))",
                request: StructuredRequest(
                    system: bt.system, prompt: bt.prompt, schemaJSON: ModelSchema.backTranslation.compactJSON, effort: .low,
                    label: "back-translation"),
                model: model, rep: rep)
            if let back {
                let d = Prompts.drift(
                    intent: intent, text: draft.text, backTranslation: back.backTranslation, tone: tone, register: register,
                    owner: en, target: th)
                _ = try await structured(
                    DriftCheck.self, scenario: scenario, stage: "drift(\(levelName(level)))",
                    request: StructuredRequest(
                        system: d.system, prompt: d.prompt, schemaJSON: ModelSchema.drift.compactJSON, effort: .low,
                        label: "drift-check"),
                    model: model, rep: rep)
            }
            if wantSpeech {
                let spoken = Languages.prepareSpeechText(draft.textForSpeech.isEmpty ? draft.text : draft.textForSpeech, for: th)
                _ = try await speak("reply-speech", text: spoken.isEmpty ? draft.text : spoken, rep: rep, tone: tone)
            }
        }
    }
}

/// Minimal helpers for the canonical 44-byte-header WAV files `WAV.normalize` produces.
private enum WAVFile {
    static func parts(_ url: URL) throws -> (header: Data, samples: Data, bytesPerSecond: Int) {
        let data = try Data(contentsOf: url)
        guard data.count > 44, data.starts(with: Data("RIFF".utf8)) else {
            throw LiveCostTests.Failure(description: "not a canonical WAV file")
        }
        let rate = data.subdata(in: 28..<32).withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
        return (data.prefix(44), data.dropFirst(44), rate)
    }

    static func seconds(_ url: URL) throws -> Double {
        let p = try parts(url)
        return Double(p.samples.count) / Double(p.bytesPerSecond)
    }

    static func repeating(_ url: URL, times: Int, to destination: URL) throws {
        let p = try parts(url)
        var samples = Data()
        for _ in 0..<times { samples.append(p.samples) }
        let rate = p.header.subdata(in: 24..<28).withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
        try WAV.wrapPCM16(samples, sampleRate: rate, channels: 1).write(to: destination)
    }
}
