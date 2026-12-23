import SwiftUI

/// Shell mode: ↵ runs the typed line, or a recent one, in the window every shell run uses.
struct ShellScreen: PaletteScreen {
    let runner: any ShellCommandRunning
    let vm: PaletteState
    let rows: [ShellHistory.Row]

    var firstSlotRow: Int? { 0 }
    var primaryActionTitle: String { String(localized: "Run Command") }

    init(runner: any ShellCommandRunning, vm: PaletteState) {
        self.runner = runner
        self.vm = vm
        rows = ShellHistory.rows(query: vm.query, history: runner.recentShellCommands)
    }

    func hasPrimaryAction(at selection: Int) -> Bool { rows.indices.contains(selection) }
    func hasActions(at selection: Int) -> Bool { false }

    func activate(at selection: Int) {
        guard rows.indices.contains(selection) else { return }
        runner.runShellCommand(rows[selection].command)
    }

    func secondary(at selection: Int) -> Bool { false }

    func body(selection: Int, scroll: ScrollIntent) -> AnyView {
        AnyView(content(selection: selection, scroll: scroll))
    }

    @ViewBuilder
    private func content(selection: Int, scroll: ScrollIntent) -> some View {
        if rows.isEmpty {
            EmptyResults(text: String(localized: "Type a command and press ↵"))
        } else {
            ShellCommandList(
                rows: rows, selection: selection, scroll: scroll,
                onActivate: { index in
                    vm.selection = index
                    activate(at: index)
                })
        }
    }
}

private struct ShellCommandList: View {
    @Environment(\.metrics) private var metrics
    let rows: [ShellHistory.Row]
    let selection: Int
    let scroll: ScrollIntent
    let onActivate: (Int) -> Void

    var body: some View {
        let slots = FavoriteSlots.slots(for: rows.map(\.id))
        let selectedID = rows.indices.contains(selection) ? rows[selection].id : nil
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        ShellCommandRow(row: row, selected: row.id == selectedID, slot: slots[row.id])
                            .selectionFrame(row.id == selectedID)
                            .contentShape(Rectangle())
                            .onTapGesture { onActivate(index) }
                    }
                }
                .padding(.horizontal, metrics.spacing.md)
                .padding(.top, metrics.spacing.xs)
                .padding(.bottom, metrics.spacing.md)
                .hideNativeScrollers()
                .scrollOriginAnchor()
            }
            .edgeDissolve()
            .thinScrollbar()
            .scrollFollowsSelection(scroll, row: selectedID, atOrigin: selection == 0, proxy: proxy)
        }
    }
}

private struct ShellCommandRow: View {
    @Environment(\.metrics) private var metrics
    let row: ShellHistory.Row
    let selected: Bool
    let slot: Character?
    @State private var hovered = false

    private var fill: Color {
        if selected { return Theme.Colors.selection }
        return hovered ? Theme.Colors.rowHover : .clear
    }

    var body: some View {
        HStack(spacing: metrics.spacing.lg) {
            ResultRowSymbol(name: row.isTyped ? "terminal.fill" : "clock.arrow.circlepath")
            Text(verbatim: row.command)
                .font(metrics.typography.rowTitle.monospaced())
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: metrics.spacing.sm)
            SlotChordReveal(slot: slot)
        }
        .padding(.horizontal, metrics.spacing.md)
        .padding(.vertical, metrics.spacing.sm)
        .background(RoundedRectangle(cornerRadius: metrics.radius.row, style: .continuous).fill(fill))
        .armedHover($hovered)
    }
}
