// swift-tools-version:5.10
import Foundation
import PackageDescription

let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let waCoreLibrary = packageRoot.appendingPathComponent("core/target/release/libwa_core.a").path
// Only the UniFFI C surface and Swift symbols leave the dylib; dead-strip then drops unused Rust std code.
let rustUnexportedList = packageRoot.appendingPathComponent("core/rust-internal.unexported").path

let package = Package(
    name: "AnyProof",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "AnyProofCore", type: .dynamic, targets: ["AnyProofCore"]),
    ],
    targets: [
        .systemLibrary(name: "wa_coreFFI"),
        .target(name: "WaCore", dependencies: ["wa_coreFFI"], linkerSettings: [.unsafeFlags([waCoreLibrary])]),
        .target(name: "AnyProofKit", dependencies: ["WaCore"]),
        .target(name: "AnyProofCore", dependencies: ["AnyProofKit"], linkerSettings: [
            .unsafeFlags(["-Xlinker", "-unexported_symbols_list", "-Xlinker", rustUnexportedList, "-Xlinker", "-dead_strip"]),
        ]),
        .executableTarget(name: "AnyProof"),
        .testTarget(name: "AnyProofKitTests", dependencies: ["AnyProofKit"]),
    ]
)
