import DesignSystem
import Domain
import SwiftUI

/// Only this list can interpret the drag. A copied text payload must not
/// reveal a private list ID or reorder another profile's Home.
struct HomeRowDrag {
    private let nonce = UUID()

    func token(for index: Int) -> String { "\(nonce.uuidString):\(index)" }

    func source(for items: [String], rows: [HomeRowDescriptor]) -> HomeRowID? {
        guard items.count == 1, let token = items.first,
              let index = rows.indices.first(where: { self.token(for: $0) == token }) else { return nil }
        return rows[index].id
    }
}

/// Settings › (profile) › Home Layout: reorder, hide/show, rename custom/add-on/list rows,
/// and reset the Home screen row layout back to default for the current profile.
struct HomeLayoutSettingsPage: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var editingRowID: HomeRowID?
    @State private var draftTitle = ""
    @State private var drag = HomeRowDrag()
    @State private var dropTargetRowID: HomeRowID?

    private var layout: HomeLayoutConfig {
        app.reconciledHomeLayout()
    }

    private var rowTitles: [HomeRowID: String] {
        app.availableHomeAddonTitles().merging(app.availableHomeExternalListTitles()) { first, _ in first }
    }

    private var isDefaultLayout: Bool {
        let defaultReconciled = HomeLayoutConfig.defaultConfig().reconciled(
            availableAddons: app.availableHomeAddonRowIDs(),
            availableExternalLists: app.externalLists.homeRowIDs
        )
        return layout == defaultReconciled
    }

    var body: some View {
        let current = layout
        let rows = current.rows
        let titles = rowTitles

        SettingsForm(.homeLayout) {
            Section {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, descriptor in
                        if index > 0 {
                            Rectangle()
                                .fill(SettingsMetrics.hairline)
                                .frame(height: 1)
                        }
                        HomeLayoutRowView(
                            descriptor: descriptor,
                            fallbackTitle: titles[descriptor.id] ?? descriptor.id.defaultTitle,
                            canMoveUp: index > 0,
                            canMoveDown: index < rows.count - 1,
                            isEditing: editingRowID == descriptor.id,
                            isDropTarget: dropTargetRowID == descriptor.id,
                            draftTitle: $draftTitle,
                            onToggleVisible: { toggleVisibility(for: descriptor.id) },
                            onMoveUp: { move(descriptor.id, direction: -1) },
                            onMoveDown: { move(descriptor.id, direction: 1) },
                            onBeginRename: { beginRename(descriptor, fallback: titles[descriptor.id]) },
                            onCommitRename: { commitRename(for: descriptor.id) },
                            onCancelRename: { cancelRename() }
                        )
                        #if !os(tvOS)
                        .contentShape(Rectangle())
                        .draggable(drag.token(for: index)) {
                            dragPreview(for: descriptor, fallback: titles[descriptor.id])
                        }
                        .dropDestination(for: String.self) { items, _ in
                            defer { dropTargetRowID = nil }
                            guard let source = drag.source(for: items, rows: rows), source != descriptor.id else { return false }
                            move(source, to: descriptor.id)
                            return true
                        } isTargeted: { targeted in
                            withAnimation(Motion.snappy(reduceMotion)) {
                                if targeted {
                                    dropTargetRowID = descriptor.id
                                } else if dropTargetRowID == descriptor.id {
                                    dropTargetRowID = nil
                                }
                            }
                        }
                        #endif
                    }
                }
                .settingsRow("Home Layout")
            } header: {
                SettingsScopeHeader("Rows", scope: .profile(app.currentProfile))
            } footer: {
                #if os(tvOS)
                Text("Choose Move Up or Move Down from the row menu.")
                #else
                Text("Drag a row to reorder Home. Uncheck it to hide it.")
                #endif
            }

            Section {
                Button("Reset to Default") {
                    editingRowID = nil
                    draftTitle = ""
                    withAnimation(Motion.standard(reduceMotion)) {
                        app.resetHomeLayout()
                    }
                }
                .disabled(isDefaultLayout)
                .accessibilityIdentifier("homeLayoutReset")
            } footer: {
                Text("Restores the default row order, shows all rows, and clears custom row titles for this profile.")
            }
        }
        .onChange(of: rows.map(\.id)) { _, _ in
            drag = HomeRowDrag()
            dropTargetRowID = nil
        }
        .onChange(of: app.currentProfileID) { _, _ in
            drag = HomeRowDrag()
            dropTargetRowID = nil
            cancelRename()
        }
    }

    // MARK: - Actions

    private func updateLayout(_ mutate: (inout HomeLayoutConfig) -> Void) {
        var next = layout
        mutate(&next)
        withAnimation(Motion.snappy(reduceMotion)) {
            app.settings.homeLayout = next
        }
    }

    private func toggleVisibility(for id: HomeRowID) {
        updateLayout { config in
            let current = config.isVisible(id)
            config.setVisible(!current, for: id)
        }
    }

    private func move(_ id: HomeRowID, direction: Int) {
        updateLayout { config in
            config.moveRow(id: id, direction: direction)
        }
    }

    private func move(_ source: HomeRowID, to target: HomeRowID) {
        updateLayout { config in
            config.moveRow(id: source, to: target)
        }
    }

    private func beginRename(_ descriptor: HomeRowDescriptor, fallback: String?) {
        withAnimation(Motion.snappy(reduceMotion)) {
            editingRowID = descriptor.id
            draftTitle = descriptor.trimmedCustomTitle ?? fallback ?? descriptor.id.defaultTitle
        }
    }

    private func commitRename(for id: HomeRowID) {
        let newTitle = draftTitle
        updateLayout { config in
            config.setCustomTitle(newTitle, for: id)
        }
        withAnimation(Motion.snappy(reduceMotion)) {
            editingRowID = nil
            draftTitle = ""
        }
    }

    private func cancelRename() {
        withAnimation(Motion.snappy(reduceMotion)) {
            editingRowID = nil
            draftTitle = ""
        }
    }

    #if !os(tvOS)
    private func dragPreview(for descriptor: HomeRowDescriptor, fallback: String?) -> some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: descriptor.id.symbolName)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Palette.brandBright)
            rowTitleText(descriptor: descriptor, fallback: fallback ?? descriptor.id.defaultTitle)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s)
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                .strokeBorder(Palette.brand, lineWidth: 1)
        )
    }
    #endif

    @ViewBuilder
    private func rowTitleText(descriptor: HomeRowDescriptor, fallback: String) -> some View {
        if let custom = descriptor.trimmedCustomTitle {
            Text(verbatim: custom)
        } else if descriptor.id.isBuiltIn {
            Text(ui: fallback)
        } else {
            Text(verbatim: fallback)
        }
    }
}

/// A single row entry inside `HomeLayoutSettingsPage`.
private struct HomeLayoutRowView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let descriptor: HomeRowDescriptor
    let fallbackTitle: String
    let canMoveUp: Bool
    let canMoveDown: Bool
    let isEditing: Bool
    let isDropTarget: Bool
    @Binding var draftTitle: String

    let onToggleVisible: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onBeginRename: () -> Void
    let onCommitRename: () -> Void
    let onCancelRename: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(spacing: Spacing.m) {
                #if !os(tvOS)
                Image(systemName: "line.3.horizontal")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(isDropTarget ? Palette.brandBright : Palette.textSecondary)
                    .frame(width: 32, height: 44)
                    .accessibilityHidden(true)
                #endif

                visibilityCheckbox

                Image(systemName: descriptor.id.symbolName)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(descriptor.isVisible ? Palette.brandBright : Palette.textTertiary)
                    .frame(width: 20)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: Spacing.s) {
                        titleView
                            .foregroundStyle(descriptor.isVisible ? Palette.textPrimary : Palette.textTertiary)
                            .lineLimit(1)
                        if let badge = descriptor.id.kindBadge {
                            if case .traktList = descriptor.id {
                                RowSourceBadgeView(RowSourceBadge(badge, tone: .warm))
                            } else {
                                tagBadge(badge, accent: true)
                            }
                        }
                        if !descriptor.isVisible {
                            tagBadge("Hidden", accent: false)
                        }
                    }
                    if descriptor.trimmedCustomTitle != nil {
                        HStack(spacing: 4) {
                            Text("Default:")
                            if descriptor.id.isBuiltIn {
                                Text(ui: fallbackTitle)
                            } else {
                                Text(verbatim: fallbackTitle)
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(Palette.textTertiary)
                        .lineLimit(1)
                    }
                }

                Spacer(minLength: Spacing.s)

                if descriptor.id.supportsCustomTitle && !isEditing {
                    actionIconButton(
                        systemImage: "pencil",
                        label: "Rename Row",
                        disabled: false,
                        action: onBeginRename
                    )
                }

                #if os(tvOS)
                BlueboxMenu("Edit Home") {
                    if canMoveUp { BlueboxMenuButton("Move Up") { onMoveUp() } }
                    if canMoveDown { BlueboxMenuButton("Move Down") { onMoveDown() } }
                } label: {
                    Image(systemName: "line.3.horizontal").frame(width: 60, height: 60)
                }
                #endif
            }

            if isEditing {
                HStack(spacing: Spacing.s) {
                    TextField("Row title", text: $draftTitle, prompt: Text(verbatim: fallbackTitle))
                        .onSubmit(onCommitRename)
                    Button {
                        onCommitRename()
                    } label: {
                        Text("Save")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, Spacing.m)
                            .padding(.vertical, 6)
                            .background(Palette.brand, in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous))
                    }
                    .buttonStyle(PressableStyle())
                    Button {
                        onCancelRename()
                    } label: {
                        Text("Cancel")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Palette.textSecondary)
                            .padding(.horizontal, Spacing.m)
                            .padding(.vertical, 6)
                            .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                                    .strokeBorder(Palette.edge)
                            )
                    }
                    .buttonStyle(PressableStyle())
                }
                .padding(.top, Spacing.xs)
                .transition(Motion.pop(reduceMotion))
            }
        }
        .padding(.vertical, Spacing.s)
        .padding(.horizontal, Spacing.xs)
        .background {
            if isDropTarget {
                RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                    .fill(Palette.wash)
                    .overlay(
                        RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                            .strokeBorder(Palette.brandBright, lineWidth: 2)
                    )
            }
        }
        .animation(Motion.snappy(reduceMotion), value: descriptor.isVisible)
        .animation(Motion.snappy(reduceMotion), value: isEditing)
    }

    private var titleView: Text {
        if let custom = descriptor.trimmedCustomTitle {
            Text(verbatim: custom)
        } else if descriptor.id.isBuiltIn {
            Text(ui: fallbackTitle)
        } else {
            Text(verbatim: fallbackTitle)
        }
    }

    private var visibilityCheckbox: some View {
        Button(action: onToggleVisible) {
            ZStack {
                RoundedRectangle(cornerRadius: Radius.tag, style: .continuous)
                    .fill(descriptor.isVisible ? Palette.brand : Palette.surface)
                    .frame(width: 22, height: 22)
                    .overlay(
                        RoundedRectangle(cornerRadius: Radius.tag, style: .continuous)
                            .strokeBorder(descriptor.isVisible ? Palette.brand : Color.white.opacity(0.24), lineWidth: 1.5)
                    )
                if descriptor.isVisible {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
            .frame(minWidth: 32, minHeight: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.94))
        .accessibilityLabel(descriptor.isVisible ? "Hide Row" : "Show Row")
        .accessibilityValue(descriptor.isVisible ? "Visible" : "Hidden")
        .accessibilityHint(titleView)
        .accessibilityActions {
            if canMoveUp { Button("Move Up", action: onMoveUp) }
            if canMoveDown { Button("Move Down", action: onMoveDown) }
        }
    }

    private func tagBadge(_ text: String, accent: Bool) -> some View {
        Text(ui: text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(accent ? Palette.brandBright : Palette.textSecondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                accent ? Palette.brand.opacity(0.18) : Palette.surface,
                in: RoundedRectangle(cornerRadius: Radius.tag, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Radius.tag, style: .continuous)
                    .strokeBorder(accent ? Palette.brand.opacity(0.35) : Palette.edge)
            )
    }

    private func actionIconButton(
        systemImage: String,
        label: String,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(disabled ? Palette.textTertiary.opacity(0.4) : Palette.textSecondary)
                .frame(width: 28, height: 28)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.tag, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Radius.tag, style: .continuous)
                        .strokeBorder(Palette.edge)
                )
        }
        .buttonStyle(PressableStyle(scale: 0.94))
        .disabled(disabled)
        .accessibilityLabel(Text(ui: label))
    }
}
