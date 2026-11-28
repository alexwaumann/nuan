import Foundation
import GRDB
import TranslateCore

// Observation for the UI. Each method returns a GRDB `AsyncValueObservation`: it yields the
// current value first, then a fresh value after every change that affects it, whether committed in
// this process or (via the Darwin ping, see `AppDatabase`) by the other one. Duplicates are
// removed. Iterate it in a `.task {}`; cancelling the task stops the observation.

extension AppDatabase {
    /// Any GRDB value observation, delivered on the cooperative thread pool.
    public func observe<Value: Sendable & Equatable>(
        _ fetch: @escaping @Sendable (Database) throws -> Value
    ) -> AsyncValueObservation<Value> {
        ValueObservation.tracking(fetch).removeDuplicates().values(in: writer)
    }

    /// One message with its renders and job state; nil once it is deleted.
    public func observeMessage(_ id: String) -> AsyncValueObservation<MessageSnapshot?> {
        observe { try MessageRepository.fetchSnapshot($0, id: id) }
    }

    /// The first page of history (newest first), optionally for one person. For further pages use
    /// `messages.list(..., before:)`; observe a larger `limit` to keep them live.
    public func observeHistory(contactId: String? = nil, limit: Int = 50) -> AsyncValueObservation<[Message]> {
        observe { try MessageRepository.fetchList($0, contactId: contactId, limit: limit, before: nil) }
    }

    /// All contacts, oldest first.
    public func observeContacts() -> AsyncValueObservation<[Contact]> {
        observe(ContactRepository.fetchAll)
    }

    /// The settings (defaults when unset or unreadable).
    public func observeSettings() -> AsyncValueObservation<Settings> {
        observe(SettingsRepository.fetch)
    }

    /// The Gemini model overrides.
    public func observeModelOverrides() -> AsyncValueObservation<ModelOverrides> {
        observe(ModelOverridesRepository.fetch)
    }

    /// The voice provider, ElevenLabs voice and model.
    public func observeVoicePreferences() -> AsyncValueObservation<VoicePreferences> {
        observe(VoicePreferencesRepository.fetch)
    }
}
