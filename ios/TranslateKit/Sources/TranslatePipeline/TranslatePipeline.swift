@_exported import TranslateServerClient
import TranslateCore
import TranslateMedia
import TranslateStore

// TranslatePipeline: the message pipeline (ingest on the phone, then understand and render as
// jobs on Nuan's server), the job runner with cross-process leases, recovery and re-attaching to
// server jobs, the user actions the UI calls, an in-process stand-in for the server
// (`LocalNuanService`) for tests, previews and the app's fake-provider mode, and the
// `AppEnvironment` factory used by the app and the share extension.

public enum TranslatePipelineModule {
    public static let name = "TranslatePipeline"
    public static let dependsOn = [
        TranslateCoreModule.name, TranslateStoreModule.name, TranslateMediaModule.name,
    ]
}
