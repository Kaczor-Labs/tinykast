import SwiftUI

/// One section per add-on title: each switch, then what an enabled switch adds.
struct TinykastSettingsView: View {
    @Environment(AppCore.self) private var core

    var body: some View {
        let host = core.tinykast.host
        if host.slots.isEmpty {
            ContentUnavailableView(
                String(localized: "No add-ons", table: "Tinykast"), systemImage: SettingsTab.tinykast.systemImage)
        } else {
            Form {
                if host.switches.contains(where: { $0.needsAccessibility && host.switchStore.isEnabled($0.id) }),
                    !Permissions.isAccessibilityTrusted()
                {
                    Section {
                        LabeledContent(String(localized: "Some add-ons need Accessibility access", table: "Tinykast")) {
                            Button(String(localized: "Open Settings", table: "Tinykast")) {
                                Permissions.openAccessibilitySettings()
                            }
                        }
                    }
                }
                ForEach(Self.sections(host.slots), id: \.section) { section in
                    Section(section.section.title) {
                        ForEach(section.slots) { slot in
                            ForEach(slot.addon.switches) { item in
                                TinykastSwitchRows(slot: slot, item: item, store: host.switchStore)
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
        }
    }

    /// Add-ons of one section share it, in the order the first of them registered.
    static func sections(_ slots: [TinykastHost.Slot]) -> [(section: TinykastSection, slots: [TinykastHost.Slot])] {
        slots.reduce(into: []) { sections, slot in
            if let index = sections.firstIndex(where: { $0.section == slot.addon.section }) {
                sections[index].slots.append(slot)
            } else {
                sections.append((slot.addon.section, [slot]))
            }
        }
    }
}

private struct TinykastSwitchRows: View {
    let slot: TinykastHost.Slot
    let item: TinykastSwitch
    let store: TinykastSwitchStore

    var body: some View {
        Toggle(isOn: isOn) {
            Text(item.title)
            if let subtitle = item.subtitle { Text(subtitle) }
        }
        if store.isEnabled(item.id) {
            ForEach(slot.addon.commands.filter { $0.switchID == item.id }) { command in
                FeatureCommandRow(entry: AppEntry(command))
            }
            let rows = slot.addon.settings.filter { $0.switchID == item.id }
            ForEach(rows.indices, id: \.self) { rows[$0].view(slot.context) }
        }
    }

    private var isOn: Binding<Bool> {
        Binding(get: { store.isOn(item.id) }, set: { store.set(item.id, on: $0) })
    }
}
