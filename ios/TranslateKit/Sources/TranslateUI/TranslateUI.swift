import SwiftUI
import TranslateCore

// TranslateUI: SwiftUI views shared by the app and the share extension (ios/PLAN.md, WP6a).
// Views take plain values and closures; they never reach for a store or the pipeline.

public enum TranslateUIModule {
    public static let name = "TranslateUI"
    public static let dependsOn = [TranslateCoreModule.name]
}

/// Temporary root shown by the app and the share extension until their real screens exist (WP6b, WP7).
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
    ScaffoldPlaceholderView(title: "Between")
}
