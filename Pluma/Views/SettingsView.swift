import AppKit
import SwiftUI

enum SettingsDestination: String, CaseIterable, Identifiable {
    case general
    case ai
    case writing
    case privacy

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .ai: "AI"
        case .writing: "Writing"
        case .privacy: "Privacy"
        }
    }

    var symbolName: String {
        switch self {
        case .general: "gear"
        case .ai: "sparkles"
        case .writing: "brain"
        case .privacy: "hand.raised"
        }
    }

    /// The sidebar page carrying this destination. Settings are ordinary main
    /// window pages — there is no separate Settings window.
    var mainPage: MainPage {
        switch self {
        case .general: .general
        case .ai: .ai
        case .writing: .writing
        case .privacy: .privacy
        }
    }

    var subtitle: String {
        switch self {
        case .general: "Caps Lock shortcuts, where notices appear, and how pluma starts."
        case .ai: "Engines, models, voices, and OpenAI access for every feature."
        case .writing: "Context, memory, and style shared across features that write or summarize."
        case .privacy: "Where text goes, what pluma can access, and what it stores."
        }
    }
}

/// One settings destination rendered as an ordinary main-window page, so
/// settings navigate exactly like features do.
struct SettingsPageView: View {
    let destination: SettingsDestination

    @EnvironmentObject private var model: RewriteViewModel
    @EnvironmentObject private var autocomplete: AutocompleteCoordinator
    @EnvironmentObject private var dictation: DictationController
    @EnvironmentObject private var reader: ReaderController
    @EnvironmentObject private var memory: MemoryStore
    @EnvironmentObject private var spellMemory: SpellMemoryStore
    @EnvironmentObject private var styleProfile: StyleProfileStore
    @EnvironmentObject private var developer: DeveloperMode
    @EnvironmentObject private var capsLock: CapsLockExpander
    @ObservedObject private var navigation = MainNavigation.shared

    @AppStorage(Preferences.classicSidebarKey) private var classicSidebar = false
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var launchAtLoginError: String?
    @State private var statusPlacement = Preferences.statusPlacement()
    @State private var showImporter = false
    @State private var showStyleEditor = false
    @State private var importError: String?
    @State private var clearTarget: ClearTarget?

    private enum ClearTarget: String, Identifiable {
        case memory
        case spellMemory
        case profile

        var id: String { rawValue }
    }

    var body: some View {
        DSPage(
            title: destination.title,
            subtitle: destination.subtitle,
            scrollTarget: pageScrollTarget,
            pageIdentifier: "settings-\(destination.rawValue)",
            showsCompactTitle: true
        ) {
            switch destination {
            case .general:
                generalContent
            case .ai:
                DSContextualBackLink(page: .ai)
                AISettingsContent()
            case .writing:
                writingContent
            case .privacy:
                privacyContent
            }
        }
        .task {
            await model.refreshStatus()
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.plainText],
            allowsMultipleSelection: false,
            onCompletion: importStyleProfile
        )
        .sheet(isPresented: $showStyleEditor) {
            StyleProfileEditorSheet(store: styleProfile)
        }
        .confirmationDialog(
            clearDialogTitle,
            isPresented: Binding(
                get: { clearTarget != nil },
                set: { if !$0 { clearTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Clear", role: .destructive) {
                switch clearTarget {
                case .memory:
                    memory.clear()
                    autocomplete.clearMemory()
                case .spellMemory:
                    spellMemory.clear()
                    autocomplete.clearSpellMemory()
                case .profile:
                    styleProfile.clear()
                case nil:
                    break
                }
                clearTarget = nil
            }
            Button("Cancel", role: .cancel) {
                clearTarget = nil
            }
        } message: {
            Text("This removes the selected local writing data from this Mac and cannot be undone.")
        }
    }

    private var pageScrollTarget: String? {
        guard navigation.focus?.page == destination.mainPage else { return nil }
        return navigation.focus?.scrollTarget
    }

    private var clearDialogTitle: String {
        switch clearTarget {
        case .memory: "Clear all remembered phrases?"
        case .spellMemory: "Clear remembered spelling corrections?"
        case .profile: "Clear the style profile?"
        case nil: "Clear local data?"
        }
    }

    private var generalContent: some View {
        Group {
            DSToggleRow(
                title: "Use classic sidebar",
                detail: "Show the original full window. Turn off to return to Compact.",
                isOn: $classicSidebar
            )
            .accessibilityIdentifier("classic-sidebar-flag")
            .dsCard()

            DSSection(
                "Caps Lock",
                detail: "Hold Caps Lock with a shortcut key. Choose below what happens when you tap Caps Lock on its own."
            ) {
                VStack(spacing: 0) {
                    DSToggleRow(
                        title: "Use Caps Lock for shortcuts",
                        detail: "Hold Caps Lock with a letter instead of installing Hyperkey. Off restores normal Caps Lock on a clean quit; use Restore if Caps feels stuck after a crash.",
                        isOn: capsShortcutsBinding
                    )

                    if Preferences.capsShortcutsEnabled() {
                        DSRowDivider()
                        DSSettingRow("Caps chord") {
                            Picker("Caps chord", selection: capsChordBinding) {
                                Text("⌃⌥⌘").tag(false)
                                Text("⌃⌥⌘⇧").tag(true)
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(width: 160)
                        }

                        DSRowDivider()
                        DSToggleRow(
                            title: "Tap Caps for Caps Lock",
                            detail: "A quick Caps tap toggles real Caps Lock (LED included). Off makes Caps modifier-only.",
                            isOn: capsTapTogglesBinding
                        )

                        DSRowDivider()
                        capsStatusRow
                    }

                    if Preferences.capsShortcutsEnabled() || capsLock.remapPresentCache {
                        DSRowDivider()
                        HStack {
                            Spacer()
                            Button("Restore Caps Lock") {
                                capsLock.restoreCapsLock()
                            }
                        }
                        .padding(.horizontal, DS.Spacing.medium)
                        .padding(.vertical, DS.Spacing.small)
                    }
                }
                .dsCard()
            }

            DSSection("App behavior") {
                VStack(spacing: 0) {
                    DSToggleRow(
                        title: "Launch at login",
                        detail: "Keep pluma available from the menu bar after you sign in.",
                        isOn: launchAtLoginBinding
                    )

                    if let launchAtLoginError {
                        DSRowDivider()
                        DSNoticeRow(
                            systemImage: "exclamationmark.triangle",
                            tint: .red,
                            text: launchAtLoginError
                        )
                    }

                    DSRowDivider()

                    DSSettingRow(
                        "Status notices",
                        detail: "Choose where progress and notices appear. The listening meter and inline shortcuts stay at the bottom of the active display."
                    ) {
                        Picker("Status notices", selection: statusPlacementBinding) {
                            ForEach(StatusPlacement.allCases, id: \.self) { placement in
                                Text(placement.title).tag(placement)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(width: 156)
                    }

                    DSRowDivider()

                    DSToggleRow(
                        title: "Developer mode",
                        detail: "Adds the hidden Developer page with diagnostics and component inspection.",
                        isOn: developerModeBinding
                    )
                }
                .dsCard()
            }
        }
    }

    @ViewBuilder
    private var capsStatusRow: some View {
        switch capsLock.status {
        case .active:
            DSStatusIndicator(tone: .success, text: "Active — Caps Lock is the shortcut modifier")
        case .pausedHyperkeyRunning:
            DSStatusIndicator(
                tone: .neutral,
                text: "Paused — Hyperkey or Superkey is running"
            )
        case .needsPermission:
            HStack(spacing: DS.Spacing.medium) {
                DSStatusIndicator(
                    tone: .attention,
                    text: capsLock.lastError
                        ?? "Needs Accessibility and Input Monitoring in System Settings"
                )
                Button("Fix permissions…") {
                    let center = PermissionCenter.shared
                    center.refresh()
                    let missing = [PermissionKind.accessibility, .inputMonitoring]
                        .filter { !center.isGranted($0) }
                    if missing.isEmpty {
                        // Both look granted yet the tap still failed: the
                        // grant is probably tied to an older build of pluma.
                        NSWorkspace.shared.open(PermissionKind.inputMonitoring.settingsURL)
                    } else {
                        PermissionGuideController.shared.begin(kinds: missing)
                    }
                }
                .accessibilityIdentifier("caps-fix-permissions")
            }
        case .off:
            DSStatusIndicator(tone: .neutral, text: "Off")
        }
    }

    private var capsShortcutsBinding: Binding<Bool> {
        Binding(
            get: { Preferences.capsShortcutsEnabled() },
            set: { newValue in
                Preferences.setCapsShortcutsEnabled(newValue)
                capsLock.applySettingsChange()
            }
        )
    }

    private var capsChordBinding: Binding<Bool> {
        Binding(
            get: { Preferences.capsChordIncludesShift() },
            set: { newValue in
                Preferences.setCapsChordIncludesShift(newValue)
                capsLock.applySettingsChange()
            }
        )
    }

    private var capsTapTogglesBinding: Binding<Bool> {
        Binding(
            get: { Preferences.capsTapTogglesCapsLock() },
            set: { newValue in
                Preferences.setCapsTapTogglesCapsLock(newValue)
                capsLock.applySettingsChange()
            }
        )
    }

    private var writingContent: some View {
        Group {
            DSSection("Context and personalization") {
                VStack(spacing: 0) {
                    DSToggleRow(
                        title: "Screen context",
                        detail: "Read terms near the cursor to improve suggestions and dictation. Screen contents are never stored.",
                        isOn: $autocomplete.screenContextEnabled
                    )
                    DSRowDivider()
                    DSToggleRow(
                        title: "Conversation awareness",
                        detail: "Read the visible conversation thread (Slack, Mail, Messages) to draft replies and keep suggestions on-topic. Uses Accessibility, with the screen as fallback. Read once per request, never stored.",
                        isOn: $autocomplete.conversationContextEnabled,
                        disabled: !autocomplete.screenContextEnabled
                    )
                    DSRowDivider()
                    DSToggleRow(
                        title: "Learn my style",
                        detail: "Store accepted suggestions locally to steer future writing.",
                        isOn: $autocomplete.memoryEnabled
                    )
                }
                .dsCard()
            }

            DSSection("Style profile") {
                VStack(alignment: .leading, spacing: DS.Spacing.medium) {
                    Text(
                        styleProfile.isEmpty
                            ? "Import a plain-text writing guide to steer completions. Frontmatter is removed on import."
                            : "A \(styleProfile.text.count)-character profile guides every completion."
                    )
                    .font(DS.cardBody)
                    .foregroundStyle(.secondary)

                    HStack {
                        Button("Import from File…") { showImporter = true }
                        if !styleProfile.isEmpty {
                            Button("Edit…") { showStyleEditor = true }
                            Button("Clear…", role: .destructive) { clearTarget = .profile }
                        }
                        if let importError {
                            Text(importError)
                                .font(DS.meta)
                                .foregroundStyle(.red)
                        }
                    }
                }
                .dsCard()
            }
        }
    }

    private var privacyContent: some View {
        Group {
            DSSection("Processing paths") {
                VStack(spacing: 0) {
                    processingRow(
                        title: "Rewrite and autocomplete",
                        value: model.provider == .appleIntelligence
                            ? "On-device with Apple Intelligence"
                            : "Local loopback through Ollama"
                    )
                    DSRowDivider()
                    processingRow(
                        title: "Dictation audio",
                        value: dictation.provider == .openAI
                            ? "Sent to \(OpenAIEndpoint.destinationName()) for transcription"
                            : "Transcribed on this Mac"
                    )
                    DSRowDivider()
                    processingRow(
                        title: "Reader",
                        value: readerProcessingPath
                    )
                    DSRowDivider()
                    processingRow(
                        title: "Transcript cleanup",
                        value: cleanupPath
                    )
                }
                .dsCard()
            }

            DSSection("Permissions") {
                VStack(spacing: 0) {
                    permissionRow(
                        title: "Accessibility",
                        granted: autocomplete.isPermissionGranted,
                        detail: "Reads focused text fields, speaks or rewrites the selection, and inserts results."
                    ) {
                        autocomplete.requestPermission()
                    }
                    DSRowDivider()
                    permissionRow(
                        title: "Screen Recording",
                        granted: autocomplete.isScreenContextPermitted,
                        detail: "Optional. Reads visible terms when Screen context is on."
                    ) {
                        autocomplete.requestScreenContextPermission()
                    }
                    DSRowDivider()
                    permissionRow(
                        title: "Microphone",
                        granted: dictation.isMicPermitted,
                        detail: "Required only for Dictation."
                    ) {
                        Task { await dictation.requestMicrophonePermission() }
                    }
                }
                .dsCard()
            }

            DSSection("Stored data") {
                VStack(spacing: 0) {
                    dataRow(
                        title: "Style memory",
                        value: "\(memory.count) of 300 phrases",
                        clear: memory.count > 0 ? { clearTarget = .memory } : nil
                    )
                    DSRowDivider()
                    dataRow(
                        title: "Spelling memory",
                        value: "\(spellMemory.count) of \(SpellMemoryStore.maxEntries) corrections",
                        clear: spellMemory.count > 0 ? { clearTarget = .spellMemory } : nil
                    )
                    DSRowDivider()
                    dataRow(
                        title: "Style profile",
                        value: styleProfile.isEmpty
                            ? "Not stored"
                            : "\(styleProfile.text.count) characters",
                        clear: styleProfile.isEmpty ? nil : { clearTarget = .profile }
                    )
                    DSRowDivider()
                    DSSettingRow(
                        "Audio and transcripts",
                        detail: "Never persisted by pluma."
                    ) {
                        DSBadge(text: "Not stored", tone: .success)
                    }
                }
                .dsCard()

                DisclosureGroup("Advanced") {
                    HStack {
                        Button("Reveal style memory in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([memory.url])
                        }
                        Button("Reveal spelling memory") {
                            NSWorkspace.shared.activateFileViewerSelecting([spellMemory.url])
                        }
                        Spacer()
                        Button("Open Diagnostics Log") {
                            NSWorkspace.shared.open(DebugLog.url)
                        }
                    }
                    .padding(.top, DS.Spacing.small)
                }
                .font(DS.meta)
            }
        }
    }

    private func processingRow(title: String, value: String) -> some View {
        DSSettingRow(title) {
            Text(value)
                .font(DS.meta)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }

    private func permissionRow(
        title: String,
        granted: Bool,
        detail: String,
        action: @escaping () -> Void
    ) -> some View {
        DSSettingRow(title, detail: detail) {
            if granted {
                DSBadge(text: "Granted", tone: .success, systemImage: "checkmark")
            } else {
                Button("Grant…", action: action)
            }
        }
    }

    private func dataRow(
        title: String,
        value: String,
        clear: (() -> Void)?
    ) -> some View {
        DSSettingRow(title) {
            HStack(spacing: DS.Spacing.small) {
                Text(value)
                    .font(DS.meta)
                    .foregroundStyle(.secondary)
                if let clear {
                    Button("Clear…", role: .destructive, action: clear)
                        .controlSize(.small)
                }
            }
        }
    }

    private var readerProcessingPath: String {
        switch reader.speechProvider {
        case .appleOnDevice: "Spoken on this Mac. Text is not stored."
        case .openAI: "Text sent to the configured cloud endpoint for speech. Not stored by pluma."
        }
    }

    private var cleanupPath: String {
        guard dictation.cleanupEnabled else { return "Off; raw transcript is inserted" }
        return dictation.cleanupProvider.isLocal
            ? "Runs on this Mac"
            : "Transcript sent to \(OpenAIEndpoint.destinationName())"
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { launchAtLogin },
            set: { newValue in
                do {
                    try LaunchAtLogin.set(newValue)
                    launchAtLogin = LaunchAtLogin.isEnabled
                    launchAtLoginError = nil
                } catch {
                    launchAtLoginError = "Couldn't update login items: \(error.localizedDescription)"
                }
            }
        )
    }

    private var statusPlacementBinding: Binding<StatusPlacement> {
        Binding(
            get: { statusPlacement },
            set: { newValue in
                Preferences.setStatusPlacement(newValue)
                statusPlacement = newValue
            }
        )
    }

    private var developerModeBinding: Binding<Bool> {
        Binding(
            get: { developer.isUnlocked },
            set: { developer.setUnlocked($0) }
        )
    }

    private func importStyleProfile(_ result: Result<[URL], any Error>) {
        guard case .success(let urls) = result, let url = urls.first else { return }
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        do {
            try styleProfile.importContents(of: url)
            importError = nil
        } catch {
            importError = "Import failed: \(error.localizedDescription)"
        }
    }
}

struct StyleProfileEditorSheet: View {
    let store: StyleProfileStore

    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.medium) {
            Text("Style profile")
                .font(DS.cardTitle)
            Text("Up to \(StyleProfileStore.maxCharacters) characters; longer text is truncated.")
                .font(DS.meta)
                .foregroundStyle(.secondary)

            DSInset {
                TextEditor(text: $draft)
                    .font(.body)
                    .scrollContentBackground(.hidden)
            }

            HStack {
                Text("\(draft.count) characters")
                    .font(DS.meta)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Save") {
                    store.setText(draft)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(DS.pagePadding)
        .frame(width: 540, height: 440)
        .onAppear { draft = store.text }
    }
}
