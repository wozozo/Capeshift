import AppShell
import Assistant
import Audio
import BrowserPages
import Browsers
import Clipboard
import CommandAPI
import History
import Input
import Launcher
import Meetings
import Preferences
import Quicklinks
import RaycastImport
import SettingsBridge
import Snippets
import SwiftUI
import SystemCommands
import WindowLayout

/// Fills the pages of the settings window with the settings of each feature.
@MainActor struct SettingsPages {
    let keys: HotKeys
    let launcher: Launcher
    let quicklinks: QuicklinkLibrary
    let meetings: MeetingCalendar
    let browsers: BrowserRouter
    let clipboard: ClipboardFeature
    let ai: AIFeature
    let audio: AudioFeature
    let keyboard: KeyboardFeature
    let mouse: MouseFeature
    let sync: SettingsSync
    let raycast: RaycastImporter
    let saveSearch: (SearchPreferences) throws -> Void
    let open: (SettingsPage) -> Void
    let closeAudio: () -> Void

    /// The sheets that belong to the whole window.
    var sheets: some ViewModifier { SettingsSheets(sync: sync, raycast: raycast) }

    /// `selected` is the ID of a row to scroll to.
    @ViewBuilder func content(_ page: SettingsPage, selected: String?) -> some View {
        switch page {
        case .commands: ShortcutSettings(keys, selected: selected)
        case .audio: audioPage
        case .windows: WindowSettings(keys, preset: Self.magnetShortcuts, selected: selected)
        case .search: SyncedSearchSettings(sync: sync, launcher: launcher, save: saveSearch)
        case .calendar: MeetingSettings(meetings)
        case .browsers: BrowserSettings(browsers)
        case .clipboard:
            HistorySettings(
                clipboard.history,
                notice: {
                    ClipboardAccessNotice(
                        "macOS is blocking clipboard access. Always allow Capeshift to save your history.",
                        blocked: { clipboardAccessBlocked })
                },
                deleteEntries: { Task { await clipboard.presentHistory(Desktop.context(), deleting: true) } })
        case .colorPicker: colorPage
        case .snippets:
            ExpansionSettings(clipboard.expander)
            SnippetSettings(
                clipboard.snippets, openRaycastExport: { try raycast.open($0) },
                notice: {
                    ClipboardAccessNotice(
                        "macOS is blocking clipboard access. Your previous clipboard can’t be restored after a paste.",
                        blocked: { clipboardAccessBlocked })
                })
        case .quicklinks: QuicklinkSettings(quicklinks, openRaycastExport: { try raycast.open($0) })
        case .assistant:
            AssistantSettings(ai.assistant, commands: ai.commands)
            PageSettings(ai.pages)
        case .sync: SyncSettings(sync)
        case .mouse:
            if let controller = mouse.controller {
                MouseSettings(controller, keys: keys, remapper: keyboard.remapper, setup: mouse.setup)
            } else {
                Text("Mouse settings could not be loaded.")
            }
        case .keyboard:
            RemapSettings(keyboard.remapper, keys: keys)
            LayerSettings(keyboard.layer)
            CleaningSettings(keyboard.cleaningDuration) { try keyboard.setCleaningDuration($0) }
        case .general, .appearance: EmptyView()
        }
    }

    @ViewBuilder private var audioPage: some View {
        AudioSettings(audio.devices, release: { try audio.release($0, $1) }, didSwitch: closeAudio)
        Section {
            CommandShortcuts(
                keys,
                ids: [
                    Microphone.shortcut.id, "audio.settings", "audio.chooseOutput", "audio.chooseInput",
                    "audio.toggleInputMute",
                ])
        } header: {
            Text("Shortcuts")
        } footer: {
            Text(
                "Microphone mute affects the default input. Apps using another microphone may still hear you. Assign device and linked shortcuts in Apps & Commands → Audio."
            )
        }
    }

    @ViewBuilder private var colorPage: some View {
        Section {
            CommandShortcuts(keys, ids: PickFormat.allCases.map(\.rawValue))
        } header: {
            Text("Formats & Shortcuts")
        } footer: {
            Text("Uncheck a format to hide it from the palette and menu bar and disable its shortcut.")
        }
        Section {
            Button("Open Clipboard Settings…") { open(.clipboard) }
        } footer: {
            Text("Turn on Save Clipboard History to see color swatches beside copied values.")
        }
    }

    private static var magnetShortcuts: HotKeys.Bindings {
        WindowLayout.magnetKeys.compactMapValues {
            try? SyncProfile.Key(key: $0.key, modifiers: $0.modifiers).shortcut()
        }
    }
}

private struct SettingsSheets: ViewModifier {
    let sync: SettingsSync
    let raycast: RaycastImporter

    func body(content: Content) -> some View { content.raycastImport(raycast).modifier(SyncReviewSheet(sync)) }
}

private struct SyncedSearchSettings: View {
    @ObservedObject var sync: SettingsSync
    let launcher: Launcher
    let save: (SearchPreferences) throws -> Void

    var body: some View {
        SearchSettings(launcher.preferences, editing: sync.setEditing, save: save).id(sync.generation)
    }
}
