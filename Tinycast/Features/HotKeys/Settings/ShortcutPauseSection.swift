import AppKit
import SwiftUI

/// Apps that keep their own chords, and the Tinycast shortcuts that still work inside them.
struct ShortcutPauseSection: View {
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Section {
            SettingsRow(
                title: "Pause shortcuts in these apps",
                subtitle: String(
                    localized: "While one of them is in front, its keys go to it instead of Tinycast."),
                subtitleLineLimit: 2,
                anchor: .generalPausedApps
            ) {
                EmptyView()
            }
            DisabledApplicationsList(bundleIDs: $settings.hotKeyPausedApps)
        } header: {
            SettingsSectionHeader(.generalPausedApps)
        }

        let actions = core.hotKeys.boundComboActions
        if !actions.isEmpty {
            Section {
                ForEach(actions, id: \.defaultsKey) { action in
                    Toggle(isOn: alwaysOn(action)) {
                        Text(verbatim: name(of: action))
                        if let keycaps = core.hotKeys.binding(for: action)?.keycaps {
                            Text(verbatim: keycaps.joined())
                        }
                    }
                }
            } header: {
                Text("Keep Working in Paused Apps")
            } footer: {
                Text("A shortcut switched on here still works while a paused app is in front.")
            }
        }
    }

    private func alwaysOn(_ action: HotKeyAction) -> Binding<Bool> {
        let key = action.defaultsKey
        return Binding(
            get: { settings.hotKeyAlwaysOn.contains(key) },
            set: { on in
                settings.hotKeyAlwaysOn.removeAll { $0 == key }
                if on { settings.hotKeyAlwaysOn.append(key) }
            })
    }

    /// Settings' own process has no app index, so an app's name comes from Launch Services.
    private func name(of action: HotKeyAction) -> String {
        if case .app(let bundleID) = action,
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        {
            return FileManager.default.displayName(atPath: url.path)
        }
        return core.hotKeys.displayName(of: action)
    }
}
