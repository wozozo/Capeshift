// swift-tools-version: 5.10
import PackageDescription

let modules: [(String, [Target.Dependency])] = [
    ("CommandAPI", []),
    ("CommandRuntime", ["CommandAPI"]),
    ("AppShell", ["CommandAPI"]),
    ("Input", ["CommandAPI"]),
    ("Launcher", ["CommandAPI"]),
    ("Preferences", ["CommandAPI"]),
    ("ImageAccess", ["CommandAPI"]),
    ("Capture", ["CommandAPI", "ImageAccess"]),
    ("Annotation", ["CommandAPI", "ImageAccess"]),
    ("OCR", ["CommandAPI", "ImageAccess"]),
    ("Overlay", ["CommandAPI", "ImageAccess"]),
    ("Clipboard", ["CommandAPI", "ImageAccess"]),
    ("WindowLayout", ["CommandAPI"]),
    ("History", ["CommandAPI"]),
    ("SystemCommands", ["CommandAPI"]),
    ("Audio", ["CommandAPI"]),
    ("Snippets", ["CommandAPI"]),
    ("RaycastImport", ["CommandAPI"]),
    ("Meetings", ["CommandAPI"]),
    ("Browsers", ["CommandAPI"]),
    ("Calculator", ["CommandAPI"]),
    ("Quicklinks", ["CommandAPI"]),
    ("AppleShortcuts", ["CommandAPI"]),
    ("Assistant", ["CommandAPI"]),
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
    targets: modules.map { .target(name: $0.0, dependencies: $0.1) } + [
        .testTarget(name: "CapeshiftTests", dependencies: modules.map { .byName(name: $0.0) })
    ]
)
