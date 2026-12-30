// swift-tools-version: 5.10
import PackageDescription

let modules: [(String, [Target.Dependency])] = [
    ("CommandAPI", []),
    ("Controls", []),
    ("CommandRuntime", ["CommandAPI"]),
    ("AppShell", ["CommandAPI", "Controls"]),
    ("Input", ["CommandAPI", "Controls"]),
    ("Launcher", ["CommandAPI"]),
    ("Preferences", ["CommandAPI"]),
    ("ImageAccess", ["CommandAPI"]),
    ("Capture", ["CommandAPI", "Controls", "ImageAccess"]),
    ("Annotation", ["CommandAPI", "Controls", "ImageAccess"]),
    ("OCR", ["CommandAPI", "ImageAccess"]),
    ("Overlay", ["CommandAPI", "Controls", "ImageAccess"]),
    ("Clipboard", ["CommandAPI", "ImageAccess"]),
    ("WindowLayout", ["CommandAPI"]),
    ("History", ["CommandAPI", "Controls"]),
    ("SystemCommands", ["CommandAPI"]),
    ("Audio", ["CommandAPI"]),
    ("Snippets", ["CommandAPI", "Controls"]),
    ("RaycastImport", ["CommandAPI"]),
    ("Meetings", ["CommandAPI", "Controls"]),
    ("Browsers", ["CommandAPI", "Controls"]),
    ("Calculator", ["CommandAPI"]),
    ("Quicklinks", ["CommandAPI", "Controls"]),
    ("AppleShortcuts", ["CommandAPI"]),
    ("Assistant", ["CommandAPI", "Controls"]),
    ("BrowserPages", ["CommandAPI"]),
    (
        "SettingsBridge",
        ["CommandAPI", "Preferences", "Input", "Launcher", "Snippets", "Quicklinks", "Browsers", "Assistant", "SystemCommands"]
    ),
]

let package = Package(
    name: "CapeshiftModules",
    platforms: [.macOS(.v14)],
    products: modules.map { .library(name: $0.0, targets: [$0.0]) },
    targets: modules.map { name, dependencies in
        .target(name: name, dependencies: dependencies, resources: name == "AppShell" ? [.process("SettingsIcons.xcassets")] : [])
    } + [
        .testTarget(name: "CapeshiftTests", dependencies: modules.map { .byName(name: $0.0) })
    ]
)
