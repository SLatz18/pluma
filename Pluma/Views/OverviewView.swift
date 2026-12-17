import SwiftUI

struct OverviewView: View {
    @Binding var selection: MainPage?

    @EnvironmentObject private var model: RewriteViewModel
    @EnvironmentObject private var autocomplete: AutocompleteCoordinator
    @EnvironmentObject private var dictation: DictationController
    @State private var inputName = "System default"
    @EnvironmentObject private var reader: ReaderController

    @Environment(\.compactWindow) private var compact
    @EnvironmentObject private var selectionRewrite: SelectionRewriteController

    var body: some View {
        DSPage(
            title: "Overview",
            subtitle: "Features, permissions, and readiness at a glance.",
            eyebrow: "pluma"
        ) {
            PermissionSetupSection()

            if compact {
                compactOverview
            } else {
                DSSection(
                    "Features",
                    detail: "Open a feature to use or configure it. Shared writing and privacy choices live in Settings."
                ) {
                    ForEach(FeatureDefinition.all) { feature in
                        featureCard(feature)
                    }
                }

                DSSection("Shared configuration") {
                    VStack(spacing: 0) {
                        DSSharedSettingLink(
                            title: "AI engines and models",
                            value: model.provider.title,
                            systemImage: "brain",
                            destination: .ai,
                            focus: .aiWriting
                        )
                        DSRowDivider()
                        DSSharedSettingLink(
                            title: "Privacy and stored data",
                            value: privacySummary,
                            systemImage: "hand.raised",
                            destination: .privacy
                        )
                    }
                    .dsCard()
                }
            }
        }
        .accessibilityIdentifier("overview-page")
        .onAppear { PermissionCenter.shared.beginPolling() }
        .onDisappear { PermissionCenter.shared.endPolling() }
        .task {
            await model.refreshStatus()
        }
    }

    private func featureCard(_ feature: FeatureDefinition) -> some View {
        Button {
            selection = MainPage(feature.id)
        } label: {
            HStack(alignment: .top, spacing: DS.Spacing.large) {
                DSIconTile(systemImage: feature.symbolName, tint: feature.tint.color)

                VStack(alignment: .leading, spacing: DS.Spacing.small) {
                    HStack {
                        Text(feature.name)
                            .font(DS.cardTitle)
                        Spacer()
                        DSBadge(
                            text: badge(feature).text,
                            tone: badge(feature).tone
                        )
                    }

                    Text(feature.trigger)
                        .font(DS.cardBody)
                        .foregroundStyle(.secondary)

                    DSStatusIndicator(tone: tone(feature), text: status(feature))
                }

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .padding(.top, DS.Spacing.medium)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .dsCard()
        .accessibilityIdentifier("overview-\(feature.id.rawValue)")
    }

    /// Badge reflects readiness, not just the on/off toggle — so a feature
    /// that is enabled but blocked on Accessibility or the mic does not show
    /// a green "Enabled" next to an orange status row.
    private func badge(_ feature: FeatureDefinition) -> (text: String, tone: DS.Tone) {
        if !enabled(feature) {
            return ("Off", .neutral)
        }
        if needsAccess(feature) {
            return ("Needs access", .attention)
        }
        switch tone(feature) {
        case .recording:
            return ("Active", .recording)
        case .failure:
            return ("Error", .failure)
        case .attention:
            return ("Not ready", .attention)
        case .success, .neutral:
            return ("Enabled", .success)
        }
    }

    private func needsAccess(_ feature: FeatureDefinition) -> Bool {
        switch feature.id {
        case .rewrite:
            false
        case .autocomplete:
            autocomplete.activity == .needsPermission
        case .dictation:
            dictation.activity == .needsPermission
        case .reader:
            reader.isEnabled && !autocomplete.isPermissionGranted
        }
    }

    private func enabled(_ feature: FeatureDefinition) -> Bool {
        switch feature.id {
        case .rewrite: !model.chain.isEmpty
        case .autocomplete: autocomplete.isEnabled
        case .dictation: dictation.isEnabled
        case .reader: reader.isEnabled
        }
    }

    private func tone(_ feature: FeatureDefinition) -> DS.Tone {
        return switch feature.id {
        case .rewrite:
            model.chain.isEmpty || !model.status.isReady
                ? DS.Tone.attention
                : DS.Tone.success
        case .autocomplete:
            switch autocomplete.activity {
            case .needsPermission, .unavailable: .attention
            case .watching, .suggesting: .success
            case .off: .neutral
            }
        case .dictation:
            switch dictation.activity {
            case .needsPermission, .preparing, .unavailable: .attention
            case .listening: .recording
            case .idle, .tidying: .success
            case .off: .neutral
            }
        case .reader:
            if reader.isEnabled && !autocomplete.isPermissionGranted {
                .attention
            } else {
                switch reader.activity {
                case .reading: .recording
                case .processing: .attention
                case .idle: .success
                case .off: .neutral
                }
            }
        }
    }

    private func status(_ feature: FeatureDefinition) -> String {
        switch feature.id {
        case .rewrite:
            if model.chain.isEmpty { return feature.disabledStatus }
            return model.status.isReady
                ? "\(model.chain.count) recipe step\(model.chain.count == 1 ? "" : "s") ready"
                : model.status.title
        case .autocomplete:
            return switch autocomplete.activity {
            case .off: feature.disabledStatus
            case .needsPermission: "Needs Accessibility access"
            case .unavailable: "Tab to accept unavailable"
            case .watching: feature.enabledStatus
            case .suggesting: "Suggestion showing"
            }
        case .dictation:
            return switch dictation.activity {
            case .off: feature.disabledStatus
            case .needsPermission: "Needs microphone access"
            case .preparing: "Preparing speech recognition"
            case .idle: feature.enabledStatus
            case .listening: "Listening"
            case .tidying: "Cleaning up transcript"
            case .unavailable(let reason): reason
            }
        case .reader:
            if reader.isEnabled && !autocomplete.isPermissionGranted {
                return "Needs Accessibility access"
            }
            return switch reader.activity {
            case .off: feature.disabledStatus
            case .idle: feature.enabledStatus
            case .processing: "Summarizing for listening"
            case .reading: "Reading"
            }
        }
    }

    private var privacySummary: String {
        let cloudDictation = dictation.provider == .openAI ||
            ((dictation.cleanupEnabled || dictation.draftReplyEnabled) && dictation.cleanupProvider == .openAI)
        if (dictation.isEnabled && cloudDictation) || (reader.isEnabled && reader.speechProvider == .openAI) {
            return "Uses \(OpenAIEndpoint.destinationName())"
        }
        return model.provider == .ollama ? "Local processing with Ollama" : "On-device processing"
    }

    private var compactOverview: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.large) {
            HStack {
                CompactTitle(page: .overview)
                Button {
                    MainNavigation.shared.select(.ai)
                } label: {
                    HStack(spacing: DS.Spacing.small) {
                        Label("AI & models", systemImage: "sparkles")
                        Image(systemName: "chevron.right").font(.caption)
                    }
                    .font(.body.weight(.medium))
                    .foregroundStyle(DS.Compact.accent)
                    .padding(.horizontal, DS.Spacing.medium)
                    .frame(minHeight: 32)
                    .background(DS.Compact.accent.opacity(0.11), in: Capsule())
                    .overlay(Capsule().strokeBorder(DS.Compact.border))
                }
                .fixedSize()
                .buttonStyle(.plain)
                .help("Writing engine: \(model.provider.title)")
                .accessibilityIdentifier("shared-setting-ai")
            }
            VStack(spacing: 0) {
                ForEach(FeatureDefinition.all) { feature in
                    if feature.id != .rewrite { Divider() }
                    Button {
                        selection = MainPage(feature.id)
                    } label: {
                        HStack(spacing: DS.Spacing.medium) {
                            DSIconTile(systemImage: feature.symbolName, tint: feature.tint.color,
                                       size: 36, symbolSize: 16)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(feature.name).font(.body.weight(.semibold))
                                Text(summary(feature)).font(.callout).foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            Spacer()
                            Text(shortcut(feature.id)).font(.callout.weight(.medium))
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: DS.Radius.badge))
                            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                        }
                        .frame(minHeight: 72)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("overview-\(feature.id.rawValue)")
                }
            }
            .padding(.horizontal, DS.Spacing.large)
            .compactSurface()
            Button {
                selection = .privacy
            } label: {
                HStack(spacing: DS.Spacing.small) {
                    Label("Review permissions", systemImage: "checkmark.shield")
                    Image(systemName: "chevron.right").font(.caption)
                    Spacer()
                    Text(privacySummary)
                }
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("shared-setting-privacy")
            .buttonStyle(.plain)
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        .task(id: dictation.isEnabled) {
            guard dictation.isEnabled else { return }
            while !Task.isCancelled {
                inputName = MicrophoneSelection.displayName(
                    preferred: dictation.microphoneUID,
                    available: MicrophoneSelection.availableMicrophones(),
                    systemID: MicrophoneSelection.systemID,
                    recordingID: dictation.recordingInputID
                )
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func summary(_ feature: FeatureDefinition) -> String {
        guard tone(feature) == .success else { return status(feature) }
        switch feature.id {
        case .rewrite: return model.chainDisplay
        case .autocomplete: return autocomplete.inlineSuggestions ? "Inline suggestions" : "Popup suggestions"
        case .dictation: return dictation.activity == .idle ? inputName : status(feature)
        case .reader: return "\(reader.voiceLabel) · \(reader.speedLabel)"
        }
    }

    private func shortcut(_ id: FeatureDefinition.ID) -> String {
        switch id {
        case .rewrite: selectionRewrite.shortcut.display
        case .autocomplete: "Tab"
        case .dictation: dictation.shortcut.display
        case .reader: reader.shortcut.display
        }
    }

}
