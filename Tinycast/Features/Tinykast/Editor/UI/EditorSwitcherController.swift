import AppKit
import Observation
import SwiftUI

/// The quick switcher: open windows, then notes, then recent files, filtered as the user types.
@MainActor
final class EditorSwitcherController: NSObject, NSWindowDelegate {
    @MainActor
    @Observable
    final class Model {
        let items: [EditorSwitcherItem]
        var query = "" {
            didSet { selection = 0 }
        }
        var selection = 0

        init(items: [EditorSwitcherItem]) { self.items = items }

        var results: [EditorSwitcherItem] { EditorSwitcherList.filter(items, query: query) }

        func move(by step: Int) {
            guard !results.isEmpty else { return }
            selection = min(max(0, selection + step), results.count - 1)
        }
    }

    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }

        override func cancelOperation(_ sender: Any?) { close() }
    }

    private var panel: NSPanel?

    func show(_ items: [EditorSwitcherItem], onPick: @escaping @MainActor (EditorSwitcherItem) -> Void) {
        close()
        let model = Model(items: items)
        let panel = Panel(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 360),
            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.delegate = self
        panel.contentView = NSHostingView(
            rootView: EditorSwitcherView(model: model) { [weak self] item in
                self?.close()
                onPick(item)
            })
        if let frame = NSApp.keyWindow?.frame {
            panel.setFrameOrigin(NSPoint(x: frame.midX - 260, y: frame.midY - 80))
        } else {
            panel.center()
        }
        self.panel = panel
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        guard let panel else { return }
        self.panel = nil
        panel.close()
    }

    /// Clicking away dismisses it, as Escape does; it never closes the window behind it.
    func windowDidResignKey(_ notification: Notification) { close() }
}

private struct EditorSwitcherView: View {
    @Bindable var model: EditorSwitcherController.Model
    let onPick: (EditorSwitcherItem) -> Void
    @FocusState private var isSearching: Bool

    var body: some View {
        VStack(spacing: 0) {
            TextField(text: $model.query) { Text("Search files", tableName: "Tinykast") }
                .textFieldStyle(.plain)
                .font(.title3)
                .padding(Theme.Spacing.lg)
                .focused($isSearching)
                .onSubmit(pick)
                .onKeyPress(.upArrow) { step(-1) }
                .onKeyPress(.downArrow) { step(1) }
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(model.results.enumerated()), id: \.element.id) { index, item in
                            row(item, isSelected: index == model.selection)
                                .id(item.id)
                                .contentShape(Rectangle())
                                .onTapGesture { onPick(item) }
                        }
                    }
                }
                .onChange(of: model.selection) { _, selection in
                    if model.results.indices.contains(selection) { proxy.scrollTo(model.results[selection].id) }
                }
            }
        }
        .onAppear { isSearching = true }
    }

    private func row(_ item: EditorSwitcherItem, isSelected: Bool) -> some View {
        HStack(spacing: Theme.Spacing.md) {
            Image(systemName: item.source == .window ? "macwindow" : item.source == .note ? "note.text" : "clock")
                .foregroundStyle(Theme.Colors.textSecondary)
            Text(item.name)
            Spacer(minLength: Theme.Spacing.md)
            Text((item.folder as NSString).abbreviatingWithTildeInPath)
                .font(.caption)
                .foregroundStyle(Theme.Colors.textTertiary)
                .lineLimit(1)
                .truncationMode(.head)
        }
        .padding(.horizontal, Theme.Spacing.lg)
        .padding(.vertical, Theme.Spacing.sm)
        .background(isSelected ? Theme.Colors.selection : .clear)
    }

    private func step(_ by: Int) -> KeyPress.Result {
        model.move(by: by)
        return .handled
    }

    private func pick() {
        guard model.results.indices.contains(model.selection) else { return }
        onPick(model.results[model.selection])
    }
}
