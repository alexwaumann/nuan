import Foundation

/// One step in the staged progress list (web/src/lib/progress.ts).
public struct Stage: Sendable, Codable, Hashable {
    public enum Key: String, Sendable, Codable, CaseIterable, Hashable {
        case received
        case extractingAudio = "extracting_audio"
        case understanding
        case rendering
    }

    public enum State: String, Sendable, Codable, CaseIterable, Hashable {
        case done, active, todo, failed
    }

    public var key: Key
    public var label: String
    public var state: State

    public init(key: Key, label: String, state: State) {
        self.key = key
        self.label = label
        self.state = state
    }
}

public enum Progress {
    /// Longest the UI keeps watching a ready reply for its automatic first render before giving up.
    public static let autoRenderWait: TimeInterval = 120

    /// A reply that finished stage 1 with no render yet and will be rendered automatically.
    public static func awaitingAutoRender(_ m: Message, confirmIntentFirst: Bool) -> Bool {
        m.direction == .reply && m.status == .ready && m.renders.isEmpty && !confirmIntentFirst && !m.intentEdited
    }

    /// Whether nothing more will change without the user doing something.
    public static func isSettled(_ m: Message, confirmIntentFirst: Bool, waitedForRender: TimeInterval = 0) -> Bool {
        if m.status == .failed { return true }
        if m.status != .ready { return false }
        if awaitingAutoRender(m, confirmIntentFirst: confirmIntentFirst) { return waitedForRender > autoRenderWait }
        return true
    }

    /// The staged progress list shown while a message is being processed.
    public static func stages(for m: Message, renderPending: Bool) -> [Stage] {
        stages(
            direction: m.direction, inputKind: m.inputKind, status: m.status, hasIntent: m.intent != nil,
            hasRenders: !m.renders.isEmpty, hasAudioMedia: m.audioMediaId != nil, renderPending: renderPending)
    }

    /// `stages(for:renderPending:)` from just the fields it reads.
    public static func stages(
        direction: Direction,
        inputKind: InputKind,
        status: MessageStatus,
        hasIntent: Bool,
        hasRenders: Bool,
        hasAudioMedia: Bool,
        renderPending: Bool
    ) -> [Stage] {
        let order: [MessageStatus] = [.queued, .extractingAudio, .understanding, .ready]
        func index(_ s: MessageStatus) -> Int { order.firstIndex(of: s) ?? -1 }
        let hasMedia = inputKind != .text
        let reply = direction == .reply
        let idx = index(status)
        let failed = status == .failed

        var stages = [Stage(key: .received, label: hasMedia ? "Uploaded" : "Received", state: .done)]
        if hasMedia { stages.append(Stage(key: .extractingAudio, label: "Extracting audio", state: .todo)) }
        stages.append(Stage(key: .understanding, label: reply ? "Working out what you mean" : "Understanding", state: .todo))
        if reply { stages.append(Stage(key: .rendering, label: "Writing it in their language", state: .todo)) }

        for i in stages.indices {
            switch stages[i].key {
            case .received:
                continue
            case .rendering:
                if hasRenders {
                    stages[i].state = .done
                } else if status == .ready {
                    stages[i].state = renderPending ? .active : .todo
                }
            case .extractingAudio, .understanding:
                if failed { continue }
                let stageIdx = index(stages[i].key == .extractingAudio ? .extractingAudio : .understanding)
                if idx > stageIdx {
                    stages[i].state = .done
                } else if idx == stageIdx {
                    stages[i].state = .active
                }
            }
        }

        if failed {
            // The first unfinished stage failed; without finer info, the furthest one with no output.
            let target = stages.firstIndex { $0.key == (hasIntent ? .rendering : .understanding) }
            if hasMedia && !hasAudioMedia && !hasIntent {
                if let ex = stages.firstIndex(where: { $0.key == .extractingAudio }) { stages[ex].state = .failed }
            } else if let target {
                stages[target].state = .failed
                for i in 0..<target { stages[i].state = .done }
            }
        }
        return stages
    }
}
