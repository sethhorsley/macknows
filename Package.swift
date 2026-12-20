// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "MacKnows",
    platforms: [.macOS(.v15)],
    targets: [.executableTarget(name: "MacKnows", linkerSettings: [.linkedLibrary("sqlite3")])]
)
