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

@Test func versionOrder() {
    #expect(Registry.versionPrecedes("4.3.0.isomer.2", "4.4.0.isomer.1"))
    #expect(Registry.versionPrecedes("4.9.0.isomer.1", "4.10.0.isomer.1"))
    #expect(Registry.versionPrecedes("0.5.0.isomer.9", "0.5.0.isomer.10"))
    #expect(!Registry.versionPrecedes("4.4.0.isomer.1", "4.4.0.isomer.1"))
    #expect(!Registry.versionPrecedes("4.4.0.isomer.2", "4.4.0.isomer.1"))
}

/// Each module's newest patched version, in module order: what `build` and `publish` take with no version named.
@Test func newestOfEachModule() {
    func entry(_ module: String, _ version: String) -> Entry {
        Entry(module: module, version: version, directory: URL(filePath: "/"), url: "", integrity: "",
              stripPrefix: "", patchStrip: 0, patches: [])
    }
    let newest = Registry.newest([
        entry("rules_swift", "4.4.0.isomer.1"), entry("rules_swift", "3.6.1.isomer.1"),
        entry("hermetic_android_toolchains", "0.5.0.isomer.3"), entry("rules_swift", "4.3.0.isomer.2"),
        entry("hermetic_android_toolchains", "0.5.0.isomer.1"),
    ])
    #expect(newest.map(\.description) == ["hermetic_android_toolchains@0.5.0.isomer.3", "rules_swift@4.4.0.isomer.1"])
}
