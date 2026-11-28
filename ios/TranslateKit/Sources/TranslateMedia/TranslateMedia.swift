import TranslateCore

/// Module marker: the module's name and what it depends on (TranslatePipeline's marker lists it).
public enum TranslateMediaModule {
    public static let name = "TranslateMedia"
    public static let dependsOn = [TranslateCoreModule.name]
}
