import SwiftUI

struct PlaygroundView: View {
    @EnvironmentObject private var model: RewriteViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Environment(\.compactWindow) private var compact

    var body: some View {
        if compact {
            VStack(spacing: DS.Spacing.medium) {
                HStack(alignment: .top, spacing: DS.Spacing.medium) {
                    compactColumn(title: "Original", value: model.inputText, original: true)
                    compactColumn(title: "Rewrite", value: model.outputText, original: false)
                }
                HStack {
                    if let error = model.errorMessage {
                        Text(error).font(.callout).foregroundStyle(.orange)
                    } else if !model.status.isReady {
                        Text(model.status.title).font(.callout).foregroundStyle(.secondary)
                    } else if model.canCycleSample {
                        Button("Next sample", systemImage: "arrow.counterclockwise") { model.nextSample() }
                            .buttonStyle(.plain)
                            .foregroundStyle(DS.Compact.accent)
                            .accessibilityIdentifier("compact-next-sample")
                    }
                    Spacer()
                    if !model.outputText.isEmpty {
                        Button("Copy rewrite") { model.copyOutput() }
                    }
                    Button {
                        Task { await model.rewrite() }
                    } label: {
                        Text(model.isRewriting ? "Rewriting…" : model.runLabel)
                    }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canRewrite)
                }
                .controlSize(.large)
            }
        } else {
            classicPlayground
        }
    }

    private func compactColumn(title: String, value: String, original: Bool) -> some View {
        let count = words(value)
        return VStack(alignment: .leading, spacing: DS.Spacing.small) {
            HStack {
                Text(title).font(.callout.weight(.medium))
                    .foregroundStyle(original ? Color.primary : DS.Compact.accent)
                Spacer()
                Text(count == 1 ? "1 word" : "\(count) words")
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                if !original && !value.isEmpty {
                    Button { model.useOutputAsInput() } label: {
                        Image(systemName: "arrow.uturn.left")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Use result as original")
                    .help("Use result as original")
                }
            }
            .padding(.horizontal, 4)
            if original {
                TextEditor(text: $model.inputText)
                    .accessibilityLabel("Original")
                    .scrollContentBackground(.hidden)
            } else {
                ScrollView {
                    Text(value.isEmpty ? "Your rewrite will appear here." : value)
                        .foregroundStyle(value.isEmpty ? Color.secondary : Color.primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(.horizontal, 4)
                }
                .accessibilityLabel("Rewrite result")
            }
        }
        .font(.body)
        .padding(DS.Spacing.medium)
        .frame(maxWidth: .infinity, minHeight: 154, maxHeight: 154, alignment: .topLeading)
        .compactSurface(fill: original ? DS.Compact.inset : DS.Compact.accent.opacity(0.075))
    }

    private func words(_ value: String) -> Int {
        value.split(whereSeparator: \.isWhitespace).count
    }

    private var classicPlayground: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Try it here")
                        .font(DS.cardTitle)
                    Text("Your text never leaves this Mac.")
                        .font(DS.meta)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    Task { await model.rewrite() }
                } label: {
                    if model.isRewriting {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 82)
                    } else {
                        Label(model.runLabel, systemImage: "sparkles")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!model.canRewrite)
                .accessibilityLabel(model.isRewriting ? "Rewriting" : model.runLabel)
                .keyboardShortcut(.return, modifiers: [.command])
                .help(
                    model.chain.count == 1
                        ? "Run the \(model.chain[0].title) recipe (⌘↩)"
                        : "Run your pipeline (⌘↩)"
                )
            }

            HStack(alignment: .top, spacing: 12) {
                editor(title: "Original", text: $model.inputText, isEditable: true)

                Image(systemName: "arrow.right")
                    .foregroundStyle(.tertiary)
                    .frame(width: 18, height: 150)

                output
            }

            if let errorMessage = model.errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .accessibilityLabel("Rewrite failed. \(errorMessage)")
                    .font(DS.meta)
                    .foregroundStyle(.red)
            }
        }
        .dsCard()
    }

    private func editorHeading(_ label: String) -> some View {
        Text(compact ? label : label.uppercased())
            .font(compact ? .callout.weight(.semibold) : DS.eyebrow)
            .tracking(compact ? 0 : 0.6)
            .foregroundStyle(Color.primary.opacity(compact ? 0.8 : 0.45))
    }

    private func editor(
        title: String,
        text: Binding<String>,
        isEditable: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            editorHeading(title)

            TextEditor(text: text)
                .accessibilityLabel(title)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(10)
                .frame(maxWidth: .infinity, minHeight: 132)
                .dsInsetSurface()
                .disabled(!isEditable)
        }
        .frame(maxWidth: .infinity)
    }

    private var output: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                editorHeading(compact ? "Rewrite" : "Result")

                Spacer()

                if !model.outputText.isEmpty {
                    Button {
                        model.useOutputAsInput()
                    } label: {
                        Image(systemName: "arrow.uturn.left")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Use result as original")
                    .help("Use as original")

                    if !compact {
                        Button { model.copyOutput() } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Copy result")
                        .help("Copy")
                    }
                }
            }

            ScrollView {
                ZStack(alignment: .topLeading) {
                    if model.outputText.isEmpty {
                        Text("Your rewritten text will appear here.")
                            .foregroundStyle(.secondary)
                            .transition(.opacity)
                    } else {
                        Text(model.outputText)
                            .transition(.opacity)
                    }
                }
                .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: model.outputText.isEmpty)
                .font(.body)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(12)
            }
            .accessibilityLabel("Rewrite result")
            .frame(maxWidth: .infinity, minHeight: 132)
            .dsInsetSurface()
        }
        .frame(maxWidth: .infinity)
    }
}
