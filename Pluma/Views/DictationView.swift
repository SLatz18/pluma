import SwiftUI

struct DictationView: View {
    @EnvironmentObject private var controller: DictationController
    @EnvironmentObject private var autocomplete: AutocompleteCoordinator
    @EnvironmentObject private var credentials: OpenAICredentials
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var navigation = MainNavigation.shared

    @State private var isRecording = false
    @State private var isRecordingDraft = false
    @State private var ollamaModels: [String] = []
    @State private var microphones: [MicrophoneSelection.Option] = []
    @State private var systemInputID: String?
    @State private var recordingInputID: String?
    @State private var showAdvanced = false

    /// The stored model stays selectable even when Ollama no longer lists it,
    /// so the picker never renders blank.
    private var ollamaPickerOptions: [String] {
        if controller.ollamaModel.isEmpty || ollamaModels.contains(controller.ollamaModel) {
            return ollamaModels
        }
        return [controller.ollamaModel] + ollamaModels
    }
    @FocusState private var isEnginePickerFocused: Bool

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    @Environment(\.compactWindow) private var compact

    var body: some View {
        DSFeaturePage(
            .dictation,
            subtitle: "Hold the shortcut and talk. Release it to insert your words.",
            scrollTarget: featureScrollTarget
        ) {
            DSContextualBackLink(page: .dictation)

            if compact {
                compactControls
                CompactOptions("Shortcuts, cleanup steps and replies") {
                    shortcutCard
                    cleanupRecipeSection
                    draftReplySection
                }
            } else {
                heroCard

                shortcutCard

                microphoneSection

                cleanupRecipeSection

                draftReplySection

                transcriptionSection

                DSSharedSettingLink(
                    title: "Shared screen context",
                    value: autocomplete.screenContextEnabled
                        ? "On · improves names and visible terms"
                        : "Off",
                    systemImage: "rectangle.dashed.badge.record",
                    destination: .writing
                )
                .dsCard()
            }

            DSPageFootnote(text: privacyNote)
        }
        .task {
            // Discovery and the default input can settle independently after
            // a disconnect. Only poll while the dictation page is visible.
            while !Task.isCancelled {
                microphones = MicrophoneSelection.availableMicrophones()
                systemInputID = MicrophoneSelection.systemID
                recordingInputID = controller.recordingInputID
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .task {
            ollamaModels = (try? await OllamaEngine().availableModels()) ?? []
            // Seed only an empty selection; this key is shared with the writing
            // engine, so replacing a stored value here would change that too.
            if controller.ollamaModel.isEmpty, let first = ollamaModels.first {
                controller.ollamaModel = first
            }
        }
        .onAppear { applyNavigationFocus(navigation.focus) }
        .onChange(of: navigation.focus) { _, focus in
            applyNavigationFocus(focus)
        }
        .onChange(of: credentials.revision) {
            Task { await controller.prepare() }
        }
    }

    // MARK: Hero

    private var heroCard: some View {
        DSFeatureHero(
            systemImage: "mic",
            tint: DS.Feature.dictation.color,
            title: "Push-to-talk, anywhere",
            detail: "Recording runs only while the shortcut is held. Nothing is inserted until you let go, so partial guesses never reach your document.",
            isOn: $controller.isEnabled,
            toggleLabel: "Dictation",
            statusColor: statusColor,
            statusText: statusText,
            notice: controller.isMicPermitted ? nil : DSNoticeRow(
                systemImage: "mic.slash",
                tint: .orange,
                text: "Dictation needs microphone access.",
                actionTitle: "Grant Microphone Access…"
            ) {
                Task { await controller.requestMicrophonePermission() }
            }
        )
    }

    // MARK: Shortcut

    private var shortcutCard: some View {
        DSShortcutCard(
            systemImage: "keyboard",
            title: "Hold to talk",
            detail: isRecording
                ? "Press and hold the new shortcut. Esc cancels."
                : "Hold Caps Lock Space when Caps shortcuts are on in Settings, or record any shortcut.",
            shortcut: controller.shortcut,
            isRecording: $isRecording,
            conflict: controller.shortcutConflict,
            onDismissConflict: controller.clearShortcutConflict
        ) { shortcut in
            controller.recordShortcut(shortcut)
        }
    }

    // MARK: Draft a reply

    private var draftReplySection: some View {
        DSSection(
            "Draft replies",
            detail: "Speak an intent to get a drafted reply."
        ) {
            VStack(spacing: 0) {
                DSToggleRow(
                    title: "Draft replies from the conversation",
                    detail: "Hold \(controller.draftShortcut.display) and say what the reply should do — "
                        + "\u{201C}decline politely, suggest Thursday\u{201D}. pluma reads the visible thread and "
                        + "composes the reply at your cursor for you to review. The thread is read once and never stored.",
                    isOn: $controller.draftReplyEnabled,
                    disabled: !controller.isEnabled
                )

                if controller.draftReplyEnabled {
                    DSRowDivider()

                    HStack(spacing: 14) {
                        Text(
                            isRecordingDraft
                                ? "Press and hold the new shortcut. Esc cancels."
                                : "Hold to speak an intent. Uses the cleanup model to write the reply."
                        )
                        .font(DS.meta)
                        .foregroundStyle(.secondary)

                        Spacer()

                        ShortcutRecorderView(
                            shortcut: controller.draftShortcut,
                            isRecording: $isRecordingDraft
                        ) { shortcut in
                            controller.recordDraftShortcut(shortcut)
                        }
                    }

                    if let conflict = controller.draftShortcutConflict {
                        DSNoticeRow(systemImage: "exclamationmark.triangle", tint: .red, text: conflict)
                    }

                    if !autocomplete.screenContextEnabled
                        || !autocomplete.conversationContextEnabled {
                        DSRowDivider()
                        DSNoticeRow(
                            systemImage: "rectangle.dashed",
                            tint: .orange,
                            text: compact
                                ? "Turn on Screen context and Conversation awareness above to draft replies. Otherwise, the shortcut inserts plain dictation."
                                : "Turn on Screen context and Conversation awareness in Settings → Writing so pluma can see the thread. Without them, this shortcut inserts plain dictation."
                        )
                    }
                }
            }
            .dsCard()
        }
    }

    // MARK: Transcription & cleanup

    private var microphoneSection: some View {
        DSSection(
            "Microphone",
            detail: "Choose a preferred input. If it disconnects, Pluma uses an available microphone and checks again on the next recording."
        ) {
            VStack(spacing: 0) {
                DSSettingRow("Input") {
                    microphonePicker
                }

                if let routeNotice {
                    DSRowDivider()
                    DSStatusIndicator(tone: .attention, text: routeNotice)
                }
            }
            .dsCard()
        }
    }

    private var systemInputLabel: String {
        guard let name = microphones.first(where: { $0.id == systemInputID })?.name else {
            return "System default"
        }
        return compact ? "Auto · \(name)" : "System default (\(name))"
    }

    private var displayedID: String {
        MicrophoneSelection.selectedID(
            preferred: controller.microphoneUID, available: microphones, systemID: systemInputID,
            recordingID: recordingInputID
        )
    }

    private var routeNotice: String? {
        guard !microphones.isEmpty else { return "No microphone available. Connect an input to dictate." }
        guard displayedID != controller.microphoneUID,
              let active = microphones.first(where: { $0.id == displayedID }) else { return nil }
        let preferred = controller.microphoneName.isEmpty ? "the system input" : controller.microphoneName
        return "Using \(active.name). Pluma will try \(preferred) again on the next recording."
    }

    private var microphoneBinding: Binding<String> {
        Binding(
            get: { displayedID },
            set: { uid in
                let name = microphones.first(where: { $0.id == uid })?.name ?? controller.microphoneName
                controller.setMicrophone(uid: uid, name: name)
            }
        )
    }

    private var transcriptionPicker: some View {
        Picker("Transcribe with", selection: $controller.provider) {
            ForEach(DictationProviderChoice.allCases) { choice in
                Text(choice.title).tag(choice)
            }
        }
        .labelsHidden()
        .frame(width: compact ? DS.Control.providerWidth : 160)
        .focused($isEnginePickerFocused)
        .accessibilityIdentifier("dictation-transcription-engine")
    }

    private var cleanupPicker: some View {
        Picker("Clean up with", selection: $controller.cleanupProvider) {
            ForEach(CleanupProviderChoice.allCases) { choice in
                Text(choice.title).tag(choice)
            }
        }
        .labelsHidden()
        .frame(width: compact ? DS.Control.providerWidth : 160)
        .accessibilityIdentifier("dictation-cleanup-engine")
    }

    private var transcriptionSection: some View {
        DSSection(
            "Transcription and cleanup",
            detail: "After you speak, polish and insert.",
            identifier: NavigationFocus.dictationEngines.scrollTarget
        ) {
            VStack(spacing: 0) {
                DSToggleRow(
                    title: "Clean up with AI",
                    detail: "Removes filler words and false starts, fixes punctuation. Keeps your wording; if it fails, the raw transcript is inserted.",
                    isOn: $controller.cleanupEnabled,
                    disabled: !controller.isEnabled
                )

                DSRowDivider()

                DisclosureGroup(isExpanded: $showAdvanced) {
                    VStack(spacing: 0) {
                        DSSettingRow(
                            "Transcribe with",
                            detail: controller.provider.detail
                        ) {
                            transcriptionPicker
                        }

                        if controller.cleanupEnabled {
                            DSRowDivider()

                            DSSettingRow("Clean up with") {
                                HStack(spacing: 8) {
                                    cleanupPicker
                                    cleanupModelControl
                                }
                            }
                        }

                        if usesOpenAI {
                            DSRowDivider()
                            openAICredentialRow
                        }
                    }
                    .padding(.top, DS.Spacing.medium)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Advanced")
                            .font(DS.cardBody.weight(.medium))
                        Text(advancedSummary)
                            .font(DS.meta)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .animation(DS.Motion.reveal(reduceMotion: reduceMotion), value: showAdvanced)
            .animation(DS.Motion.reveal(reduceMotion: reduceMotion), value: controller.cleanupEnabled)
            .dsCard()
        }
        .id(NavigationFocus.dictationEngines.scrollTarget)
    }

    // MARK: Cleanup directives

    // Always in the same slot as the other feature builders (after the
    // shortcut). Directives only run when cleanup is on; the cards stay
    // visible so the page layout does not jump.
    private var cleanupRecipeSection: some View {
        DSSection(
            "Cleanup steps",
            detail: controller.cleanupEnabled
                ? "Stack directives for the cleanup pass. They apply in order."
                : "Turn on speech cleanup to apply steps in the order you select them."
        ) {
            LazyVGrid(columns: columns, spacing: DS.Spacing.medium) {
                ForEach(CleanupDirective.allCases) { directive in
                    RecipeActionCard(
                        title: directive.title,
                        subtitle: directive.shortDescription,
                        symbolName: directive.symbolName,
                        tint: DS.Feature.dictation.color,
                        eyebrow: "After you speak",
                        stepNumber: controller.cleanupChain
                            .firstIndex(of: directive).map { $0 + 1 }
                    ) {
                        controller.toggleCleanupDirective(directive)
                    }
                }
            }

            if !controller.cleanupChain.isEmpty {
                cleanupStrip
            }
        }
        .disabled(!controller.cleanupEnabled)
        .opacity(controller.cleanupEnabled ? 1 : 0.55)
    }

    private var cleanupStrip: some View {
        DSPipelineStrip(eyebrowTrigger: nil) {
            ForEach(
                Array(controller.cleanupChain.enumerated()), id: \.element
            ) { index, directive in
                if index > 0 {
                    DSPipelineConnector()
                }

                DSPipelineStep(
                    title: directive.title,
                    number: index + 1,
                    tint: DS.Feature.dictation.color,
                    moveLeft: index > 0
                        ? { controller.moveCleanupDirective(directive, offset: -1) }
                        : nil,
                    moveRight: index < controller.cleanupChain.count - 1
                        ? { controller.moveCleanupDirective(directive, offset: 1) }
                        : nil
                ) {
                    controller.removeCleanupDirective(directive)
                }
            }
        }
    }

    @ViewBuilder
    private var cleanupModelControl: some View {
        switch controller.cleanupProvider {
        case .openAI:
            Picker("Model", selection: $controller.openAIModel) {
                ForEach(OpenAIChatModel.allCases) { model in
                    Text(model.title).tag(model)
                }
            }
            .labelsHidden()
            .frame(width: 140)
        case .ollama:
            if ollamaModels.isEmpty {
                TextField("Ollama model", text: $controller.ollamaModel)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 160)
            } else {
                Picker("Ollama model", selection: $controller.ollamaModel) {
                    ForEach(ollamaPickerOptions, id: \.self) { name in
                        Text(name).tag(name)
                    }
                }
                .labelsHidden()
                .frame(width: 180)
            }
        case .appleOnDevice:
            EmptyView()
        }
    }

    private var openAICredentialRow: some View {
        DSNoticeRow(
            systemImage: credentials.hasKey ? "key.fill" : "key",
            tint: credentialTint,
            text: credentials.state.detail,
            actionTitle: "Manage in AI"
        ) {
            navigation.navigate(
                to: .ai,
                focus: .aiOpenAIKey,
                returningTo: .dictation,
                returnFocus: .dictationEngines
            )
        }
    }

    private var advancedSummary: String {
        var parts = ["Transcribe: \(controller.provider.title)"]
        if controller.cleanupEnabled {
            parts.append("Clean up: \(controller.cleanupProvider.title)")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Logic carried from the old card

    private var usesOpenAI: Bool {
        controller.provider == .openAI || controller.cleanupProvider == .openAI
    }

    private var credentialTint: Color {
        switch credentials.state {
        case .ready: .green
        case .invalid, .keychainFailure: .red
        default: .orange
        }
    }

    private var featureScrollTarget: String? {
        guard navigation.focus?.page == .dictation else { return nil }
        return navigation.focus?.scrollTarget
    }

    private func applyNavigationFocus(_ focus: NavigationFocus?) {
        guard focus == .dictationEngines else { return }
        if !compact { showAdvanced = true }
        Task { @MainActor in
            await Task.yield()
            isEnginePickerFocused = true
        }
    }

    // Stated per selection rather than as a blanket claim, because the honest
    // answer changes depending on which two providers are chosen.
    private var privacyNote: String {
        let audio = controller.provider == .openAI
            ? "Microphone audio is sent to \(OpenAIEndpoint.destinationName())."
            : "Speech is transcribed on this Mac; audio never leaves it."
        let text: String
        if !controller.cleanupEnabled {
            text = " Cleanup is off, so the raw transcript is inserted."
        } else if controller.cleanupProvider.isLocal {
            text = " Cleanup runs on this Mac."
        } else {
            text = " The transcript is sent to \(OpenAIEndpoint.destinationName()) for cleanup."
        }
        return audio + text + " If cleanup fails, the raw transcript is inserted instead."
    }

    private var statusColor: Color {
        if controller.isEnabled && !controller.isMicPermitted { return .orange }
        return switch controller.activity {
        case .off: .gray
        case .needsPermission: .orange
        case .preparing: .orange
        case .idle: .green
        case .listening: .red
        case .tidying: .green
        case .unavailable: .orange
        }
    }

    private var statusText: String {
        if controller.isEnabled && !controller.isMicPermitted {
            return "Needs microphone access"
        }
        return switch controller.activity {
        case .off:
            "Dictation is off"
        case .needsPermission:
            "Needs microphone access"
        case .preparing:
            "Preparing the on-device speech model…"
        case .idle:
            "Ready — hold \(controller.shortcut.display) and talk"
        case .listening:
            "Listening…"
        case .tidying:
            "Tidying up your words…"
        case .unavailable(let reason):
            reason
        }
    }

    private var compactControls: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.medium) {
            CompactTitle(page: .dictation, shortcut: controller.shortcut.display, enabled: $controller.isEnabled)
            if controller.activity == .listening {
                CompactWaveform(active: true) { controller.inputLevel }
                    .frame(maxWidth: .infinity)
            }
            if controller.activity != .idle || !controller.isMicPermitted {
                DSStatusRow(color: statusColor, text: statusText)
            }
            if !controller.isMicPermitted {
                Button("Grant microphone access…") {
                    Task { await controller.requestMicrophonePermission() }
                }
            }

            compactInputControls
            CompactContextSettings(sharedWith: .autocomplete)
            compactCleanupControls
        }
    }

    private var compactInputControls: some View {
        VStack(spacing: 0) {
            DSSettingRow("Microphone", detail: inputHint) {
                microphonePicker
            }
            .padding(.vertical, DS.Spacing.xSmall)
            .frame(minHeight: 46)
            Divider()
            DSSettingRow(
                "Transcription",
                detail: controller.provider == .openAI ? "Send audio to \(OpenAIEndpoint.destinationName())." : nil
            ) {
                transcriptionPicker
                    .disabled(controller.activity == .listening || controller.activity == .tidying)
            }
            .frame(minHeight: 39)
            .id(NavigationFocus.dictationEngines.scrollTarget)
            Divider()
            DSToggleRow(
                title: "Clean up speech",
                isOn: $controller.cleanupEnabled,
                disabled: !controller.isEnabled
            )
            .frame(minHeight: 39)
        }
        .padding(.horizontal, DS.Spacing.large)
        .compactSurface()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(NavigationFocus.dictationEngines.scrollTarget)
    }

    private var compactCleanupControls: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.small) {
            HStack(spacing: DS.Spacing.medium) {
                Image(systemName: "sparkles")
                    .foregroundStyle(DS.Compact.accent)
                    .accessibilityHidden(true)
                DSSettingRow("Cleanup engine", detail: cleanupHint) {
                    cleanupPicker
                        .disabled(!controller.cleanupEnabled && !controller.draftReplyEnabled)
                }
                CompactModelSettingsLink(page: .dictation, focus: .aiDictation, returnFocus: .dictationEngines)
            }
            if controller.cleanupProvider != .appleOnDevice,
               controller.cleanupEnabled || controller.draftReplyEnabled {
                DSSettingRow("Cleanup model") { cleanupModelControl }
            }
            if usesOpenAI {
                openAICredentialRow
            }
        }
    }

    private var inputHint: String {
        guard !microphones.isEmpty else { return "No microphone available." }
        if displayedID != controller.microphoneUID {
            let preference = controller.microphoneName.isEmpty ? "the system input" : controller.microphoneName
            return "Pluma will retry \(preference) on the next recording."
        }
        return controller.microphoneUID.isEmpty ? "Follow the system input." : "Use this microphone when available."
    }

    private var cleanupHint: String {
        // Reply drafting still uses this provider when speech cleanup is off.
        if !controller.cleanupProvider.isLocal {
            return controller.draftReplyEnabled
                ? "Send text and reply context to \(OpenAIEndpoint.destinationName())."
                : "Send transcripts to \(OpenAIEndpoint.destinationName()) for cleanup."
        }
        return controller.draftReplyEnabled
            ? "Also used for draft replies."
            : "Remove filler words and fix punctuation."
    }

    private var microphonePicker: some View {
        Picker("Microphone", selection: microphoneBinding) {
            Text(systemInputLabel).tag(MicrophoneSelection.systemDefaultID)
            ForEach(microphones) { option in
                Text(option.name).tag(option.id)
            }
        }
        .labelsHidden()
        .frame(width: 260)
        .help(microphones.first(where: { $0.id == displayedID })?.name ?? systemInputLabel)
        .accessibilityIdentifier("dictation-microphone")
    }

}
