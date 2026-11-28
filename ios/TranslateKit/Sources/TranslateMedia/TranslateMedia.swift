import TranslateCore

/// Module marker (still referenced by the placeholder Pipeline/UI modules from WP0).
public enum TranslateMediaModule {
    public static let name = "TranslateMedia"
    public static let dependsOn = [TranslateCoreModule.name]
}
