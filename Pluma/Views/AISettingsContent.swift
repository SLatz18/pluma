import SwiftUI

protocol CloudEngineChoice: CaseIterable, Hashable {
    static var openAI: Self { get }
    var title: String { get }
}

extension DictationProviderChoice: CloudEngineChoice {}
extension CleanupProviderChoice: CloudEngineChoice {}
extension ReaderSpeechProviderChoice: CloudEngineChoice {}

struct CloudEnginePicker<Choice: CloudEngineChoice>: View {
    let title: String
    @Binding var selection: Choice
    @EnvironmentObject private var credentials: OpenAICredentials

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(Array(Choice.allCases), id: \.self) { choice in
                Text(choice == .openAI ? credentials.cloudTitle : choice.title)
                    .tag(choice)
                    .disabled(choice == .openAI && !credentials.isEndpointEntryValid)
            }
        }
        .labelsHidden()
    }
}

private struct OllamaModelPicker: View {
    @EnvironmentObject private var model: RewriteViewModel

    var body: some View {
        let selection = Binding(get: { model.ollamaModel }, set: { model.setOllamaModel($0) })
        Group {
            if model.availableOllamaModels.isEmpty {
                TextField("Ollama model", text: selection)
                    .textFieldStyle(.roundedBorder)
            } else {
                Picker("Ollama model", selection: selection) {
                    ForEach(model.ollamaModelOptions, id: \.self) { name in
                        Text(model.availableOllamaModels.contains(name) ? name : "\(name) (not installed)")
                            .tag(name)
                    }
                }
                .labelsHidden()
            }
        }
        .frame(width: DS.Control.providerWidth)
        .help("Shared by writing and speech cleanup. \(model.ollamaModel)")
    }
}

struct CleanupModelControl: View {
    @EnvironmentObject private var dictation: DictationController
    @EnvironmentObject private var model: RewriteViewModel

    var body: some View {
        switch dictation.cleanupProvider {
        case .appleOnDevice:
            EmptyView()
        case .ollama:
            OllamaModelPicker()
                .task { await model.refreshCleanupModels() }
        case .openAI:
            Picker("Cleanup model", selection: $dictation.openAIModel) {
                ForEach(OpenAIChatModel.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .labelsHidden()
            .frame(width: DS.Control.providerWidth)
        }
    }
}

/// Advanced AI settings and the three tool pages share one writing provider.
private struct WritingEnginePicker: View {
    let title: String
    @EnvironmentObject private var model: RewriteViewModel

    var body: some View {
        Picker(title, selection: Binding(
            get: { model.provider },
            set: { model.selectProvider($0) }
        )) {
            ForEach(RewriteProviderChoice.allCases) { provider in
                Label(provider.title, systemImage: provider.symbolName)
                    .tag(provider)
            }
        }
        .labelsHidden()
        .frame(width: DS.Control.providerWidth)
    }
}

struct CompactWritingEngine: View {
    let page: MainPage

    private var title: String { page == .reader ? "Summary engine" : "Writing engine" }

    private var sharedWith: String {
        switch page {
        case .rewrite: "Also used for Autocomplete and Reader summaries."
        case .autocomplete: "Also used for Rewrite and Reader summaries."
        default: "Also used for Rewrite and Autocomplete."
        }
    }

    private var returnFocus: NavigationFocus? {
        switch page {
        case .rewrite: .rewriteModel
        case .reader: .readerListening
        default: nil
        }
    }

    var body: some View {
        HStack(spacing: DS.Spacing.medium) {
            Image(systemName: "sparkles")
                .foregroundStyle(DS.Compact.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DS.Spacing.xSmall) {
                Text(title).font(.body.weight(.medium))
                Text(sharedWith).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            WritingEnginePicker(title: title)
                .accessibilityHint(sharedWith)
                .accessibilityIdentifier("compact-\(page.rawValue)-writing-engine")
            CompactModelSettingsLink(page: page, returnFocus: returnFocus)
        }
    }
}

struct CompactModelSettingsLink: View {
    let page: MainPage
    let returnFocus: NavigationFocus?

    var body: some View {
        Button {
            MainNavigation.shared.navigate(
                to: .ai,
                returningTo: page,
                returnFocus: returnFocus
            )
        } label: {
            Image(systemName: "chevron.right")
                .font(.caption.weight(.medium))
                .frame(width: 30, height: 29)
                .background(.white.opacity(0.035), in: Capsule())
                .overlay(Capsule().strokeBorder(DS.Compact.border))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(DS.Compact.accent)
        .help("Manage AI settings and models")
        .accessibilityLabel("Manage AI settings and models")
        .accessibilityIdentifier("compact-\(page.rawValue)-model-settings")
    }
}

/// The editable control center for choices that determine which AI service a
/// feature calls. Every picker binds to the owning feature controller; this
/// view does not mirror selections into local state.
struct AISettingsContent: View {
    @EnvironmentObject private var model: RewriteViewModel
    @EnvironmentObject private var dictation: DictationController
    @EnvironmentObject private var reader: ReaderController
    @EnvironmentObject private var credentials: OpenAICredentials

    @ObservedObject private var navigation = MainNavigation.shared
    @State private var keyDraft = ""
    @State private var isReplacingKey = false
    @FocusState private var isKeyFieldFocused: Bool

    var body: some View {
        Group {
            cloudAccessSection
            writingSection
            dictationSection
            readerSection
        }
        .task {
            await model.refreshStatus()
            if credentials.state.needsValidation {
                await credentials.validate()
            }
        }
        .onAppear { applyNavigationFocus(navigation.focus) }
        .onChange(of: navigation.focus) { _, focus in
            applyNavigationFocus(focus)
        }
        // Switching destinations makes the model catalog, dictation readiness,
        // and writing status describe the wrong server — refresh them all.
        .onChange(of: credentials.useCustomEndpoint) {
            refreshCredentialDependents()
        }
    }

    private var cloudAccessSection: some View {
        DSSection(
            "Cloud access",
            detail: "Transcription, cleanup, replies and speech share one endpoint and API key. Pluma never shows the saved key.",
            identifier: NavigationFocus.aiOpenAIKey.scrollTarget
        ) {
            VStack(spacing: 0) {
                // Endpoint first: the key's meaning — and every check verdict —
                // depends on which destination is selected.
                DSSettingRow(
                    "Endpoint",
                    detail: credentials.useCustomEndpoint
                        ? "An OpenAI-compatible service you run or trust. pluma appends the standard API paths."
                        : "Requests go to OpenAI's API."
                ) {
                    Picker("Endpoint", selection: $credentials.useCustomEndpoint) {
                        Text("OpenAI").tag(false)
                        Text("Custom URL").tag(true)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 220)
                    .accessibilityIdentifier("ai-endpoint-choice")
                }

                if credentials.useCustomEndpoint {
                    HStack(spacing: DS.Spacing.small) {
                        if !credentials.isEndpointEntryValid {
                            DSBadge(text: "Enter an HTTPS URL", tone: .attention, systemImage: "exclamationmark.triangle")
                        }
                        TextField(
                            "https://example.com/openai/v1",
                            text: $credentials.endpointBaseURLString
                        )
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("ai-endpoint-url")
                        .onSubmit { refreshCredentialDependents() }
                    }
                    .padding(.vertical, 6)
                }

                DSRowDivider()

                DSSettingRow("API key", detail: credentials.state.detail) {
                    if credentials.state == .checking {
                        ProgressView()
                            .controlSize(.small)
                    }
                    DSBadge(
                        text: credentials.state.title,
                        tone: credentialTone,
                        systemImage: credentialSymbol
                    )
                }

                DSRowDivider()

                if credentials.hasKey, !isReplacingKey {
                    HStack(spacing: DS.Spacing.small) {
                        Button("Replace…") {
                            isReplacingKey = true
                            focusKeyField()
                        }
                        Button("Check") {
                            Task { await checkCredentialAndRefreshDependents() }
                        }
                        .disabled(credentials.state == .checking || !credentials.isEndpointEntryValid)
                        Spacer()
                        Button("Remove", role: .destructive) {
                            credentials.remove()
                            keyDraft = ""
                            refreshCredentialDependents()
                        }
                    }
                } else {
                    HStack(spacing: DS.Spacing.small) {
                        SecureField("API key", text: $keyDraft)
                            .textFieldStyle(.roundedBorder)
                            .focused($isKeyFieldFocused)
                            .accessibilityIdentifier("ai-openai-key")
                        Button("Save") {
                            Task { await saveCredential() }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(
                            keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                || credentials.state == .checking || !credentials.isEndpointEntryValid
                        )
                        if credentials.hasKey {
                            Button("Cancel") {
                                keyDraft = ""
                                isReplacingKey = false
                            }
                        }
                    }
                }

                DSRowDivider()

                DSSettingRow("Stored in") {
                    DSBadge(text: "macOS Keychain", tone: .success, systemImage: "lock.fill")
                }

                if let age = keyAgeDays {
                    DSRowDivider()
                    DSStatusIndicator(
                        tone: credentials.isEndpointCustom && age >= 28 ? .attention : .neutral,
                        text: credentials.isEndpointCustom && age >= 28
                            ? "Key saved \(age) days ago — endpoints that rotate keys may reject it now."
                            : "Key saved \(age == 0 ? "today" : "\(age) days ago")."
                    )
                }
            }
            .dsCard()
        }
        .id(NavigationFocus.aiOpenAIKey.scrollTarget)
    }

    private var keyAgeDays: Int? {
        guard credentials.hasKey, let savedAt = credentials.keySavedAt else { return nil }
        return max(0, Calendar.current.dateComponents([.day], from: savedAt, to: Date()).day ?? 0)
    }

    private var writingSection: some View {
        DSSection(
            "Writing and Reader summaries",
            detail: "Rewrite, Autocomplete and Reader summaries share Apple Intelligence or a local Ollama model.",
            identifier: NavigationFocus.aiWriting.scrollTarget
        ) {
            VStack(spacing: 0) {
                DSSettingRow("Engine") {
                    WritingEnginePicker(title: "Writing engine")
                        .accessibilityIdentifier("ai-writing-engine")
                }

                if model.provider == .ollama {
                    DSRowDivider()
                    DSSettingRow("Model", detail: "Shared with speech cleanup when it uses Ollama.") {
                        OllamaModelPicker()
                    }
                }

                DSRowDivider()
                DSSettingRow("Data path") {
                    dataPathBadge(
                        text: model.provider == .appleIntelligence ? "On device" : "Local loopback",
                        isCloud: false
                    )
                }

                DSRowDivider()
                DSStatusIndicator(
                    tone: model.status.isReady ? .success : .attention,
                    text: model.status.title
                )

                DSRowDivider()
                DSSettingRow("Open feature") {
                    HStack(spacing: DS.Spacing.small) {
                        Button("Rewrite") {
                            openFeature(.rewrite, focus: .rewriteModel, returnFocus: .aiWriting)
                        }
                        Button("Reader") {
                            openFeature(.reader, focus: .readerListening, returnFocus: .aiWriting)
                        }
                    }
                }
            }
            .dsCard()
        }
        .id(NavigationFocus.aiWriting.scrollTarget)
    }

    private var dictationSection: some View {
        DSSection(
            "Dictation",
            detail: "Transcription and post-transcription cleanup are separate choices.",
            identifier: NavigationFocus.aiDictation.scrollTarget
        ) {
            VStack(spacing: 0) {
                subsectionLabel("Transcription")
                DSRowDivider()
                DSSettingRow("Engine", detail: dictation.provider.detail) {
                    CloudEnginePicker(title: "Transcription engine", selection: $dictation.provider)
                        .frame(width: DS.Control.providerWidth)
                        .disabled(dictation.activity == .listening || dictation.activity == .tidying)
                        .accessibilityIdentifier("ai-dictation-transcription-engine")
                }

                DSRowDivider()
                DSSettingRow("Model", detail: "The transcription engine determines the model.") {
                    DSBadge(
                        text: dictation.provider == .openAI
                            ? OpenAITranscriptionEngine.liveModel
                            : "Apple Speech",
                        systemImage: "waveform"
                    )
                }

                DSRowDivider()
                DSSettingRow("Data path") {
                    dataPathBadge(
                        text: dictation.provider == .openAI
                            ? "Audio to \(OpenAIEndpoint.destinationName())"
                            : "On device",
                        isCloud: dictation.provider == .openAI
                    )
                }

                DSRowDivider()
                subsectionLabel("Cleanup and draft replies")
                DSRowDivider()
                DSSettingRow("Engine", detail: dictation.cleanupProvider.detail) {
                    CloudEnginePicker(title: "Cleanup engine", selection: $dictation.cleanupProvider)
                        .frame(width: DS.Control.providerWidth)
                        .disabled(dictation.activity == .listening || dictation.activity == .tidying)
                        .accessibilityIdentifier("ai-dictation-cleanup-engine")
                }

                if dictation.cleanupProvider != .appleOnDevice {
                    DSRowDivider()
                    DSSettingRow("Model", detail: dictation.cleanupProvider == .ollama ? "Shared with writing when it uses Ollama." : nil) {
                        CleanupModelControl()
                            .disabled(dictation.activity == .listening || dictation.activity == .tidying)
                    }
                }

                DSRowDivider()
                DSSettingRow("Data path") {
                    dataPathBadge(
                        text: dictation.cleanupProvider == .openAI
                            ? "Text to \(OpenAIEndpoint.destinationName())"
                            : dictation.cleanupProvider == .ollama ? "Local loopback" : "On device",
                        isCloud: dictation.cleanupProvider == .openAI
                    )
                }

                DSRowDivider()
                DSSettingRow("Open feature") {
                    Button("Dictation") {
                        openFeature(
                            .dictation,
                            focus: .dictationEngines,
                            returnFocus: .aiDictation
                        )
                    }
                    .accessibilityIdentifier("ai-open-dictation")
                }
            }
            .dsCard()
        }
        .id(NavigationFocus.aiDictation.scrollTarget)
    }

    private var readerSection: some View {
        DSSection(
            "Reader speech",
            detail: "Choose how to speak the final text. Summaries use the writing engine.",
            identifier: NavigationFocus.aiReader.scrollTarget
        ) {
            VStack(spacing: 0) {
                DSSettingRow("Engine", detail: reader.speechProvider.detail) {
                    CloudEnginePicker(title: "Speech engine", selection: $reader.speechProvider)
                        .frame(width: DS.Control.providerWidth)
                        .accessibilityIdentifier("ai-reader-speech-engine")
                }

                if reader.speechProvider == .openAI {
                    DSRowDivider()
                    DSSettingRow("Model", detail: reader.selectedOpenAIModelDetail) {
                        Picker("Speech model", selection: $reader.openAITTSModelID) {
                            ForEach(reader.openAIModels) { option in
                                Text(option.title).tag(option.id)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 200)
                        modelRefreshButton(
                            help: "Re-query available TTS models from the endpoint. The voice list updates to match the selected model.",
                            isRefreshing: reader.isRefreshingOpenAICatalog,
                            isEnabled: credentials.hasKey && credentials.isEndpointEntryValid
                        ) {
                            reader.refreshOpenAITTSCatalog()
                        }
                    }
                }

                DSRowDivider()
                DSSettingRow(
                    "Voice",
                    detail: reader.speechProvider == .openAI
                        ? "Voices supported by the selected model."
                        : nil
                ) {
                    readerVoiceControl
                }

                DSRowDivider()
                DSSettingRow("Data path") {
                    dataPathBadge(
                        text: readerDataPathText,
                        isCloud: !reader.speechProvider.isLocal
                    )
                }

                DSRowDivider()
                DSSettingRow("Preview voice", detail: "Speaks a fixed sample without reading another app.") {
                    Button(reader.isSpeaking ? "Stop" : "Preview") {
                        if reader.isSpeaking {
                            reader.stopSpeaking()
                        } else {
                            reader.previewVoice()
                        }
                    }
                    .disabled(!reader.isSpeaking && reader.speechProvider == .openAI && (!credentials.hasKey || !credentials.isEndpointEntryValid))
                    .accessibilityIdentifier("ai-preview-reader-voice")
                }

                if reader.speechProvider == .openAI,
                   let status = reader.openAICatalogStatus {
                    DSRowDivider()
                    DSStatusIndicator(
                        tone: credentials.hasKey ? .neutral : .attention,
                        text: status
                    )
                }

                DSRowDivider()
                DSSettingRow("Open feature") {
                    Button("Reader") {
                        openFeature(.reader, focus: .readerSpeech, returnFocus: .aiReader)
                    }
                    .accessibilityIdentifier("ai-open-reader")
                }
            }
            .dsCard()
        }
        .id(NavigationFocus.aiReader.scrollTarget)
    }


    @ViewBuilder
    private var readerVoiceControl: some View {
        switch reader.speechProvider {
        case .appleOnDevice:
            Picker("Apple voice", selection: $reader.voiceIdentifier) {
                Text("System default").tag("")
                ForEach(reader.voiceSections, id: \.tier) { section in
                    Section(section.title) {
                        ForEach(section.voices, id: \.identifier) { voice in
                            Text(ReaderVoiceCatalog.pickerLabel(name: voice.name, languageCode: voice.language))
                                .tag(voice.identifier)
                        }
                    }
                }
            }
            .labelsHidden()
            .frame(width: 220)
        case .openAI:
            Picker("Cloud voice", selection: $reader.openAIVoiceID) {
                ForEach(reader.openAIVoiceOptions) { option in
                    Text(option.title).tag(option.id)
                }
            }
            .labelsHidden()
            .frame(width: DS.Control.providerWidth)
        }
    }

    @ViewBuilder
    private func modelRefreshButton(
        help: String,
        isRefreshing: Bool,
        isEnabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        if isRefreshing {
            ProgressView()
                .controlSize(.small)
        } else {
            Button(action: action) {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help(help)
            .disabled(!isEnabled)
        }
    }

    private var readerDataPathText: String {
        switch reader.speechProvider {
        case .appleOnDevice: "On device"
        case .openAI: "Text to \(OpenAIEndpoint.destinationName())"
        }
    }

    private func subsectionLabel(_ title: String) -> some View {
        HStack {
            Text(title)
                .font(DS.meta.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer()
        }
    }

    private func dataPathBadge(text: String, isCloud: Bool) -> some View {
        DSBadge(
            text: text,
            tone: isCloud ? .attention : .success,
            systemImage: isCloud ? "cloud" : "lock.shield"
        )
    }

    private var credentialTone: DS.Tone {
        switch credentials.state {
        case .ready: .success
        case .missing, .stored, .checking, .offline, .unavailable: .attention
        case .invalid, .keychainFailure: .failure
        }
    }

    private var credentialSymbol: String {
        switch credentials.state {
        case .ready: "checkmark.seal.fill"
        case .checking: "arrow.triangle.2.circlepath"
        case .invalid, .keychainFailure: "exclamationmark.triangle.fill"
        case .offline, .unavailable: "wifi.exclamationmark"
        case .missing, .stored: "key"
        }
    }

    private func saveCredential() async {
        await credentials.save(keyDraft)
        if credentials.hasKey {
            keyDraft = ""
            isReplacingKey = false
        }
        refreshCredentialDependents()
    }

    private func checkCredentialAndRefreshDependents() async {
        await credentials.validate()
        refreshCredentialDependents()
    }

    private func refreshCredentialDependents() {
        Task { await dictation.prepare() }
        if reader.speechProvider == .openAI { reader.refreshOpenAITTSCatalog() }
    }

    private func openFeature(
        _ page: MainPage,
        focus: NavigationFocus?,
        returnFocus: NavigationFocus
    ) {
        navigation.navigate(
            to: page,
            focus: focus,
            returningTo: .ai,
            returnFocus: returnFocus
        )
    }

    private func applyNavigationFocus(_ focus: NavigationFocus?) {
        guard focus == .aiOpenAIKey else { return }
        if credentials.hasKey {
            isReplacingKey = true
        }
        focusKeyField()
    }

    private func focusKeyField() {
        Task { @MainActor in
            await Task.yield()
            isKeyFieldFocused = true
        }
    }
}
