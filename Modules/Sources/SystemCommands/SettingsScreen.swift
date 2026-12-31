import AppKit
import CommandAPI

/// A screen of System Settings.
struct SettingsScreen {
    /// The bundle ID of the extension that shows the screen, which System Settings accepts in a link.
    let id: String
    let name: String
    let aliases: [String]

    init(_ id: String, _ name: String, _ aliases: String...) {
        self.id = id
        self.name = name
        self.aliases = aliases
    }

    var candidate: Candidate {
        let info = Descriptor(
            openSettingsScreen.info.id, name + " Settings", openSettingsScreen.info.symbol, aliases: [name] + aliases,
            input: .text, visible: false, group: "System Settings")
        return Candidate(info, value: .text(id), id: "settings:" + id)
    }

    static let all = [
        SettingsScreen("com.apple.systempreferences.AppleIDSettings", "Apple Account", "Apple ID", "iCloud"),
        SettingsScreen("com.apple.Family-Settings.extension", "Family", "ファミリー"),
        SettingsScreen("com.apple.wifi-settings-extension", "Wi-Fi", "wifi", "wireless", "無線"),
        SettingsScreen("com.apple.BluetoothSettings", "Bluetooth", "ブルートゥース"),
        SettingsScreen("com.apple.Network-Settings.extension", "Network", "ネットワーク", "dns", "firewall"),
        SettingsScreen("com.apple.NetworkExtensionSettingsUI.NESettingsUIExtension", "VPN"),
        SettingsScreen("com.apple.Battery-Settings.extension", "Battery", "バッテリー", "energy", "省エネルギー"),
        SettingsScreen("com.apple.systempreferences.GeneralSettings", "General", "一般"),
        SettingsScreen("com.apple.SystemProfiler.AboutExtension", "About", "情報"),
        SettingsScreen("com.apple.Software-Update-Settings.extension", "Software Update", "ソフトウェアアップデート"),
        SettingsScreen("com.apple.settings.Storage", "Storage", "ストレージ"),
        SettingsScreen("com.apple.AirDrop-Handoff-Settings.extension", "AirDrop & Handoff", "AirPlay", "Continuity", "連係"),
        SettingsScreen("com.apple.LoginItems-Settings.extension", "Login Items & Extensions", "ログイン項目", "機能拡張"),
        SettingsScreen("com.apple.Localization-Settings.extension", "Language & Region", "言語と地域"),
        SettingsScreen("com.apple.Date-Time-Settings.extension", "Date & Time", "日付と時刻", "time zone"),
        SettingsScreen("com.apple.Sharing-Settings.extension", "Sharing", "共有", "ssh", "remote login"),
        SettingsScreen("com.apple.Time-Machine-Settings.extension", "Time Machine", "タイムマシン", "backup"),
        SettingsScreen("com.apple.Transfer-Reset-Settings.extension", "Transfer or Reset", "転送またはリセット", "erase"),
        SettingsScreen("com.apple.Startup-Disk-Settings.extension", "Startup Disk", "起動ディスク"),
        SettingsScreen("com.apple.Profiles-Settings.extension", "Device Management", "デバイス管理", "profiles"),
        SettingsScreen("com.apple.Accessibility-Settings.extension", "Accessibility", "アクセシビリティ"),
        SettingsScreen("com.apple.Appearance-Settings.extension", "Appearance", "外観"),
        // Called Control Center before macOS 26.
        SettingsScreen("com.apple.ControlCenter-Settings.extension", "Menu Bar", "メニューバー", "Control Center", "コントロールセンター"),
        SettingsScreen("com.apple.Desktop-Settings.extension", "Desktop & Dock", "dock", "デスクトップとDock"),
        SettingsScreen("com.apple.Displays-Settings.extension", "Displays", "ディスプレイ", "monitor", "resolution", "night shift"),
        SettingsScreen("com.apple.Siri-Settings.extension", "Siri", "Apple Intelligence"),
        SettingsScreen("com.apple.Spotlight-Settings.extension", "Spotlight"),
        SettingsScreen("com.apple.Wallpaper-Settings.extension", "Wallpaper", "壁紙", "background"),
        SettingsScreen("com.apple.Notifications-Settings.extension", "Notifications", "通知"),
        SettingsScreen("com.apple.Sound-Settings.extension", "Sound", "サウンド"),
        SettingsScreen("com.apple.Focus-Settings.extension", "Focus", "集中モード", "do not disturb"),
        SettingsScreen("com.apple.Screen-Time-Settings.extension", "Screen Time", "スクリーンタイム"),
        SettingsScreen("com.apple.Lock-Screen-Settings.extension", "Lock Screen", "ロック画面"),
        SettingsScreen("com.apple.settings.PrivacySecurity.extension", "Privacy & Security", "プライバシーとセキュリティ", "permissions"),
        SettingsScreen("com.apple.Touch-ID-Settings.extension", "Touch ID & Password", "Touch IDとパスワード", "fingerprint"),
        SettingsScreen("com.apple.Users-Groups-Settings.extension", "Users & Groups", "ユーザとグループ"),
        SettingsScreen("com.apple.Internet-Accounts-Settings.extension", "Internet Accounts", "インターネットアカウント"),
        SettingsScreen("com.apple.Game-Center-Settings.extension", "Game Center"),
        SettingsScreen("com.apple.WalletSettingsExtension", "Wallet & Apple Pay", "ウォレットとApple Pay"),
        SettingsScreen("com.apple.Keyboard-Settings.extension", "Keyboard", "キーボード", "input sources", "入力ソース"),
        SettingsScreen("com.apple.Mouse-Settings.extension", "Mouse", "マウス"),
        SettingsScreen("com.apple.Trackpad-Settings.extension", "Trackpad", "トラックパッド"),
        SettingsScreen("com.apple.Print-Scan-Settings.extension", "Printers & Scanners", "プリンタとスキャナ"),
    ]
}

/// The screens of System Settings, for the palette.
public let settingsScreens = SettingsScreen.all.map(\.candidate)

public let openSettingsScreen = Action(
    Descriptor("settings.system", "Open System Settings", "switch.2", input: .text, visible: false)
) { value, _ in
    guard case .text(let id) = value, let url = URL(string: "x-apple.systempreferences:" + id) else {
        throw Failure.invalid
    }
    guard await MainActor.run(body: { NSWorkspace.shared.open(url) }) else {
        throw Failure.message("Couldn’t open System Settings.")
    }
    return .none
}
