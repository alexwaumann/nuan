import SwiftUI
import TranslateUI

/// Onboarding until there is a key, then the four tabs.
struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.phase {
        case .starting:
            ProgressView()
        case .unavailable(let message):
            ContentUnavailableView {
                Label("Nuan can't open its storage", systemImage: "externaldrive.badge.exclamationmark")
            } description: {
                Text(message)
            }
        case .onboarding:
            OnboardingView()
        case .ready:
            MainTabs()
        }
    }
}

struct MainTabs: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.selectedTab) {
            Tab("New", systemImage: "square.and.pencil", value: AppTab.new) {
                NavigationStack(path: $model.newPath) {
                    ComposeView()
                        .navigationDestination(for: Route.self, destination: destination)
                }
            }
            .accessibilityIdentifier("tab.new")
            Tab("History", systemImage: "clock.arrow.circlepath", value: AppTab.history) {
                NavigationStack(path: $model.historyPath) {
                    HistoryView()
                        .navigationDestination(for: Route.self, destination: destination)
                }
            }
            .accessibilityIdentifier("tab.history")
            Tab("People", systemImage: "person.2", value: AppTab.people) {
                NavigationStack {
                    PeopleView()
                }
            }
            .accessibilityIdentifier("tab.people")
            Tab("Settings", systemImage: "gearshape", value: AppTab.settings) {
                NavigationStack {
                    SettingsView()
                }
            }
            .accessibilityIdentifier("tab.settings")
        }
    }

    @ViewBuilder
    private func destination(_ route: Route) -> some View {
        switch route {
        case .message(let id):
            MessageScreen(messageId: id)
        case .live(let contactId):
            LiveStartView(initialContactId: contactId)
        case .liveConversation(let id):
            LiveConversationScreen(conversationId: id)
        }
    }
}
