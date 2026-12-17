import Foundation
import Testing

@testable import PatchedArchiveKit

@Test func patchedVersions() {
    #expect(Entry.isPatchedVersion("4.4.0.isomer.1"))
    #expect(Entry.isPatchedVersion("4.4.0.isomer.2"))
    #expect(Entry.isPatchedVersion("2.10.1.applecross.1"))
    #expect(!Entry.isPatchedVersion("0.70.1"))
    #expect(!Entry.isPatchedVersion("4.4.0"))
}

@Test func paxRecordCountsItsOwnLength() {
    let record = Tar.paxRecord("path", String(repeating: "a", count: 95))
    #expect(record.utf8.count == Int(record.prefix(while: { $0 != " " }))!)
}

@Test func longPathsSplitOrUsePax() {
    let short = "rules_swift-4.4.0.isomer.1/MODULE.bazel"
    #expect(Tar.ustarSplit(short)! == ([], Array(short.utf8)))
    let long = String(repeating: "d/", count: 60) + "file.txt"
    let split = Tar.ustarSplit(long)!
    #expect(split.name == Array("file.txt".utf8))
    let tooLong = String(repeating: "d", count: 160) + "/f"
    #expect(Tar.ustarSplit(tooLong) == nil)
    #expect(Tar.header(path: tooLong, type: .file, mode: 0o644, size: 0).count == 512 * 3)
}

/// The same tree gives the same bytes, whatever its files' times; `tar` reads it back.
@Test func archiveIsReproducibleAndReadable() throws {
    let fileManager = FileManager.default
    let root = fileManager.temporaryDirectory.appending(path: "tar-test-\(UUID().uuidString)")
    defer { try? fileManager.removeItem(at: root) }
    let tree = root.appending(path: "tree")
    try fileManager.createDirectory(at: tree.appending(path: "b/c"), withIntermediateDirectories: true)
    try Data("module(name = \"m\")\n".utf8).write(to: tree.appending(path: "MODULE.bazel"))
    try Data("#!/bin/sh\n".utf8).write(to: tree.appending(path: "b/run.sh"))
    try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tree.appending(path: "b/run.sh").path)
    let deep = String(repeating: "x", count: 130)
    try Data().write(to: tree.appending(path: "b/c/\(deep)"))
    try fileManager.createSymbolicLink(atPath: tree.appending(path: "link").path, withDestinationPath: "MODULE.bazel")

    let first = try Tar.archive(tree, prefix: "m-1.0.isomer.1")
    try fileManager.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)],
                                  ofItemAtPath: tree.appending(path: "MODULE.bazel").path)
    #expect(try Tar.archive(tree, prefix: "m-1.0.isomer.1") == first)

    let file = root.appending(path: "a.tar")
    try first.write(to: file)
    let listing = try Command.run(["tar", "-tvf", file.path]).output
    #expect(listing.contains("m-1.0.isomer.1/b/c/\(deep)"))
    #expect(listing.contains("-rwxr-xr-x"))
    #expect(listing.contains("m-1.0.isomer.1/link -> MODULE.bazel"))
    let out = root.appending(path: "out")
    try fileManager.createDirectory(at: out, withIntermediateDirectories: true)
    try Command.run(["tar", "-xf", file.path, "-C", out.path])
    #expect(try Data(contentsOf: out.appending(path: "m-1.0.isomer.1/MODULE.bazel"))
        == Data("module(name = \"m\")\n".utf8))
}

/// A registry with patched and unpatched versions, in a folder of its own.
private func registryWithVersions(_ versions: [String: [String]]) throws -> Registry {
    let root = FileManager.default.temporaryDirectory.appending(path: "registry-\(UUID().uuidString)")
    for (module, list) in versions {
        for version in list {
            let folder = root.appending(path: "modules/\(module)/\(version)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(#"{"url": "https://example.com/\#(module).tar.gz", "integrity": "sha256-x"}"#.utf8)
                .write(to: folder.appending(path: "source.json"))
        }
    }
    return Registry(root: root)
}

/// publish takes exactly the listed versions: never another patched version, whether or not one is named.
@Test func publishTakesExactlyTheList() throws {
    let registry = try registryWithVersions([
        "rules_swift": ["4.3.0.isomer.2", "4.4.0.isomer.1", "4.4.0"],
        "hermetic_android_toolchains": ["0.5.0.isomer.2", "0.5.0.isomer.3"],
        "flatbuffers": ["25.12.19.isomer.1"],
    ])
    defer { try? FileManager.default.removeItem(at: registry.root) }
    let list = try ReleaseList(text: """
        # released
        rules_swift@4.4.0.isomer.1
        hermetic_android_toolchains@0.5.0.isomer.3  # the Android toolchains

        """)
    let listed = try list.entries(in: registry).map(\.description)
    #expect(listed == ["rules_swift@4.4.0.isomer.1", "hermetic_android_toolchains@0.5.0.isomer.3"])
    let named = try list.entries(in: registry, named: ["hermetic_android_toolchains@0.5.0.isomer.3"])
    #expect(named.map { $0.description } == ["hermetic_android_toolchains@0.5.0.isomer.3"])
    #expect(throws: Failure.self) { try list.entries(in: registry, named: ["rules_swift@4.3.0.isomer.2"]) }
    #expect(throws: Failure.self) { try list.entries(in: registry, named: ["flatbuffers@25.12.19.isomer.1"]) }
    // A listed version the registry lacks, or one that isn't patched, is an error, not skipped.
    #expect(throws: Failure.self) { try ReleaseList(text: "rules_swift@4.4.0.isomer.9").entries(in: registry) }
    #expect(throws: Failure.self) { try ReleaseList(text: "rules_swift@4.4.0").entries(in: registry) }
    #expect(throws: Failure.self) { try ReleaseList(text: "rules_swift 4.4.0.isomer.1") }
    #expect(throws: Failure.self) { try ReleaseList(text: "rules_swift@4.4.0.isomer.1\nrules_swift@4.4.0.isomer.1") }
}

/// The repository's own list names patched versions the registry has.
@Test func repositoryListResolves() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../..").standardizedFileURL
    let registry = Registry(root: root)
    let entries = try ReleaseList(in: registry).entries(in: registry)
    #expect(!entries.isEmpty)
    #expect(entries.allSatisfy { $0.isPatched })
}
