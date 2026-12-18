import SwiftUI

enum MainPage: String, CaseIterable, Identifiable, Hashable {
    case overview
    case rewrite
    case autocomplete
    case dictation
    case reader
    case general
    case ai
    case writing
    case privacy
    // Only ever in the sidebar once the cheat code has been entered.
    case developer

    var id: String { rawValue }

    static let tools: [MainPage] = [.overview, .rewrite, .autocomplete, .dictation, .reader]

    static func settings(unlocked: Bool) -> [MainPage] {
        SettingsDestination.allCases.map(\.mainPage) + (unlocked ? [.developer] : [])
    }

    var title: String {
        switch self {
        case .overview: "Overview"
        case .rewrite: "Rewrite"
        case .autocomplete: "Autocomplete"
        case .dictation: "Dictation"
        case .reader: "Reader"
        case .general: "General"
        case .ai: "AI"
        case .writing: "Writing"
        case .privacy: "Privacy"
        case .developer: "Developer"
        }
    }

    var symbolName: String {
        switch self {
        case .overview: "rectangle.grid.2x2"
        case .rewrite: "sparkles.rectangle.stack"
        case .autocomplete: "character.cursor.ibeam"
        case .dictation: "mic"
        case .reader: "speaker.wave.2"
        case .general: "gear"
        case .ai: "sparkles"
        case .writing: "brain"
        case .privacy: "hand.raised"
        case .developer: "hammer"
        }
    }

    var tint: Color {
        switch self {
        case .overview: .secondary
        case .rewrite: .accentColor
        case .autocomplete: DS.Feature.autocomplete.color
        case .dictation: DS.Feature.dictation.color
        case .reader: DS.Feature.reader.color
        case .general, .ai, .writing, .privacy: .secondary
        case .developer: .gray
        }
    }

    init(_ feature: FeatureDefinition.ID) {
        switch feature {
        case .rewrite: self = .rewrite
        case .autocomplete: self = .autocomplete
        case .dictation: self = .dictation
        case .reader: self = .reader
        }
    }
}

enum NavigationFocus: String, Hashable, Sendable {
    case aiOpenAIKey = "ai-openai-access"
    case aiWriting = "ai-writing-settings"
    case aiDictation = "ai-dictation-settings"
    case aiReader = "ai-reader-settings"
    case rewriteModel = "rewrite-model-controls"
    case dictationEngines = "dictation-engine-controls"
    case readerListening = "reader-listening-controls"
    case readerSpeech = "reader-speech-controls"

    var page: MainPage {
        switch self {
        case .aiOpenAIKey, .aiWriting, .aiDictation, .aiReader: .ai
        case .rewriteModel: .rewrite
        case .dictationEngines: .dictation
        case .readerListening, .readerSpeech: .reader
        }
    }

    var scrollTarget: String { rawValue }
}

/// The one navigation state for the main window, shared so the menu bar
/// extra, the ⌘, command, and in-page settings links can all land the sidebar
/// on a specific page. There is deliberately no separate Settings window —
/// the whole main window is pluma's control panel, and a second surface for
/// "some" settings was the confusion, not the cure.
@MainActor
final class MainNavigation: ObservableObject {
    static let shared = MainNavigation()

    @Published private(set) var page: MainPage? = .overview
    @Published private(set) var focus: NavigationFocus?

    private struct ReturnRoute {
        let page: MainPage
        let focus: NavigationFocus?
    }

    private var returnRoute: ReturnRoute?
    private var contextualTarget: MainPage?
    private var lastTool: MainPage = .overview

    var showingSettings: Bool {
        !MainPage.tools.contains(page ?? .overview)
    }

    func toggleSettings() {
        if showingSettings {
            closeSettings()
        } else {
            select(.general)
        }
    }

    /// Remember the last tool independently from the one-step links between
    /// advanced settings and a particular control on a tool page.
    func closeSettings() {
        guard let page, showingSettings else { return }
        if let source = returnPage(from: page), MainPage.tools.contains(source) {
            goBack(from: page)
        } else {
            select(lastTool)
        }
    }

    func select(_ newPage: MainPage?) {
        navigate(to: newPage ?? .overview)
    }

    func navigate(
        to target: MainPage,
        focus: NavigationFocus? = nil,
        returningTo returnPage: MainPage? = nil,
        returnFocus: NavigationFocus? = nil
    ) {
        if MainPage.tools.contains(target) {
            lastTool = target
        }
        self.focus = focus
        if let returnPage {
            returnRoute = ReturnRoute(page: returnPage, focus: returnFocus)
            contextualTarget = target
        } else {
            returnRoute = nil
            contextualTarget = nil
        }
        page = target
    }

    func canReturn(from page: MainPage) -> Bool {
        contextualTarget == page && returnRoute != nil
    }

    func returnPage(from page: MainPage) -> MainPage? {
        guard contextualTarget == page else { return nil }
        return returnRoute?.page
    }

    func goBack(from page: MainPage) {
        guard contextualTarget == page, let route = returnRoute else { return }
        navigate(to: route.page, focus: route.focus)
    }
}

/// One route and one set of feature controllers for both window layouts.
struct MainWindowView: View {
    @EnvironmentObject private var developer: DeveloperMode
    @ObservedObject private var navigation = MainNavigation.shared

    @AppStorage(Preferences.classicSidebarKey) private var classicSidebar = false
    // Keep text in memory while a trip to Settings replaces the Reader view.
    @State private var readerDraft = ""
    private let featurePages = MainPage.tools

    // The Dev page is filtered out rather than disabled: locked, it is not in
    // the view tree at all.
    private var settingsPages: [MainPage] {
        MainPage.settings(unlocked: developer.isUnlocked)
    }

    private var pageSelection: Binding<MainPage?> {
        Binding(
            get: { navigation.page },
            set: { navigation.select($0) }
        )
    }

    private var currentPage: MainPage {
        navigation.page ?? .overview
    }

    var body: some View {
        Group {
            if classicSidebar {
                classicWindow
            } else {
                compactWindow
            }
        }
        .preferredColorScheme(classicSidebar ? nil : .dark)
        .onAppear { developer.startListeningForCheatCode() }
        .onDisappear { developer.stopListeningForCheatCode() }
        .onChange(of: developer.isUnlocked) { _, unlocked in
            if !unlocked, navigation.page == .developer {
                navigation.select(.overview)
            }
        }
    }

    private var compactWindow: some View {
        VStack(spacing: 0) {
            CompactTabs(pages: featurePages, selection: currentPage, select: navigation.select)
                .padding(.horizontal, DS.Spacing.xLarge)
                .padding(.top, 6)
            detailContent
                .id(currentPage)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .environment(\.compactWindow, true)
        .frame(width: DS.Compact.width, height: DS.Compact.height)
        .background(DS.Compact.background.ignoresSafeArea())
        .tint(DS.Compact.accent)
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Image("PlumaWordmark")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 76, height: 26)
                    .accessibilityLabel("pluma")
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarItem(placement: .primaryAction) {
                Button(action: navigation.toggleSettings) {
                    Image(systemName: "gearshape")
                        .font(.body.weight(.medium))
                        .frame(width: 28, height: 28)
                        .foregroundStyle(navigation.showingSettings ? DS.Compact.insetForeground : Color.primary)
                        .background(navigation.showingSettings ? DS.Compact.accent : Color.clear,
                                    in: RoundedRectangle(cornerRadius: DS.Radius.badge))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(navigation.showingSettings ? "Close Settings" : "Settings")
                .accessibilityAddTraits(navigation.showingSettings ? .isSelected : [])
                .accessibilityIdentifier("open-compact-settings")
                .help(navigation.showingSettings ? "Close Settings (Esc)" : "Settings (⌘,)")
            }
            .sharedBackgroundVisibility(.hidden)
        }
    }

    private var classicWindow: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                List(selection: pageSelection) {
                    Section {
                        ForEach(featurePages) { page in
                            sidebarRow(page)
                        }
                    }
                }
                .listStyle(.sidebar)
                .frame(maxHeight: .infinity, alignment: .top)

                settingsFooter
            }
            .navigationTitle("pluma")
        } detail: {
            detailContent
                .navigationTitle(currentPage.title)
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        }
        .frame(minWidth: 860, minHeight: 620)
    }

    /// Settings stay glued to the bottom of the sidebar, Safari/Finder-style.
    /// Deliberately background-free so the sidebar's own material runs
    /// unbroken from the feature list down through this block. Rows call
    /// `MainNavigation` directly so selection stays reliable outside the
    /// feature List (a second `List` with the same binding was flaky).
    private var settingsFooter: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Settings")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.bottom, 2)

            ForEach(settingsPages) { page in
                settingsFooterRow(page)
            }
        }
        .padding(.top, DS.Spacing.small)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func settingsFooterRow(_ page: MainPage) -> some View {
        let isSelected = currentPage == page
        return Button {
            navigation.select(page)
        } label: {
            Label {
                Text(page.title)
            } icon: {
                Image(systemName: page.symbolName)
                    .foregroundStyle(isSelected ? Color.white : page.tint)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                isSelected ? Color.accentColor : Color.clear,
                in: RoundedRectangle(cornerRadius: DS.Radius.badge, style: .continuous)
            )
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .accessibilityIdentifier("nav-\(page.rawValue)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private var detailContent: some View {
        switch currentPage {
        case .overview:
            OverviewView(selection: pageSelection)
        case .rewrite:
            HomeView()
        case .autocomplete:
            AutocompleteView()
        case .dictation:
            DictationView()
        case .reader:
            ReaderView(playgroundText: $readerDraft)
        case .general:
            SettingsPageView(destination: .general)
        case .ai:
            SettingsPageView(destination: .ai)
        case .writing:
            SettingsPageView(destination: .writing)
        case .privacy:
            SettingsPageView(destination: .privacy)
        case .developer:
            DeveloperView()
        }
    }

    private func sidebarRow(_ page: MainPage) -> some View {
        Label {
            Text(page.title)
        } icon: {
            Image(systemName: page.symbolName)
                .foregroundStyle(page.tint)
        }
        .tag(page)
        .accessibilityIdentifier("nav-\(page.rawValue)")
    }
}
