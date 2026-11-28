import SwiftUI

/// An error with an optional retry button (web ErrorBox.tsx).
public struct ErrorBanner: View {
    private let message: String
    private let retryLabel: String
    private let busy: Bool
    private let onRetry: (() -> Void)?

    /// - Parameters:
    ///   - retryLabel: "Try again" unless the action needs another word ("Retrying…", "Reconnect").
    ///   - busy: Disables the retry button while the retry runs.
    public init(_ message: String, retryLabel: String = "Try again", busy: Bool = false, onRetry: (() -> Void)? = nil) {
        self.message = message
        self.retryLabel = retryLabel
        self.busy = busy
        self.onRetry = onRetry
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label {
                Text(message)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }
            if let onRetry {
                Button(retryLabel, action: onRetry)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(busy)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.12), in: .rect(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.red.opacity(0.25))
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isStaticText)
    }
}

#Preview("Error banners") {
    VStack(spacing: 16) {
        ErrorBanner("Something went wrong while processing this message.") {}
        ErrorBanner("Your Gemini API key was rejected. Update it in Settings.")
        ErrorBanner("No internet connection. The message is saved; it will finish when you open Between.", retryLabel: "Retrying…", busy: true) {}
    }
    .padding()
}
