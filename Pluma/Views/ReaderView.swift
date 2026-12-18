import AVFoundation
import SwiftUI

struct ReaderView: View {
    @EnvironmentObject private var controller: ReaderController
    @EnvironmentObject private var autocomplete: AutocompleteCoordinator
    @EnvironmentObject private var model: RewriteViewModel
    @EnvironmentObject private var credentials: OpenAICredentials
    @ObservedObject private var navigation = MainNavigation.shared

    @State private var isRecording = false
    @Binding var playgroundText: String
    @FocusState private var isPlaygroundFocused: Bool
    @FocusState private var isSpeechControlFocused: Bool
    @FocusState private var isCompactSpeechFocused: Bool

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    @Environment(\.compactWindow) private var compact

    var body: some View {
        DSFeaturePage(
            flowDefinition,
            subtitle: "Read selected text as written, or turn it into a concise spoken summary.",
            scrollTarget: featureScrollTarget
        ) {
            DSContextualBackLink(page: .reader)

            if compact {
                compactControls
                CompactOptions("Shortcut and voice options") {
                    shortcutCard
                    listeningPathStrip
                    voiceCard
                }
            } else {
                heroCard

                shortcutCard

                listeningModeSection

                speechProviderSection

                voiceCard

                playgroundCard
            }

            DSPageFootnote(text: privacyText)
        }
        .onAppear {
            controller.refreshInstalledVoices()
            applyNavigationFocus(navigation.focus)
        }
        .onChange(of: navigation.focus) { _, focus in
            applyNavigationFocus(focus)
        }
        .onChange(of: credentials.revision) {
            if controller.speechProvider == .openAI { controller.refreshOpenAITTSCatalog() }
        }
    }

    private var heroCard: some View {
        DSFeatureHero(
            systemImage: "speaker.wave.2",
            tint: DS.Feature.reader.color,
            title: "Listen to the selection",
            detail: "Press the shortcut to start, press it again to stop. Reader captures the live selection in TextEdit, Google Docs, and other apps. Escape also stops.",
            isOn: $controller.isEnabled,
            toggleLabel: "Reader",
            statusColor: statusColor,
            statusText: statusText,
            notice: autocomplete.isPermissionGranted ? nil : DSNoticeRow(
                systemImage: "hand.raised",
                tint: .orange,
                text: "Grant Accessibility to read selected text. Reader will not substitute unrelated clipboard text when access is missing.",
                actionTitle: "Grant Accessibility Access…"
            ) {
                autocomplete.requestPermission()
            }
        )
    }

    private var listeningModeSection: some View {
        DSSection(
            "Listening mode",
            detail: "Choose how Reader prepares the selection before speaking.",
            identifier: NavigationFocus.readerListening.scrollTarget
        ) {
            LazyVGrid(columns: columns, spacing: DS.Spacing.medium) {
                ForEach(ReaderDeliveryMode.allCases) { mode in
                    RecipeActionCard(
                        title: mode.title,
                        subtitle: mode.shortDescription,
                        symbolName: mode.symbolName,
                        tint: DS.Feature.reader.color,
                        eyebrow: "Before speaking",
                        stepNumber: controller.deliveryMode == mode ? 1 : nil,
                        selectionBehavior: .exclusiveChoice
                    ) {
                        controller.deliveryMode = mode
                    }
                }
            }

            listeningPathStrip

            if controller.deliveryMode == .summarizeWhenHelpful {
                DSSharedSettingLink(
                    title: "Summary model",
                    value: model.provider.title,
                    systemImage: model.provider.symbolName,
                    destination: .ai,
                    focus: .aiWriting,
                    returnToCurrentPage: true,
                    returnFocus: .readerListening
                )
                .dsCard()
            }
        }
        .id(NavigationFocus.readerListening.scrollTarget)
    }

    private var listeningPathStrip: some View {
        DSPipelineStrip(eyebrowTrigger: nil) {
            DSBadge(
                text: controller.shortcut.display,
                tone: .neutral,
                systemImage: "keyboard"
            )

            DSPipelineConnector()

            DSPipelineStep(
                title: controller.deliveryMode.title,
                number: 1,
                tint: DS.Feature.reader.color
            )

            DSPipelineConnector()

            DSBadge(
                text: controller.speechProvider == .openAI ? credentials.cloudTitle : controller.speechProvider.title,
                tone: .neutral,
                systemImage: controller.speechProvider.symbolName
            )
        }
        .accessibilityElement(children: .contain)
    }

    private var shortcutCard: some View {
        DSShortcutCard(
            systemImage: "keyboard",
            title: "Press to speak",
            detail: isRecording
                ? "Press the new shortcut. Caps Lock chords work too. Esc cancels."
                : "Press again to stop. Caps Lock L works when Caps shortcuts are on in Settings.",
            shortcut: controller.shortcut,
            isRecording: $isRecording,
            conflict: controller.shortcutConflict,
            onDismissConflict: controller.clearShortcutConflict
        ) { shortcut in
            controller.recordShortcut(shortcut)
        }
    }

    private var speechProviderSection: some View {
        DSSection(
            "Speech",
            detail: "Choose the voice engine. Apple uses this Mac. Cloud speech sends text to your selected endpoint.",
            identifier: NavigationFocus.readerSpeech.scrollTarget
        ) {
            LazyVGrid(columns: columns, spacing: DS.Spacing.medium) {
                ForEach(ReaderSpeechProviderChoice.allCases) { provider in
                    RecipeActionCard(
                        title: provider == .openAI ? credentials.cloudTitle : provider.title,
                        subtitle: provider.detail,
                        symbolName: provider.symbolName,
                        tint: DS.Feature.reader.color,
                        eyebrow: "Voice engine",
                        stepNumber: controller.speechProvider == provider ? 1 : nil,
                        selectionBehavior: .exclusiveChoice
                    ) {
                        controller.speechProvider = provider
                    }
                }
            }
        }
        .id(NavigationFocus.readerSpeech.scrollTarget)
    }

    private var voiceCard: some View {
        DSSection("Voice") {
            VStack(spacing: 0) {
                switch controller.speechProvider {
                case .appleOnDevice:
                    appleVoiceControls
                case .openAI:
                    openAIVoiceControls
                }

                if !compact {
                    DSRowDivider()

                    DSSettingRow(
                        "Rate",
                        detail: controller.speechProvider.isLocal
                            ? "How quickly the voice reads."
                            : "Mapped to the endpoint's playback speed."
                    ) {
                        HStack(spacing: DS.Spacing.small) {
                            Text("Slow")
                                .font(DS.meta)
                                .foregroundStyle(.tertiary)
                            Slider(value: $controller.rate, in: Preferences.readerRateRange)
                                .frame(width: 140)
                            Text("Fast")
                                .font(DS.meta)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
            .dsCard()
        }
    }

    @ViewBuilder
    private var appleVoiceControls: some View {
        if !compact {
            DSSettingRow(
                "Voice",
                detail: "Premium and Enhanced voices sound more natural. Download them in Spoken Content."
            ) {
                appleVoicePicker.focused($isSpeechControlFocused)
            }

            DSRowDivider()
        }

        VStack(alignment: .leading, spacing: 10) {
            if controller.hasPremiumAppleVoices {
                DSNoticeRow(
                    systemImage: "checkmark.seal",
                    tint: .green,
                    text: "Premium Apple voices are installed. Manage downloads in Spoken Content.",
                    actionTitle: "Open Spoken Content…"
                ) {
                    SpokenContentSettings.open()
                }
            } else {
                DSNoticeRow(
                    systemImage: "arrow.down.circle",
                    tint: .orange,
                    text: "For clearer speech, download Premium voices in System Settings → Accessibility → Spoken Content.",
                    actionTitle: "Open Spoken Content…"
                ) {
                    SpokenContentSettings.open()
                }
            }

            HStack(spacing: 8) {
                Button("Refresh voice list") {
                    controller.refreshInstalledVoices()
                }
                .controlSize(.small)

                if !controller.hasPremiumAppleVoices {
                    Button("Use best installed") {
                        controller.refreshInstalledVoices()
                        let preferred = ReaderVoiceCatalog.preferredIdentifier(
                            in: controller.voiceEntries
                        )
                        if !preferred.isEmpty {
                            controller.voiceIdentifier = preferred
                        }
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var openAIVoiceControls: some View {
        DSSettingRow(
            "Model",
            detail: controller.selectedOpenAIModelDetail
        ) {
            Picker("Speech model", selection: $controller.openAITTSModelID) {
                ForEach(controller.openAIModels) { model in
                    Text(model.title).tag(model.id)
                }
            }
            .labelsHidden()
            .frame(width: 200)
            .focused($isSpeechControlFocused)
        }

        DSRowDivider()

        if !compact {
            DSSettingRow(
                "Voice",
                detail: "The documented built-in voices, filtered to what the selected model supports. No API lists voices."
            ) {
                openAIVoicePicker
            }

            DSRowDivider()
        }

        VStack(alignment: .leading, spacing: 10) {
            if !compact || !needsCloudSetup {
                openAICredentialRow
            }

            HStack(spacing: 8) {
                Button {
                    controller.refreshOpenAITTSCatalog()
                } label: {
                    if controller.isRefreshingOpenAICatalog {
                        ProgressView()
                            .controlSize(.small)
                        Text("Checking…")
                    } else {
                        Text("Refresh model availability")
                    }
                }
                .controlSize(.small)
                .disabled(controller.isRefreshingOpenAICatalog || !credentials.hasKey || !credentials.isEndpointEntryValid)

                Spacer()
            }

            if let status = controller.openAICatalogStatus {
                Text(status)
                    .font(DS.meta)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 8)
    }

    private var openAICredentialRow: some View {
        DSNoticeRow(
            systemImage: credentials.hasKey ? "key.fill" : "key",
            tint: credentialTint,
            text: compact && !credentials.isEndpointEntryValid
                ? "Enter a valid HTTPS address for your speech endpoint."
                : credentials.state.detail,
            actionTitle: "AI & models"
        ) {
            navigation.navigate(
                to: .ai,
                focus: .aiOpenAIKey,
                returningTo: .reader,
                returnFocus: .readerSpeech
            )
        }
    }

    private var playgroundCard: some View {
        DSSection("Try it here", detail: playgroundDetail) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Spacer()
                    playbackButton
                }

                TextEditor(text: playgroundTextBinding)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .frame(maxWidth: .infinity, minHeight: 132)
                    .dsInsetSurface()
                    .focused($isPlaygroundFocused)
                    .disabled(isPlaygroundBusy)
                    .onChange(of: isPlaygroundBusy) { _, isBusy in
                        if isBusy {
                            isPlaygroundFocused = false
                        }
                    }
            }
            .dsCard()
        }
    }

    private var statusColor: Color {
        switch controller.activity {
        case .off: .gray
        case .idle:
            if !autocomplete.isPermissionGranted
                || controller.errorMessage != nil
                || (controller.speechProvider == .openAI && !credentials.hasKey) {
                .orange
            } else {
                .green
            }
        case .processing: .orange
        case .reading: .red
        }
    }

    private var statusText: String {
        switch controller.activity {
        case .off:
            "Reader is off"
        case .idle:
            if !autocomplete.isPermissionGranted {
                "Needs Accessibility access to read the selection"
            } else if controller.speechProvider == .openAI && !credentials.hasKey {
                "Add an API key in AI settings to speak with the cloud engine"
            } else if let error = controller.errorMessage {
                "Couldn’t speak: \(error)"
            } else {
                "Ready — press \(controller.shortcut.display) to hear the selection"
            }
        case .processing:
            "Summarizing for listening…"
        case .reading:
            controller.speechProvider.isLocal ? "Reading…" : "Preparing or reading…"
        }
    }

    private var flowDefinition: FeatureDefinition {
        Self.flowDefinition(
            deliveryMode: controller.deliveryMode,
            speechProvider: controller.speechProvider
        )
    }

    static func flowDefinition(
        deliveryMode: ReaderDeliveryMode,
        speechProvider: ReaderSpeechProviderChoice
    ) -> FeatureDefinition {
        let isSummary = deliveryMode == .summarizeWhenHelpful
        let result: String = switch (isSummary, speechProvider) {
        case (false, .appleOnDevice): "Speak it on this Mac"
        case (false, .openAI): "Speak it with the cloud voice"
        case (true, .appleOnDevice): "Speak the summary on this Mac"
        case (true, .openAI): "Speak the summary with the cloud voice"
        }
        return FeatureDefinition(
            id: .reader,
            name: "Reader",
            symbolName: "speaker.wave.2",
            tint: .reader,
            trigger: "Select text and press the shortcut",
            action: isSummary ? "Summarize when helpful" : "Read it verbatim",
            result: result,
            enabledStatus: isSummary
                ? "Ready to summarize and read selected text"
                : "Ready to read selected text",
            disabledStatus: "Reader is off"
        )
    }

    static func allowsPlaygroundEditing(during activity: ReaderActivity) -> Bool {
        activity != .processing && activity != .reading
    }

    private var isPlaygroundBusy: Bool {
        !Self.allowsPlaygroundEditing(during: controller.activity)
    }

    private var playgroundTextBinding: Binding<String> {
        Binding(
            get: { playgroundText },
            set: { newValue in
                guard !isPlaygroundBusy else { return }
                playgroundText = newValue
            }
        )
    }

    private var playgroundDetail: String {
        switch (controller.deliveryMode, controller.speechProvider) {
        case (.verbatim, .appleOnDevice):
            "Paste a passage and press Read. Speech stays on this Mac."
        case (.verbatim, .openAI):
            "Paste a passage and press Read. Text is sent to the configured cloud endpoint for speech."
        case (.summarizeWhenHelpful, .appleOnDevice):
            "Paste a passage to run it through \(model.provider.title), then hear it on this Mac."
        case (.summarizeWhenHelpful, .openAI):
            "Paste a passage to summarize with \(model.provider.title), then speak with the cloud voice."
        }
    }

    private var privacyText: String {
        let speech: String
        switch controller.speechProvider {
        case .appleOnDevice:
            speech = "Speech uses Apple’s on-device voices."
        case .openAI:
            speech = "Speech sends text to the configured cloud endpoint for synthesis."
        }
        switch controller.deliveryMode {
        case .verbatim:
            return "\(speech) Nothing is stored. Password fields are never read."
        case .summarizeWhenHelpful:
            return "Summaries use \(model.provider.title). \(speech) Nothing is stored. Password fields are never read."
        }
    }

    private var credentialTint: Color {
        switch credentials.state {
        case .ready: .green
        case .invalid, .keychainFailure: .red
        default: .orange
        }
    }

    private var featureScrollTarget: String? {
        guard navigation.focus?.page == .reader else { return nil }
        return navigation.focus?.scrollTarget
    }

    private func applyNavigationFocus(_ focus: NavigationFocus?) {
        guard focus == .readerSpeech else { return }
        Task { @MainActor in
            await Task.yield()
            if compact {
                isCompactSpeechFocused = true
            } else {
                isSpeechControlFocused = true
            }
        }
    }

    private var appleVoicePicker: some View {
        Picker("Voice", selection: $controller.voiceIdentifier) {
            Text("System default").tag("")
            ForEach(controller.voiceSections, id: \.tier) { section in
                Section(section.title) {
                    ForEach(section.voices, id: \.identifier) { voice in
                        Text(
                            ReaderVoiceCatalog.pickerLabel(
                                name: voice.name,
                                languageCode: voice.language
                            )
                        )
                        .tag(voice.identifier)
                    }
                }
            }
        }
        .labelsHidden()
        .frame(width: 220)
    }

    private var openAIVoicePicker: some View {
        Picker("Cloud voice", selection: $controller.openAIVoiceID) {
            ForEach(controller.openAIVoiceOptions) { voice in
                Text(voice.title).tag(voice.id)
            }
        }
        .labelsHidden()
        .frame(width: 180)
    }

    private var playbackButton: some View {
        Button {
            isPlaygroundFocused = false
            if isPlaygroundBusy {
                controller.stopSpeaking()
            } else {
                Task { await controller.speakPlaygroundText(playgroundText) }
            }
        } label: {
            if controller.activity == .processing || controller.activity == .reading {
                Label("Stop", systemImage: "stop.fill")
            } else {
                Label(controller.deliveryMode.shortTitle, systemImage: "speaker.wave.2.fill")
            }
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(
            controller.activity != .processing
                && controller.activity != .reading
                && playgroundText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        )
    }

    private var needsCloudSetup: Bool {
        controller.speechProvider == .openAI && (!credentials.hasKey || !credentials.isEndpointEntryValid)
    }

    private var compactSpeechEngine: some View {
        DSSettingRow(
            "Speech engine",
            detail: controller.speechProvider.isLocal
                ? nil : "Sends text to \(OpenAIEndpoint.destinationName()) for speech."
        ) {
            CloudEnginePicker(title: "Speech engine", selection: $controller.speechProvider)
                .frame(width: 220)
                .focused($isCompactSpeechFocused)
                .accessibilityIdentifier("compact-reader-speech-engine")
        }
        .frame(minHeight: 44)
        .id(NavigationFocus.readerSpeech.scrollTarget)
    }

    private var compactPreview: some View {
        let empty = playgroundText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hint = controller.speechProvider.isLocal
            ? "Playback preview on this Mac"
            : "Preview sends text to \(OpenAIEndpoint.destinationName())."
        return VStack(spacing: DS.Spacing.small) {
            HStack(spacing: DS.Spacing.small) {
                DSIconTile(systemImage: "speaker.wave.2", tint: DS.Feature.reader.color, size: 32, symbolSize: 15)
                    .accessibilityHidden(true)
                TextEditor(text: playgroundTextBinding)
                    .accessibilityLabel("Reader preview")
                    .accessibilityIdentifier("compact-reader-preview")
                    .scrollContentBackground(.hidden)
                    .focused($isPlaygroundFocused)
                    .disabled(isPlaygroundBusy)
                    .overlay(alignment: .topLeading) {
                        if playgroundText.isEmpty && !isPlaygroundFocused {
                            Text(Self.previewSample)
                                .foregroundStyle(.secondary)
                                .padding(.leading, 5)
                                .allowsHitTesting(false)
                        }
                    }
                    .frame(height: 38)
            }
            .padding(.vertical, DS.Spacing.small)
            .padding(.horizontal, DS.Spacing.medium)
            .compactSurface(fill: DS.Compact.accent.opacity(0.075))
            HStack {
                if isPlaygroundBusy {
                    ProgressView().controlSize(.small).accessibilityLabel("Reader active")
                }
                Text(controller.errorMessage ?? hint)
                    .foregroundStyle(.secondary).font(.callout)
                Spacer()
                if empty && !isPlaygroundBusy {
                    Button("Play sample", systemImage: "play.fill") {
                        isPlaygroundFocused = false
                        controller.previewVoice(Self.previewSample)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(needsCloudSetup)
                    .accessibilityIdentifier("compact-reader-sample")
                } else {
                    playbackButton.disabled(needsCloudSetup && !isPlaygroundBusy)
                }
            }
        }
    }

    static let previewSample = "I’ll send the revised deck after our call tomorrow."

    private var compactControls: some View {
        VStack(spacing: DS.Spacing.medium) {
            CompactTitle(page: .reader, shortcut: controller.shortcut.display, enabled: $controller.isEnabled)
            if !autocomplete.isPermissionGranted {
                Button("Grant Accessibility access to read selections…") { autocomplete.requestPermission() }
            }
            VStack(spacing: 0) {
                compactSpeechEngine
                if needsCloudSetup {
                    openAICredentialRow
                }
                Divider()
                DSSettingRow("Voice") {
                    if controller.speechProvider == .appleOnDevice {
                        appleVoicePicker
                    } else {
                        openAIVoicePicker
                    }
                }
                .frame(minHeight: 42)
                Divider()
                DSSettingRow("Speaking rate") {
                    Slider(value: $controller.rate, in: Preferences.readerRateRange)
                        .frame(width: 160).accessibilityLabel("Speaking rate")
                    Text(controller.speedLabel)
                        .monospacedDigit()
                        .frame(width: 48, alignment: .trailing)
                }
                .frame(minHeight: 42)
                Divider()
                DSToggleRow(
                    title: "Summarize first",
                    detail: "Condense long selections before reading.",
                    isOn: Binding(
                        get: { controller.deliveryMode == .summarizeWhenHelpful },
                        set: { controller.deliveryMode = $0 ? .summarizeWhenHelpful : .verbatim }
                    )
                )
                .frame(minHeight: 52)
            }
            .padding(.horizontal, DS.Spacing.large)
            .compactSurface()

            compactPreview
            CompactWritingEngine(page: .reader)
                .id(NavigationFocus.readerListening.scrollTarget)
        }
    }
}
