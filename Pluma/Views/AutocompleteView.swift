import SwiftUI

struct AutocompleteView: View {
    @EnvironmentObject private var coordinator: AutocompleteCoordinator
    @Environment(\.compactWindow) private var compact
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    var body: some View {
        DSFeaturePage(
            .autocomplete,
            subtitle: "Choose how suggestions appear as you type."
        ) {
            if compact {
                compactControls
                Text("Preview").font(.body.weight(.medium))
                CompactSuggestionPreview(inline: coordinator.inlineSuggestions)
                CompactOptions("Directives") { directives }
            } else {
                heroCard
                directives
                suggestionAppearance
                DSSharedSettingLink(
                    title: "Screen context and style",
                    value: sharedSettingsSummary,
                    systemImage: "brain",
                    destination: .writing
                )
                .dsCard()
            }

            DSPageFootnote(
                text: compact
                    ? "Manage saved phrases and spelling corrections in Settings → Privacy & permissions → Processing and stored data."
                    : "Manage saved phrases and spelling corrections in Settings → Privacy."
            )
        }
    }

    private var compactControls: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.medium) {
            CompactTitle(page: .autocomplete, shortcut: "Tab", enabled: $coordinator.isEnabled,
                         disabled: !coordinator.isPermissionGranted)
            if !coordinator.isPermissionGranted {
                Button("Grant Accessibility access…") { coordinator.requestPermission() }
            } else if coordinator.activity == .unavailable {
                DSStatusRow(color: statusColor, text: statusText)
            }
            VStack(spacing: 0) {
                DSSettingRow("Suggestion style") {
                    Picker("Suggestion style", selection: $coordinator.inlineSuggestions) {
                        Text("Popup").tag(false)
                        Text("Inline").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: DS.Control.providerWidth)
                }
                .frame(minHeight: 46)
                Divider()
                DSToggleRow(
                    title: "Correct misspellings",
                    isOn: $coordinator.spellCorrectionEnabled,
                    disabled: !coordinator.isPermissionGranted
                )
                .frame(minHeight: 39)
                Divider()
                DSToggleRow(
                    title: "Remember corrections",
                    isOn: $coordinator.spellMemoryEnabled,
                    disabled: !coordinator.isPermissionGranted || !coordinator.spellCorrectionEnabled
                )
                .frame(minHeight: 39)
                .help("Keep accepted spelling fixes on this Mac.")
            }
            .padding(.horizontal, DS.Spacing.large)
            .compactSurface()

            CompactWritingEngine(page: .autocomplete)
            CompactWritingLink()
        }
    }

    private var directives: some View {
        DSSection(
            "Directives",
            detail: "Stack directives to shape suggestions. They apply in order."
        ) {
            LazyVGrid(columns: columns, spacing: DS.Spacing.medium) {
                ForEach(CompletionDirective.allCases) { directive in
                    RecipeActionCard(
                        title: directive.title,
                        subtitle: directive.shortDescription,
                        symbolName: directive.symbolName,
                        tint: DS.Feature.autocomplete.color,
                        eyebrow: "As you type",
                        stepNumber: coordinator.directiveChain
                            .firstIndex(of: directive).map { $0 + 1 }
                    ) {
                        coordinator.toggleDirective(directive)
                    }
                }
            }

            if !coordinator.directiveChain.isEmpty {
                directiveStrip
            }
        }
    }

    private var suggestionAppearance: some View {
        DSSection("Suggestion appearance") {
            VStack(spacing: 0) {
                DSToggleRow(
                    title: "Correct misspellings",
                    detail: "Offer a fix for misspelled words before suggesting what comes next. Tab replaces the word.",
                    isOn: $coordinator.spellCorrectionEnabled,
                    disabled: !coordinator.isPermissionGranted
                )

                if coordinator.spellCorrectionEnabled {
                    DSRowDivider()
                    DSToggleRow(
                        title: "Remember corrections",
                        detail: "Store accepted fixes locally so repeats are instant. Clear anytime in Settings → Privacy.",
                        isOn: $coordinator.spellMemoryEnabled,
                        disabled: !coordinator.isPermissionGranted
                    )
                }

                DSRowDivider()
                DSToggleRow(
                    title: "Draw suggestions in the line",
                    detail: "Show gray text at the caret. Turn this off to see the suggested words and shortcuts together in the bottom popup.",
                    isOn: $coordinator.inlineSuggestions,
                    disabled: !coordinator.isPermissionGranted
                )
            }
            .animation(DS.Motion.reveal(reduceMotion: reduceMotion), value: coordinator.spellCorrectionEnabled)
            .dsCard()
        }
    }

    private var directiveStrip: some View {
        DSPipelineStrip(eyebrowTrigger: nil) {
            ForEach(
                Array(coordinator.directiveChain.enumerated()), id: \.element
            ) { index, directive in
                if index > 0 {
                    DSPipelineConnector()
                }

                DSPipelineStep(
                    title: directive.title,
                    number: index + 1,
                    tint: DS.Feature.autocomplete.color,
                    moveLeft: index > 0
                        ? { coordinator.moveDirective(directive, offset: -1) }
                        : nil,
                    moveRight: index < coordinator.directiveChain.count - 1
                        ? { coordinator.moveDirective(directive, offset: 1) }
                        : nil
                ) {
                    coordinator.removeDirective(directive)
                }
            }
        }
    }

    private var heroCard: some View {
        DSFeatureHero(
            systemImage: "character.cursor.ibeam",
            tint: DS.Feature.autocomplete.color,
            title: "Suggestions at the caret",
            detail: "Tab takes the next word, Shift-Tab takes it all, Escape dismisses. Suggestions pause while pluma's window is frontmost.",
            isOn: $coordinator.isEnabled,
            toggleLabel: FeatureDefinition.autocomplete.name,
            toggleDisabled: !coordinator.isPermissionGranted,
            statusColor: statusColor,
            statusText: statusText,
            notice: coordinator.isPermissionGranted ? nil : DSNoticeRow(
                systemImage: "hand.raised",
                tint: .orange,
                text: "Autocomplete needs Accessibility access to read the field you're typing in.",
                actionTitle: "Grant Accessibility Access…"
            ) {
                coordinator.requestPermission()
            }
        )
    }

    private var statusColor: Color {
        switch coordinator.activity {
        case .off: .gray
        case .needsPermission, .unavailable: .orange
        case .watching: .green
        case .suggesting: .green
        }
    }

    private var statusText: String {
        switch coordinator.activity {
        case .off:
            "Autocomplete is off"
        case .needsPermission:
            "Needs Accessibility access to read the field you're typing in"
        case .unavailable:
            "Tab to accept is unavailable. Check Accessibility access and retry."
        case .watching:
            "Watching for a text field"
        case .suggesting:
            "Suggestion showing"
        }
    }

    private var sharedSettingsSummary: String {
        var parts: [String] = []
        parts.append(coordinator.screenContextEnabled ? "Screen context on" : "Screen context off")
        parts.append(coordinator.memoryEnabled ? "Style learning on" : "Style learning off")
        return parts.joined(separator: " · ")
    }
}

/// A local sample. Preview clicks never synthesize input into another app.
struct SuggestionSample {
    private static let words = ["after", "the", "meeting."]
    private(set) var accepted = 0
    var text: String { (["I’ll send the notes"] + Self.words.prefix(accepted)).joined(separator: " ") }
    var suggestion: String { Self.words.dropFirst(accepted).joined(separator: " ") }
    mutating func accept(all: Bool) {
        accepted = all ? Self.words.count : min(accepted + 1, Self.words.count)
    }
}

private struct CompactSuggestionPreview: View {
    let inline: Bool
    @State private var sample = SuggestionSample()

    var body: some View {
        HStack(spacing: DS.Spacing.small) {
            HStack(spacing: 0) {
                Text(sample.text)
                Rectangle().fill(DS.Compact.accent).frame(width: 2, height: 16)
                if inline && !sample.suggestion.isEmpty {
                    Text(" " + sample.suggestion).foregroundStyle(.secondary)
                }
            }
            .font(.body)
            Spacer(minLength: 0)
            if !sample.suggestion.isEmpty {
                HStack(spacing: DS.Spacing.small) {
                    Image(systemName: "sparkles").foregroundStyle(DS.Compact.accent)
                    if !inline { Text(sample.suggestion).foregroundStyle(DS.Compact.accent) }
                    Button { sample.accept(all: false) } label: {
                        Text("**Tab**  Word")
                    }
                    .accessibilityLabel("Accept word")
                    .accessibilityIdentifier("sample-word")
                    Divider().frame(height: 15)
                    Button { sample.accept(all: true) } label: {
                        Text("**⇧ Tab**  All")
                    }
                    .accessibilityLabel("Accept all")
                    .accessibilityIdentifier("sample-all")
                }
                .buttonStyle(.plain)
                .font(.callout)
                .fixedSize()
                .padding(.horizontal, DS.Spacing.medium).padding(.vertical, DS.Spacing.small)
                .background(DS.Compact.background, in: Capsule())
                .overlay(Capsule().strokeBorder(DS.Compact.border))
            }
            if sample.accepted > 0 {
                Button { sample = SuggestionSample() } label: {
                    Image(systemName: "arrow.counterclockwise")
                }
                .buttonStyle(.plain).foregroundStyle(DS.Compact.accent)
                .accessibilityLabel("Replay")
                .accessibilityIdentifier("sample-replay")
                .help("Replay")
            }
        }
        .padding(.horizontal, DS.Spacing.medium)
        .frame(maxWidth: .infinity, minHeight: 62)
        .compactSurface()
        .onChange(of: inline) { sample = SuggestionSample() }
    }
}
