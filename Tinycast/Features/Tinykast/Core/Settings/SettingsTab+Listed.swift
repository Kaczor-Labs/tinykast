extension SettingsTab {
    /// The panes Settings lists: every case, less the add-on tab while no add-on is registered.
    static var listed: [SettingsTab] { allCases.filter { $0 != .tinykast } + TinykastRegistry.settingsTabs }
}
