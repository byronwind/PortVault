// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "portvault",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "PortVault", targets: ["PortVaultApp"]),
        .executable(name: "portvault-askpass", targets: ["AskPass"]),
        .library(name: "PortVaultCore", targets: ["PortVaultCore"]),
    ],
    targets: [
        // Pure logic: parsing, process wrappers, tunnels, local store. No UI code.
        .target(
            name: "PortVaultCore",
            path: "Sources/PortVaultCore"
        ),
        // The SwiftUI application.
        // The UI strings (Resources/*.lproj) go straight into the app bundle via
        // scripts/build-app.sh, so Bundle.main can find them; SwiftPM need not copy them.
        .executableTarget(
            name: "PortVaultApp",
            dependencies: ["PortVaultCore"],
            path: "Sources/App",
            exclude: ["Resources"]
        ),
        // Tiny helper that ssh invokes (via SSH_ASKPASS) to route passphrase /
        // host key prompts back to the running app over a Unix socket.
        .executableTarget(
            name: "AskPass",
            path: "Sources/AskPass"
        ),
        .testTarget(
            name: "PortVaultCoreTests",
            dependencies: ["PortVaultCore"],
            path: "Tests/PortVaultCoreTests"
        ),
    ]
)
