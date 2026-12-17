import SwiftUI

/// Both tool pages edit the coordinator's live preferences, including the
/// context and memory used when Dictation drafts a reply.
struct CompactContextSettings: View {
    let sharedWith: MainPage
    @EnvironmentObject private var coordinator: AutocompleteCoordinator

    var body: some View {
        VStack(spacing: DS.Spacing.small) {
            HStack(spacing: DS.Spacing.medium) {
                Text("Context & style")
                    .font(.body.weight(.medium))
                    .foregroundStyle(Color.primary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Style profile", systemImage: "text.book.closed") {
                    MainNavigation.shared.select(.writing)
                }
                .accessibilityIdentifier("shared-setting-writing")
                Divider().frame(height: 14)
                Button {
                    MainNavigation.shared.select(sharedWith)
                } label: {
                    HStack(spacing: DS.Spacing.xSmall) {
                        Image(systemName: "link")
                        Text("Shared with \(sharedWith.title)")
                        Image(systemName: "chevron.right").font(.caption)
                    }
                }
                .accessibilityIdentifier("shared-context-\(sharedWith.rawValue)")
            }
            .font(.callout)
            .buttonStyle(.plain)
            .foregroundStyle(DS.Compact.accent)

            VStack(spacing: 0) {
                DSToggleRow(
                    title: "Screen context",
                    detail: "Use words near the cursor for suggestions and dictation.",
                    isOn: $coordinator.screenContextEnabled
                )
                .frame(minHeight: 48)
                Divider()
                DSToggleRow(
                    title: "Conversation awareness",
                    detail: "Use the visible thread for suggestions and replies.",
                    isOn: $coordinator.conversationContextEnabled,
                    disabled: !coordinator.screenContextEnabled
                )
                .frame(minHeight: 48)
                Divider()
                DSToggleRow(
                    title: "Learn my style",
                    detail: "Save accepted suggestions on this Mac to guide writing.",
                    isOn: $coordinator.memoryEnabled
                )
                .frame(minHeight: 48)
            }
            .padding(.horizontal, DS.Spacing.large)
            .compactSurface()
        }
    }
}
