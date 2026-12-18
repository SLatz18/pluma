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

/// The gear opens a collapsed list. A link from a tool opens just its section.
enum CompactSettingsGroup: String, CaseIterable {
    case ai, writing, keyboard, privacy, developer

    init?(destination: SettingsDestination) {
        switch destination {
        case .general: return nil
        case .ai: self = .ai
        case .writing: self = .writing
        case .privacy: self = .privacy
        }
    }
}

/// One settings destination rendered as an ordinary main-window page, so
/// settings navigate exactly like features do.
struct SettingsPageView: View {
    let destination: SettingsDestination

    @Environment(\.compactWindow) private var compact
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var permissions = PermissionCenter.shared
    @State private var expandedGroup: CompactSettingsGroup?

    init(destination: SettingsDestination) {
        self.destination = destination
        _expandedGroup = State(initialValue: CompactSettingsGroup(destination: destination))
    }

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
        Group {
            if compact {
                compactSettings
            } else {
                destinationPage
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

    private var destinationPage: some View {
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

    // MARK: - Compact Settings

    private var compactSettings: some View {
        VStack(spacing: DS.Spacing.medium) {
            CompactSettingsHeader(title: "Settings", identifier: "settings-\(destination.rawValue)")
                .padding(.horizontal, 25)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 9) {
                        appControls
                        ForEach(CompactSettingsGroup.allCases, id: \.self) { group in
                            section(group).id(group)
                        }
                    }
                    .padding(.horizontal, 25)
                    .padding(.bottom, DS.Spacing.large)
                }
                .task(id: expandedGroup) {
                    guard let group = expandedGroup else { return }
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    if group == .ai, destination == .ai, let target = pageScrollTarget {
                        proxy.scrollTo(target, anchor: .top)
                    } else {
                        proxy.scrollTo(group, anchor: .top)
                    }
                }
            }
        }
        .padding(.top, DS.Spacing.large)
        .onChange(of: destination) { _, target in
            expandedGroup = CompactSettingsGroup(destination: target)
        }
    }

    @ViewBuilder
    private func section(_ group: CompactSettingsGroup) -> some View {
        switch group {
        case .ai:
            compactSection(.ai, "AI & models", icon: "sparkles", tint: DS.Compact.accent,
                           status: model.provider.title) {
                VStack(alignment: .leading, spacing: DS.Spacing.large) {
                    AISettingsContent()
                }
                .padding(.vertical, DS.Spacing.medium)
            }
        case .writing:
            compactSection(.writing, "Writing & style", icon: "pencil.line",
                           tint: DS.Feature.autocomplete.color,
                           status: styleProfile.isEmpty ? "Context & spelling" : "Style profile added") {
                writingContent
            }
        case .keyboard:
            compactSection(.keyboard, "Keyboard", icon: "keyboard", tint: DS.Compact.accent,
                           status: keyboardSummary) {
                keyboardControls
                Divider()
                TapDurationControl()
                    .disabled(!capsShortcutsBinding.wrappedValue || !capsTapTogglesBinding.wrappedValue)
                Divider()
                ShortcutSettings()
            }
        case .privacy:
            compactSection(.privacy, "Privacy & permissions", icon: "checkmark.shield",
                           tint: DS.Feature.shortcut.color, status: permissionSummary) {
                permissionControls
            }
        case .developer:
            compactSection(.developer, "Developer", icon: "chevron.left.forwardslash.chevron.right",
                           tint: .cyan, status: developer.isUnlocked ? "On" : "Off") {
                developerControls
            }
        }
    }

    private var appControls: some View {
        VStack(spacing: 0) {
            HStack(spacing: DS.Spacing.large) {
                Text("Launch at login")
                Spacer()
                Toggle("Launch at login", isOn: launchAtLoginBinding)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .accessibilityIdentifier("compact-launch-at-login")
                Divider().frame(height: 27)
                Text("Status notices")
                Spacer()
                Picker("Status notices", selection: statusPlacementBinding) {
                    ForEach(StatusPlacement.allCases, id: \.self) { placement in
                        Text(placement.title).tag(placement)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 130)
                .help("Where progress and status messages appear")
                .accessibilityIdentifier("compact-status-notices")
            }
            .font(.body.weight(.medium))
            .frame(minHeight: 51)
            if let launchAtLoginError {
                DSNoticeRow(systemImage: "exclamationmark.triangle", tint: .red, text: launchAtLoginError)
                    .padding(.bottom, DS.Spacing.medium)
            }
        }
        .padding(.horizontal, DS.Spacing.large)
        .compactSurface()
    }

    private func compactSection<Content: View>(
        _ group: CompactSettingsGroup, _ title: String, icon: String, tint: Color, status: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let expanded = expandedGroup == group
        return VStack(spacing: 0) {
            Button {
                withAnimation(DS.Motion.reveal(reduceMotion: reduceMotion)) {
                    expandedGroup = expanded ? nil : group
                }
            } label: {
                HStack(spacing: DS.Spacing.medium) {
                    DSIconTile(systemImage: icon, tint: tint, size: 30, symbolSize: 15)
                    Text(title).font(.headline)
                    Spacer()
                    if group == .privacy && allGranted {
                        Label(status, systemImage: "checkmark.circle").foregroundStyle(tint)
                    } else {
                        Text(status).foregroundStyle(.secondary)
                    }
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .font(.callout)
                .frame(minHeight: 47)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue("\(status), \(expanded ? "expanded" : "collapsed")")
            .accessibilityIdentifier("compact-section-\(group.rawValue)")
            if expanded {
                VStack(spacing: 0) {
                    Divider()
                    content()
                }
                .padding(.leading, group == .ai || group == .writing ? 0 : 30 + DS.Spacing.medium)
            }
        }
        .padding(.horizontal, DS.Spacing.large)
        .compactSurface(fill: .white.opacity(expanded ? 0.04 : 0.024))
    }

    private var keyboardSummary: String {
        switch capsLock.status {
        case .active: "Shortcuts on"
        case .pausedHyperkeyRunning: "Shortcuts paused"
        case .needsPermission: "Needs attention"
        case .off: capsShortcutsBinding.wrappedValue ? "Inactive" : "Shortcuts off"
        }
    }

    private func compactSwitch(
        _ title: String, detail: String, isOn: Binding<Bool>, identifier: String
    ) -> some View {
        DSSettingRow(title, detail: detail) {
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityIdentifier(identifier)
        }
        .frame(minHeight: 48)
    }

    private var keyboardControls: some View {
        let enabled = capsShortcutsBinding.wrappedValue
        return VStack(spacing: 0) {
            DSSettingRow("Caps Lock shortcuts", detail: "Hold Caps Lock with a shortcut key.") {
                if enabled || capsLock.remapPresentCache {
                    Button("Restore Caps Lock") { capsLock.restoreCapsLock() }
                        .font(.callout)
                        .buttonStyle(.link)
                        .help("Disable Caps shortcuts and restore the normal Caps Lock key")
                        .accessibilityIdentifier("compact-caps-restore")
                }
                Toggle("Caps Lock shortcuts", isOn: capsShortcutsBinding)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .accessibilityIdentifier("compact-caps-shortcuts")
            }
            .frame(minHeight: 48)
            if capsLock.status == .needsPermission || capsLock.status == .pausedHyperkeyRunning {
                capsStatusRow.padding(.bottom, DS.Spacing.small)
            }
            Divider()
            compactSwitch(
                "Tap for Caps Lock", detail: "Tap once to turn Caps Lock on or off.",
                isOn: capsTapTogglesBinding, identifier: "compact-caps-tap"
            )
            .disabled(!enabled)
            .foregroundStyle(enabled ? .primary : .tertiary)
            Divider()
            DSSettingRow("Modifier keys", detail: "Choose which keys Caps Lock acts as when held.") {
                Picker("Modifier keys", selection: capsChordBinding) {
                    Text("⌃ ⌥ ⌘").tag(false)
                    Text("⌃ ⌥ ⌘ ⇧").tag(true)
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 114)
                .accessibilityIdentifier("compact-caps-chord")
            }
            .frame(minHeight: 48)
            .disabled(!enabled)
            .foregroundStyle(enabled ? .primary : .tertiary)
        }
    }

    private var allGranted: Bool {
        PermissionKind.allCases.allSatisfy { permissions.isGranted($0) }
    }

    private var permissionSummary: String {
        if allGranted { return "All granted" }
        let missing = permissions.missingRequired.count
        if missing > 0 { return "\(missing) required" }
        if permissions.requirements.isEmpty { return "No access needed" }
        return "Required access granted"
    }

    private func reason(for kind: PermissionKind) -> String {
        switch kind {
        case .accessibility: "Read and replace selections"
        case .inputMonitoring: "Use Caps Lock shortcuts"
        case .screenRecording: "Optional for screen context"
        case .microphone: "Record dictation"
        }
    }

    private var permissionControls: some View {
        VStack(spacing: 0) {
            ForEach(PermissionKind.allCases) { kind in
                HStack(spacing: DS.Spacing.small) {
                    Text(kind.title).frame(width: 146, alignment: .leading)
                    Text(reason(for: kind)).font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    if permissions.isGranted(kind) {
                        Label("Granted", systemImage: "checkmark")
                            .font(.callout)
                            .foregroundStyle(DS.Feature.shortcut.color)
                    } else {
                        Button("Grant…") { PermissionGuideController.shared.begin(kinds: [kind]) }
                            .controlSize(.small)
                            .accessibilityLabel("Grant \(kind.title)")
                            .accessibilityIdentifier("grant-\(kind.rawValue)")
                    }
                }
                .frame(minHeight: 29)
                .help(kind.reason)
                Divider()
            }
            DisclosureGroup("Processing and stored data") {
                VStack(alignment: .leading, spacing: DS.Spacing.medium) {
                    privacyContent
                }
                .padding(.vertical, DS.Spacing.medium)
            }
            .font(.callout)
            .frame(minHeight: 30)
            .accessibilityIdentifier("compact-data-details")
        }
        .onAppear { permissions.beginPolling() }
        .onDisappear { permissions.endPolling() }
    }

    private var developerControls: some View {
        VStack(spacing: 0) {
            compactSwitch(
                "Developer mode", detail: "Show feature flags and diagnostics.",
                isOn: developerModeBinding, identifier: "compact-developer-mode"
            )
            Divider()
            if developer.isUnlocked {
                compactSwitch(
                    "Use classic sidebar", detail: "Restore the original window layout.",
                    isOn: $classicSidebar, identifier: "classic-sidebar-flag"
                )
                Divider()
                DSSettingRow("Diagnostic logging", detail: "Choose how much detail to record.") {
                    Button("Open diagnostics") { navigation.select(.developer) }
                        .font(.callout)
                        .buttonStyle(.link)
                        .accessibilityIdentifier("compact-open-developer")
                    Picker("Diagnostic logging", selection: $developer.logLevel) {
                        ForEach(DebugLog.Level.allCases) { level in
                            Text(level.title).tag(level)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 104)
                }
                .frame(minHeight: 48)
            } else {
                Label("Turn on Developer mode to access the classic sidebar and diagnostics.",
                      systemImage: "chevron.left.forwardslash.chevron.right")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 96, alignment: .leading)
            }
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

            DSSection("Keyboard shortcuts") {
                VStack(spacing: 0) {
                    TapDurationControl()
                        .disabled(!capsShortcutsBinding.wrappedValue || !capsTapTogglesBinding.wrappedValue)
                    DSRowDivider()
                    ShortcutSettings()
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
            DSStatusIndicator(tone: .success, text: "Caps Lock shortcuts are active")
        case .pausedHyperkeyRunning:
            DSStatusIndicator(
                tone: .neutral,
                text: "Paused while Hyperkey or Superkey is running"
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
            if compact {
                CompactWritingSettings()
            } else {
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
            .padding(.vertical, compact ? DS.Spacing.medium : 0)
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

            if !compact {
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
                    let links = compact ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                    links {
                        Button("Reveal style memory in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([memory.url])
                        }
                        Button("Reveal spelling memory") {
                            NSWorkspace.shared.activateFileViewerSelecting([spellMemory.url])
                        }
                        if !compact { Spacer() }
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
