import SwiftUI

/// One section per registered add-on: its switches, then what each enabled switch adds.
struct TinykastSettingsView: View {
    @Environment(AppCore.self) private var core

    var body: some View {
        let host = core.tinykast.host
        if host.slots.isEmpty {
            ContentUnavailableView(
                String(localized: "No add-ons", table: "Tinykast"), systemImage: SettingsTab.tinykast.systemImage)
        }
        Form {
            ForEach(host.slots) { slot in
                Section(slot.addon.title) {
                    ForEach(slot.addon.switches) { item in
                        TinykastSwitchRows(slot: slot, item: item, store: host.switchStore)
                    }
                }
            }
        }
        .formStyle(.grouped)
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
