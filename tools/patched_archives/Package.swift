// swift-tools-version: 6.0
// patched-archives: each patched version in this registry (a version like 4.4.0.isomer.1, upstream's source and
// the entry's patches) as one archive of its own, with the patches applied, so a build can take the module by
// `archive_override(urls = …, integrity = …)` without listing this registry. The Archives workflow
// (.github/workflows/archives.yml) publishes each one as a release of this repository; README.md, "Patched
// versions as archives".
import PackageDescription

let package = Package(
    name: "patched_archives",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "patched-archives", targets: ["patched-archives"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
        // SHA-256 for the archives' and patches' integrity: CryptoKit's API on Linux too.
        .package(url: "https://github.com/apple/swift-crypto.git", "3.10.0"..<"5.0.0"),
    ],
    targets: [
        .target(
            name: "PatchedArchiveKit",
            dependencies: [.product(name: "Crypto", package: "swift-crypto")]),
        .executableTarget(
            name: "patched-archives",
            dependencies: [
                "PatchedArchiveKit",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]),
        .testTarget(name: "PatchedArchiveKitTests", dependencies: ["PatchedArchiveKit"]),
    ]
)
