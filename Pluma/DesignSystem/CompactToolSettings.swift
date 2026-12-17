import SwiftUI

struct CompactWritingLink: View {
    var body: some View {
        Button {
            MainNavigation.shared.select(.writing)
        } label: {
            HStack(spacing: DS.Spacing.small) {
                Label("Writing & style", systemImage: "pencil.line").fontWeight(.medium)
                Spacer()
                Text("Shared by Autocomplete and Dictation")
                    .font(.callout).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.caption)
            }
            .padding(.horizontal, DS.Spacing.large)
            .frame(minHeight: 40)
            .compactSurface()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(DS.Compact.accent)
        .accessibilityIdentifier("shared-setting-writing")
    }
}

struct CompactWritingSettings: View {
    @EnvironmentObject private var coordinator: AutocompleteCoordinator

    var body: some View {
        VStack(spacing: 0) {
            DSToggleRow(
                title: "Screen context",
                detail: "Use nearby text for Autocomplete and Dictation.",
                isOn: $coordinator.screenContextEnabled
            )
            .frame(minHeight: 48)
            .accessibilityIdentifier("compact-screen-context")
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
            Divider()
            DSSettingRow("Spelling engine", detail: "Used when Correct misspellings is on in Autocomplete.") {
                Picker("Spelling engine", selection: $coordinator.spellCorrectionEngine) {
                    Text("Apple Intelligence").tag(SpellCorrectionEngine.appleIntelligence)
                    Text("Mac dictionary").tag(SpellCorrectionEngine.dictionary)
                }
                .labelsHidden()
                .frame(width: DS.Control.providerWidth)
                .accessibilityIdentifier("compact-spelling-engine")
            }
            .frame(minHeight: 48)
            Divider()
        }
    }
}

struct TapDurationControl: View {
    @EnvironmentObject private var caps: CapsLockExpander

    var body: some View {
        DSSettingRow("Maximum tap duration", detail: "A longer press counts as a hold.") {
            Stepper(value: Binding(
                get: { Int((caps.tapThreshold * 1_000).rounded()) },
                set: { caps.setTapThreshold(Double($0) / 1_000) }
            ), in: 150...600, step: 25) {
                Text("\(Int((caps.tapThreshold * 1_000).rounded())) ms").monospacedDigit()
            }
            .fixedSize()
            .accessibilityLabel("Maximum tap duration")
            .accessibilityIdentifier("caps-tap-duration")
            Button("Reset") { caps.setTapThreshold(CapsLockStateMachine.defaultTapThreshold) }
                .controlSize(.small)
                .disabled(caps.tapThreshold == CapsLockStateMachine.defaultTapThreshold)
        }
        .frame(minHeight: 48)
        .help("Applies when Caps Lock shortcuts and Tap for Caps Lock are on. Default is 300 ms.")
    }
}

/// Record through the original controllers so edits here immediately match each tool.
struct ShortcutSettings: View {
    @EnvironmentObject private var rewrite: SelectionRewriteController
    @EnvironmentObject private var clipboard: ClipboardRewriteController
    @EnvironmentObject private var dictation: DictationController
    @EnvironmentObject private var reader: ReaderController
    @ObservedObject private var history = ClipboardHistoryController.shared
    @State private var recording: Preferences.ShortcutOccupant?

    var body: some View {
        VStack(spacing: 0) {
            row(.rewrite, rewrite.shortcut, rewrite.shortcutConflict, rewrite.recordShortcut)
            Divider()
            row(.clipboard, clipboard.shortcut, clipboard.shortcutConflict, clipboard.recordShortcut)
            Divider()
            row(.dictation, dictation.shortcut, dictation.shortcutConflict, dictation.recordShortcut)
            Divider()
            row(.draftReply, dictation.draftShortcut, dictation.draftShortcutConflict, dictation.recordDraftShortcut)
            Divider()
            row(.reader, reader.shortcut, reader.shortcutConflict, reader.recordShortcut)
            Divider()
            row(.clipboardHistory, history.shortcut, history.shortcutConflict, history.recordShortcut)
        }
        .padding(.vertical, DS.Spacing.xSmall)
    }

    private func row(
        _ slot: Preferences.ShortcutOccupant, _ shortcut: GlobalShortcut,
        _ conflict: String?, _ record: @escaping (GlobalShortcut) -> Void
    ) -> some View {
        let active = recording == slot
        return VStack(alignment: .leading, spacing: DS.Spacing.xSmall) {
            DSSettingRow(slot.rawValue, detail: active ? "Press a shortcut or Esc to cancel." : nil) {
                ShortcutRecorderView(shortcut: shortcut, isRecording: Binding(
                    get: { recording == slot },
                    set: { isRecording in
                        if isRecording { recording = slot }
                        else if recording == slot { recording = nil }
                    }
                ), onRecord: record)
                .disabled(recording != nil && !active)
                .accessibilityIdentifier("keyboard-\(slot)")
            }
            .frame(minHeight: 37)
            if let conflict, !active {
                Label(conflict, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
                    .padding(.bottom, DS.Spacing.small)
            }
        }
    }
}
