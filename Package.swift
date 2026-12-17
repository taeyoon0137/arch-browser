// swift-tools-version: 5.10
import PackageDescription

// Maintained by hand. Add one target per feature module as it is written.
// CEFBridge compiles its own files and the CEF C++ wrapper, which scripts/setup_cef.sh copies from Frameworks/cef; run it first (docs/plan.md, Build Procedure).
let cefWrapperSources = [
    "CEFBridgeBrowser.mm",
    "CEFBridgeExtensions.mm",
    "CEFBridgeHelper.mm",
    "CEFBridgeRequestContext.mm",
    "CEFBridgeRequestRules.mm",
    "CEFBridgeRuntime.mm",
    "wrapper_src/base",
    "wrapper_src/cpptoc",
    "wrapper_src/ctocpp",
    "wrapper_src/shutdown_checker.cc",
    "wrapper_src/transfer_util.cc",
    "wrapper_src/wrapper/cef_byte_read_handler.cc",
    "wrapper_src/wrapper/cef_closure_task.cc",
    "wrapper_src/wrapper/cef_message_router.cc",
    "wrapper_src/wrapper/cef_message_router_utils.cc",
    "wrapper_src/wrapper/cef_resource_manager.cc",
    "wrapper_src/wrapper/cef_scoped_library_loader_mac.mm",
    "wrapper_src/wrapper/cef_scoped_sandbox_context_mac.mm",
    "wrapper_src/wrapper/cef_scoped_temp_dir.cc",
    "wrapper_src/wrapper/cef_stream_resource_handler.cc",
    "wrapper_src/wrapper/cef_xml_object.cc",
    "wrapper_src/wrapper/cef_zip_archive.cc",
    "wrapper_src/wrapper/libcef_dll_dylib.cc",
    "wrapper_src/wrapper/libcef_dll_wrapper.cc",
    "wrapper_src/wrapper/libcef_dll_wrapper2.cc",
]

let package = Package(
    name: "ArchBrowser",
    // Each module that shows text keeps its strings in `Resources/Localizable.xcstrings`, with English as the source (`docs/localization.md`).
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ARCHEngine", targets: ["ARCHEngine"]),
        .library(name: "ARCHPrivateAPI", targets: ["ARCHPrivateAPI"]),
        .library(name: "ARCHEngineWebKit", targets: ["ARCHEngineWebKit"]),
        .library(name: "ARCHEngineChromium", targets: ["ARCHEngineChromium"]),
        .library(name: "Browsing", targets: ["Browsing"]),
        .library(name: "Preferences", targets: ["Preferences"]),
        .library(name: "History", targets: ["History"]),
        .library(name: "Import", targets: ["Import"]),
        .library(name: "Onboarding", targets: ["Onboarding"]),
        .library(name: "AI", targets: ["AI"]),
        .library(name: "Plugins", targets: ["Plugins"]),
        .library(name: "Extensions", targets: ["Extensions"]),
        .library(name: "Terminal", targets: ["Terminal"]),
        .library(name: "AgentControl", targets: ["AgentControl"]),
        .library(name: "Agent", targets: ["Agent"]),
        .library(name: "Events", targets: ["Events"]),
        .library(name: "Hooks", targets: ["Hooks"]),
        .library(name: "Sync", targets: ["Sync"]),
        .executable(name: "Arch", targets: ["Arch"]),
        .executable(name: "ArchHelper", targets: ["ArchHelper"]),
        .executable(name: "arch-cli", targets: ["ArchCLI"]),
    ],
    // Sparkle checks for and installs app updates from the project's GitHub Releases (`docs/updates.md`). Only the app target uses it, and the version is pinned.
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"),
        // SwiftMath typesets LaTeX in agent replies with Core Text, in the app's own views. Only the Agent module uses it, and the version is pinned.
        .package(url: "https://github.com/mgriebling/SwiftMath", exact: "1.7.3"),
    ],
    targets: [
        .target(name: "ARCHEngine", path: "Packages/ARCHKit/Sources/ARCHEngine", resources: [.process("Resources")]),
        .target(name: "ARCHPrivateAPI", path: "Packages/ARCHKit/Sources/ARCHPrivateAPI"),
        .target(name: "ARCHEngineWebKit", dependencies: ["ARCHEngine", "ARCHPrivateAPI"], path: "Packages/ARCHKit/Sources/ARCHEngineWebKit", resources: [.process("Resources")]),
        .target(
            name: "CEFBridge",
            path: "Packages/ARCHKit/Sources/CEFBridge",
            sources: cefWrapperSources,
            publicHeadersPath: "include",
            cxxSettings: [
                .headerSearchPath("cefroot"),
                .define("WRAPPING_CEF_SHARED"),
                // The bridge uses the experimental CEF API that Arch's engine adds, such as DevTools in a view, so the wrapper and the bridge build against that API version. CEF picks it when no version is set; this keeps the choice explicit.
                .define("CEF_API_VERSION", to: "CEF_API_VERSION_EXPERIMENTAL"),
                .unsafeFlags(["-fno-rtti", "-fno-exceptions", "-fno-threadsafe-statics", "-fobjc-call-cxx-cdtors", "-Wno-unused-parameter", "-Wno-narrowing"]),
            ],
            linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("IOSurface")]
        ),
        .target(name: "ARCHEngineChromium", dependencies: ["ARCHEngine", "ARCHPrivateAPI", "CEFBridge"], path: "Packages/ARCHKit/Sources/ARCHEngineChromium", resources: [.process("Resources")]),
        .target(name: "History", path: "Packages/ARCH/Sources/History", resources: [.process("Resources")], linkerSettings: [.linkedLibrary("sqlite3")]),
        // `Events` gives script plugins their events (`docs/hooks.md`, Plugins).
        .target(name: "Plugins", dependencies: ["ARCHEngine", "AI", "Events"], path: "Packages/ARCH/Sources/Plugins", resources: [.process("Resources")]),
        .target(name: "Extensions", dependencies: ["ARCHEngine", "Plugins", "AI"], path: "Packages/ARCH/Sources/Extensions", resources: [.process("Resources")]),
        .target(name: "Browsing", dependencies: ["ARCHEngine", "ARCHPrivateAPI", "History", "Plugins", "Extensions", "AI", "Agent", "Events", "Hooks", "Controls"], path: "Packages/ARCH/Sources/Browsing", resources: [.process("Resources")]),
        .target(name: "AI", path: "Packages/ARCH/Sources/AI", resources: [.process("Resources")]),
        // Arch's shared controls: text fields, buttons, and their color roles, which every module with UI uses, so it depends on none of them.
        .target(name: "Controls", dependencies: ["ARCHPrivateAPI"], path: "Packages/ARCH/Sources/Controls"),
        .target(name: "Terminal", dependencies: ["Controls"], path: "Packages/ARCH/Sources/Terminal", resources: [.process("Resources")]),
        .target(name: "Sync", dependencies: ["Browsing", "ARCHEngine", "Plugins"], path: "Packages/ARCH/Sources/Sync", resources: [.process("Resources")]),
        // libbsm reads process IDs from audit tokens.
        .target(name: "AgentControl", path: "Packages/ARCH/Sources/AgentControl", linkerSettings: [.linkedFramework("Security"), .linkedLibrary("bsm")]),
        .target(name: "Agent", dependencies: ["ARCHEngine", "ARCHPrivateAPI", "AI", "AgentControl", "Events", "Controls", .product(name: "SwiftMath", package: "SwiftMath")], path: "Packages/ARCH/Sources/Agent", resources: [.process("Resources")]),
        // `AI` gives site patterns and `AgentControl` the agent channel's address reduction and untrusted blocks, which the outside view uses.
        .target(name: "Events", dependencies: ["ARCHEngine", "AI", "AgentControl"], path: "Packages/ARCH/Sources/Events"),
        // `Agent` gives the agent run's values and the sealed file, `AgentControl` the JSON values that keep a later build's members of `hooks.json`, and `Plugins` the script runtime that JavaScript hooks run in.
        .target(name: "Hooks", dependencies: ["Events", "AI", "Plugins", "Agent", "AgentControl", "Controls"], path: "Packages/ARCH/Sources/Hooks", resources: [.process("Resources")]),
        .target(name: "Preferences", dependencies: ["ARCHEngine", "Browsing", "AI", "Plugins", "Extensions", "Agent", "AgentControl", "Events", "Hooks", "Sync", "Controls", "Onboarding", "Import"], path: "Packages/ARCH/Sources/Preferences", resources: [.process("Resources")]),
        .target(name: "Import", dependencies: ["Browsing", "History", "Extensions", "AI"], path: "Packages/ARCH/Sources/Import", resources: [.process("Resources")], linkerSettings: [.linkedLibrary("sqlite3")]),
        .target(name: "Onboarding", dependencies: ["Browsing", "Import", "Agent", "AI", "Controls"], path: "Packages/ARCH/Sources/Onboarding", resources: [.process("Resources")]),
        // `scripts/bundle_app.sh` copies the scripting definition into the bundle and embeds Sparkle's framework.
        .executableTarget(name: "Arch", dependencies: ["ARCHEngine", "Browsing", "Preferences", "History", "Import", "Onboarding", "Plugins", "Terminal", "Agent", "Hooks", "Sync", "ARCHEngineWebKit", "ARCHEngineChromium", "CEFBridge", .product(name: "Sparkle", package: "Sparkle")], path: "Packages/ARCHApp/Sources/Arch", exclude: ["Arch.sdef"], resources: [.process("Resources")]),
        .executableTarget(name: "ArchHelper", dependencies: ["CEFBridge"], path: "Packages/ARCHApp/Sources/ArchHelper"),
        // `scripts/bundle_app.sh` copies it into Contents/Helpers as arch-cli, with arch-mcp as a link to it.
        .executableTarget(name: "ArchCLI", dependencies: ["AgentControl"], path: "Packages/ARCHApp/Sources/ArchCLI"),
        // A disposable app bundle starts this test executable with the real renderer and helper processes.
        .executableTarget(name: "ARCHEngineReadCheck", dependencies: ["ARCHEngineChromium", "CEFBridge"], path: "Packages/ARCHKit/Tests/ARCHEngineReadCheck"),
        .executableTarget(name: "ARCHEngineInputCheck", dependencies: ["ARCHEngineChromium", "CEFBridge"], path: "Packages/ARCHKit/Tests/ARCHEngineInputCheck"),
        // Needs no CEF framework: the bridge loads it at run time, and these tests start no Chromium engine. The WebKit adapter is there for the context menu parity tests, which make WebKit web views without a page.
        .testTarget(name: "ARCHEngineChromiumTests", dependencies: ["ARCHEngineChromium", "ARCHEngineWebKit", "ARCHTestSupport"], path: "Packages/ARCHKit/Tests/ARCHEngineChromiumTests"),
        // `Fixtures/Agent` holds the Claude Code and Codex streams that the agent session decoders are written against.
        .testTarget(name: "AITests", dependencies: ["AI", "Plugins"], path: "Packages/ARCH/Tests/AITests", resources: [.copy("Fixtures")]),
        .testTarget(name: "ARCHEngineTests", dependencies: ["ARCHEngine"], path: "Packages/ARCHKit/Tests/ARCHEngineTests"),
        .testTarget(name: "ARCHEngineWebKitTests", dependencies: ["ARCHEngineWebKit", "ARCHPrivateAPI"], path: "Packages/ARCHKit/Tests/ARCHEngineWebKitTests"),
        .testTarget(name: "ARCHPrivateAPITests", dependencies: ["ARCHPrivateAPI", "ARCHTestSupport"], path: "Packages/ARCHKit/Tests/ARCHPrivateAPITests"),
        // Test helpers that every test target may use: `TestDefaults` makes defaults suites that leave no file in the user's Preferences folder.
        .target(name: "ARCHTestSupport", path: "Packages/ARCHKit/Tests/ARCHTestSupport"),
        .testTarget(name: "ARCHTestSupportTests", dependencies: ["ARCHTestSupport"], path: "Packages/ARCHKit/Tests/ARCHTestSupportTests"),
        .testTarget(name: "AgentControlTests", dependencies: ["AgentControl"], path: "Packages/ARCH/Tests/AgentControlTests"),
        // `Fixtures` holds the pages the snapshot and action scripts run on in WebKit.
        .testTarget(name: "AgentTests", dependencies: ["Agent", "ARCHEngineWebKit", "Events", "Controls", "ARCHTestSupport"], path: "Packages/ARCH/Tests/AgentTests", resources: [.copy("Fixtures")]),
        // Reads store pages from hosts that stand in for the Web Store's through `Extensions`.
        .testTarget(name: "BrowsingTests", dependencies: ["Browsing", "Extensions", "Import", "Controls", "ARCHTestSupport"], path: "Packages/ARCH/Tests/BrowsingTests"),
        .testTarget(name: "EventsTests", dependencies: ["Events"], path: "Packages/ARCH/Tests/EventsTests"),
        // `Fixtures` holds a sample web extension that the tests load into WebKit.
        .testTarget(name: "ExtensionsTests", dependencies: ["Extensions", "ARCHEngineWebKit"], path: "Packages/ARCH/Tests/ExtensionsTests", resources: [.copy("Fixtures")]),
        .testTarget(name: "HistoryTests", dependencies: ["History"], path: "Packages/ARCH/Tests/HistoryTests"),
        // `Fixtures` holds the hook scripts that the JavaScript and shell runners' tests run.
        .testTarget(name: "HooksTests", dependencies: ["Hooks"], path: "Packages/ARCH/Tests/HooksTests", resources: [.copy("Fixtures")]),
        // Links SQLite to build its synthetic databases.
        .testTarget(name: "ImportTests", dependencies: ["Import", "Browsing", "History", "Extensions"], path: "Packages/ARCH/Tests/ImportTests", linkerSettings: [.linkedLibrary("sqlite3")]),
        .testTarget(name: "OnboardingTests", dependencies: ["Onboarding", "Agent", "Browsing", "ARCHTestSupport"], path: "Packages/ARCH/Tests/OnboardingTests"),
        // `Fixtures` holds a sample script plugin that the tests install and run.
        .testTarget(name: "PluginsTests", dependencies: ["Plugins", "ARCHTestSupport"], path: "Packages/ARCH/Tests/PluginsTests", resources: [.copy("Fixtures")]),
        .testTarget(name: "PreferencesTests", dependencies: ["Preferences", "Browsing", "Sync", "ARCHTestSupport"], path: "Packages/ARCH/Tests/PreferencesTests"),
        // The settings tests compare the synced keys and values with the constants of `ARCHEngine`, `Browsing`, and `Preferences`.
        .testTarget(name: "SyncTests", dependencies: ["Sync", "ARCHEngine", "Browsing", "Preferences", "ARCHTestSupport"], path: "Packages/ARCH/Tests/SyncTests"),
        .testTarget(name: "TerminalTests", dependencies: ["Terminal"], path: "Packages/ARCH/Tests/TerminalTests"),
    ],
    cxxLanguageStandard: .cxx20
)
