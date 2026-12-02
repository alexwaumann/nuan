import Foundation
import Observation
import TranslateCore
import TranslatePipeline
import TranslateStore
import TranslateUI

/// One message, live from the database (`observeMessage`), plus the actions of its screen.
@MainActor
@Observable
final class MessageModel {
    let messageId: String
    private(set) var snapshot: MessageSnapshot?
    /// The message is gone (deleted here or in the other process).
    private(set) var missing = false
    private(set) var loadError: String?
    /// Local files per render id.
    private(set) var media: [String: RenderMedia] = [:]
    /// The source recording: its file, or why it can't be played.
    private(set) var source: SourceAudio = .none

    enum SourceAudio: Equatable {
        case none
        case file(URL)
        case unplayable
        case gone
    }

    // Action state.
    var actionError: String?
    private(set) var rereadRequested = false
    private(set) var retrying = false
    private(set) var renderRequested = false
    var intentChanged = false

    init(messageId: String) {
        self.messageId = messageId
    }

    var message: Message? { snapshot?.message }

    var working: Bool {
        guard let m = message else { return false }
        return m.status != .ready && m.status != .failed
    }

    /// A render is waiting or running (the job holds `pendingRenderJSON`), or was just asked for.
    var renderPending: Bool {
        guard let s = snapshot else { return false }
        let readyError = s.message.status == .ready ? s.message.error : nil
        return (s.renderPending && readyError == nil) || renderRequested
    }

    /// Renders, newest first.
    var sortedRenders: [Render] {
        (message?.renders ?? []).sorted { $0.createdAt > $1.createdAt }
    }

    // MARK: Observation

    func observe(_ env: AppEnvironment) async {
        do {
            for try await snap in env.database.observeMessage(messageId) {
                apply(snap, env: env)
            }
        } catch {
            loadError = userMessage(error)
        }
    }

    private func apply(_ snap: MessageSnapshot?, env: AppEnvironment) {
        guard let snap else {
            snapshot = nil
            missing = true
            return
        }
        let before = snapshot?.message
        snapshot = snap
        missing = false
        let m = snap.message
        let settled = m.status == .ready || m.status == .failed
        if settled {
            rereadRequested = false
            retrying = false
        }
        if renderRequested, !snap.renderPending, settled { renderRequested = false }
        if let before, m.renders.count > before.renders.count { intentChanged = false }
        refreshMedia(m, env: env)
    }

    private func refreshMedia(_ m: Message, env: AppEnvironment) {
        var next: [String: RenderMedia] = [:]
        let pipeline = env.pipeline
        let missing = AudioPlayerModel.missingMessage
        for r in m.renders {
            let audio = r.audioMediaId.flatMap { try? env.media.resolve($0) }?.url
            var card: URL?
            var make: (@Sendable () async throws -> URL)?
            switch (try? env.media.cardState(for: r)) ?? .none {
            case .present(let c): card = c.url
            case .missing:
                make = {
                    guard let rebuilt = try await pipeline.rebuildCardIfMissing(r) else {
                        throw PipelineError(.gone, missing)
                    }
                    return rebuilt.url
                }
            case .none: break
            }
            next[r.id] = RenderMedia(audioURL: audio, videoCardURL: card, makeVideoCard: make)
        }
        media = next

        if let id = m.audioMediaId {
            if let file = try? env.media.resolve(id) {
                let ext = file.url.pathExtension.lowercased()
                source = ["ogg", "oga", "opus"].contains(ext) ? .unplayable : .file(file.url)
            } else {
                source = .gone
            }
        } else {
            source = .none
        }
    }

    // MARK: Actions

    /// "Try again" (stage 1 again) or "Re-read with stronger model".
    func reunderstand(_ env: AppEnvironment, smart: Bool) async {
        actionError = nil
        if smart { rereadRequested = true } else { retrying = true }
        do {
            try await env.pipeline.reunderstand(messageId, smart: smart)
            if message?.direction == .reply { intentChanged = true }
        } catch {
            actionError = userMessage(error)
            rereadRequested = false
            retrying = false
        }
    }

    /// "Try again" for a render the server could not be reached for (the request and its job
    /// are kept on the message).
    func retryRender(_ env: AppEnvironment) async {
        actionError = nil
        retrying = true
        do {
            try await env.pipeline.retry(messageId)
        } catch {
            actionError = userMessage(error)
            retrying = false
        }
    }

    /// Saves an intent edit; returns whether it worked (the editor keeps the draft otherwise).
    func saveIntent(_ env: AppEnvironment, _ patch: IntentPatch) -> Bool {
        do {
            try env.pipeline.patchIntent(messageId, patch)
            if message?.direction == .reply { intentChanged = true }
            actionError = nil
            return true
        } catch {
            actionError = userMessage(error)
            return false
        }
    }

    func requestRender(_ env: AppEnvironment, values: ReplyDefaults, smart: Bool) async {
        guard let m = message else { return }
        actionError = nil
        renderRequested = true
        do {
            try await env.pipeline.requestRender(
                messageId,
                RenderRequest(
                    targetLang: m.targetLang, tone: values.tone, register: values.register, wantAudio: values.wantAudio,
                    smart: smart))
        } catch {
            renderRequested = false
            actionError = userMessage(error)
        }
    }

    func delete(_ env: AppEnvironment) async -> Bool {
        do {
            try await env.pipeline.deleteMessage(messageId)
            return true
        } catch {
            actionError = userMessage(error)
            return false
        }
    }

    var isRereading: Bool { rereadRequested && (working || snapshot == nil) }
    var isRetrying: Bool { retrying }
}
