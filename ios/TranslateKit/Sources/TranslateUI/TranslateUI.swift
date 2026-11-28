import SwiftUI
import TranslateCore

// TranslateUI: SwiftUI views shared by the app and the share extension.
// Views take plain values and closures; they never reach for a store or the pipeline.

public enum TranslateUIModule {
    public static let name = "TranslateUI"
    public static let dependsOn = [TranslateCoreModule.name]
}

/// A titled "Coming soon" placeholder screen. Neither the app nor the share extension shows it.
public struct ScaffoldPlaceholderView: View {
    private let title: String

    public init(title: String) {
        self.title = title
    }

    public var body: some View {
        ContentUnavailableView(title, systemImage: "bubble.left.and.text.bubble.right", description: Text("Coming soon."))
    }
}

#Preview {
    ScaffoldPlaceholderView(title: "Nuan")
}
