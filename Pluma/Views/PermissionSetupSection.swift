import SwiftUI

/// "Finish setting up pluma": the permissions the user's enabled features need,
/// each with why, its state, and a button that starts the guided route to the
/// right System Settings pane. Appears only while something is missing and asks
/// for nothing an enabled feature doesn't use.
struct PermissionSetupSection: View {
    @ObservedObject private var center = PermissionCenter.shared

    var body: some View {
        let requirements = center.requirements
        if requirements.contains(where: { !center.isGranted($0.kind) }) {
            DSSection(
                "Finish setting up pluma",
                detail: "pluma needs a few macOS permissions for the features you turned on. It takes you to each one and shows you where to click.",
                identifier: "permission-setup-card"
            ) {
                VStack(spacing: 0) {
                    ForEach(Array(requirements.enumerated()), id: \.element.kind) { index, requirement in
                        if index > 0 { DSRowDivider() }
                        row(requirement)
                    }
                    DSRowDivider()
                    footer(requirements)
                }
                .dsCard()
            }
        }
    }

    private func row(_ requirement: PermissionRequirement) -> some View {
        let kind = requirement.kind
        let granted = center.isGranted(kind)
        return HStack(alignment: .top, spacing: DS.Spacing.large) {
            DSIconTile(
                systemImage: kind.symbolName,
                tint: granted ? .green : .orange,
                size: 36,
                symbolSize: 16
            )
            VStack(alignment: .leading, spacing: DS.Spacing.xSmall) {
                HStack(spacing: DS.Spacing.small) {
                    Text(kind.title)
                        .font(.headline)
                    if requirement.need == .optional {
                        DSBadge(text: "Optional")
                    }
                }
                Text(kind.reason)
                    .font(DS.meta)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: DS.Spacing.medium)
            if granted {
                DSBadge(text: "Allowed", tone: .success, systemImage: "checkmark")
            } else {
                Button("Allow…") {
                    PermissionGuideController.shared.begin(kinds: [kind])
                }
                .accessibilityIdentifier("permission-allow-\(kind.rawValue)")
            }
        }
        .padding(DS.Spacing.large)
        .accessibilityElement(children: .contain)
    }

    private func footer(_ requirements: [PermissionRequirement]) -> some View {
        let missing = requirements.filter { !center.isGranted($0.kind) }
        let required = missing.filter { $0.need == .required }
        let target = (required.isEmpty ? missing : required).map(\.kind)
        return HStack {
            Text("Nothing is requested until you click.")
                .font(DS.meta)
                .foregroundStyle(.secondary)
            Spacer()
            Button(required.isEmpty ? "Set up optional access" : "Set up permissions") {
                PermissionGuideController.shared.begin(kinds: target)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("permission-setup-all")
        }
        .padding(DS.Spacing.large)
    }
}
