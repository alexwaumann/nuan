import TranslateCore
import TranslateGemini
import TranslateMedia
import TranslateStore

// TranslatePipeline: the message pipeline (ingest -> understand -> render), the job runner with
// cross-process leases, recovery, the user actions the UI calls, fake providers for tests/previews,
// and the `AppEnvironment` factory used by the app and the share extension. See ios/PLAN.md
// ("Jobs, suspension, recovery").

public enum TranslatePipelineModule {
    public static let name = "TranslatePipeline"
    public static let dependsOn = [
        TranslateCoreModule.name, TranslateGeminiModule.name, TranslateStoreModule.name, TranslateMediaModule.name,
    ]
}
