import SwiftUI

extension EnvironmentValues {
    @Entry var compactWindow = false
}

extension PlumaTheme {
    enum Compact {
        static let width: CGFloat = 626
        static let height: CGFloat = 510
        static let accent = Color(red: 0.77, green: 0.75, blue: 1)
        static let insetForeground = Color(red: 0.10, green: 0.11, blue: 0.16)
        static let background = LinearGradient(
            colors: [Color(red: 0.15, green: 0.16, blue: 0.22),
                     Color(red: 0.085, green: 0.09, blue: 0.13)],
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
        static let title = Font.system(size: 23, weight: .semibold)
        static let inset = Color.black.opacity(0.23)
        static let border = Color.white.opacity(0.13)
    }
}

extension View {
    func compactSurface(fill: Color = .white.opacity(0.028)) -> some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
        return background(fill, in: shape)
            .overlay(shape.strokeBorder(DS.Compact.border))
    }
}

struct CompactTabs: View {
    let pages: [MainPage]
    let selection: MainPage
    let select: (MainPage) -> Void
    @FocusState private var focused: MainPage?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(pages) { page in
                let active = selection == page
                Button {
                    select(page)
                    focused = page
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: page.symbolName)
                        Text(page.title)
                    }
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 9)
                    .frame(maxWidth: .infinity, minHeight: 33)
                    .foregroundStyle(.white.opacity(active ? 1 : 0.72))
                    .background(active ? Color.white.opacity(0.16) : .clear,
                                in: RoundedRectangle(cornerRadius: DS.Radius.inset))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("nav-\(page.rawValue)")
                .accessibilityAddTraits(active ? .isSelected : [])
                .focused($focused, equals: page)
                .onMoveCommand { direction in
                    guard let index = pages.firstIndex(of: page) else { return }
                    let next = index + (direction == .right || direction == .down ? 1 : -1)
                    guard pages.indices.contains(next) else { return }
                    select(pages[next])
                    focused = pages[next]
                }
            }
        }
        .padding(4)
        .background(DS.Compact.inset, in: RoundedRectangle(cornerRadius: DS.Radius.card))
    }
}

struct CompactSettingsHeader: View {
    @Environment(\.appearsActive) private var appearsActive
    let title: String
    let identifier: String

    var body: some View {
        HStack {
            Text(title)
                .font(DS.Compact.title)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(identifier)
            Spacer()
            Button("Done", action: MainNavigation.shared.closeSettings)
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(DS.Compact.accent)
                .foregroundStyle(appearsActive ? DS.Compact.insetForeground : Color.primary)
                .accessibilityIdentifier("close-compact-settings")
        }
    }
}

struct CompactTitle: View {
    let page: MainPage
    var shortcut: String? = nil
    var enabled: Binding<Bool>? = nil
    var disabled = false

    var body: some View {
        HStack(spacing: DS.Spacing.medium) {
            Text(page.title)
                .font(DS.Compact.title)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("\(page.rawValue)-page")
            Spacer()
            if let shortcut {
                Label(shortcut, systemImage: "keyboard")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: DS.Radius.badge))
            }
            if let enabled {
                Toggle(page.title, isOn: enabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .disabled(disabled)
            }
        }
    }
}

struct CompactRow<Control: View>: View {
    let title: String
    var detail: String? = nil
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(spacing: DS.Spacing.medium) {
            VStack(alignment: .leading, spacing: DS.Spacing.xSmall) {
                Text(title).font(.body.weight(.semibold))
                if let detail {
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            control()
        }
        .padding(.vertical, 9)
        .frame(minHeight: 59)
    }
}

/// Keep secondary controls reachable and reveal the destination of an AI settings link.
struct CompactOptions<Content: View>: View {
    let title: String
    @State private var expanded: Bool
    let target: String?
    @ViewBuilder let content: () -> Content

    init(_ title: String, target: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.target = target
        self.content = content
        _expanded = State(initialValue: target != nil)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: DS.Spacing.large) {
                content()
            }
            .padding(.top, DS.Spacing.medium)
        } label: {
            Text(title).font(.callout.weight(.medium))
        }
        .onChange(of: target) { _, value in
            if value != nil { expanded = true }
        }
    }
}

/// The resting mark is static. Only the existing recording stream animates it.
struct CompactWaveform: View {
    let active: Bool
    let level: () -> Float
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: !active || reduceMotion)) { context in
            let animate = active && !reduceMotion
            let phase = animate ? context.date.timeIntervalSinceReferenceDate * 4 : 0
            let scale = animate ? 0.18 + 1.1 * Double(min(1, max(0, level()))) : 1.0
            Canvas { graphics, size in
                let palette = [Color(red: 1, green: 0.59, blue: 0.73),
                               Color(red: 1, green: 0.78, blue: 0.91), DS.Compact.accent]
                for index in 0..<51 {
                    let n = Double(index)
                    let pulse = abs(sin(n * 0.49 + phase)) * (0.4 + 0.7 * pow(sin(n * 0.16), 2))
                    let height = min(size.height, 6 + (36 * pulse + 9 * abs(sin(n * 2.8))) * scale)
                    let rect = CGRect(x: n * (size.width - 4) / 50, y: (size.height - height) / 2,
                                      width: 4, height: height)
                    graphics.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(palette[index % 3]))
                }
            }
        }
        .frame(width: 454, height: 62)
        .accessibilityHidden(true)
    }
}
