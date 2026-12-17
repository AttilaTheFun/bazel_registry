import Crypto
import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A patched version's archive, made.
public struct BuiltArchive: Sendable {
    public let entry: Entry
    /// The uncompressed tar, which depends only on the patched tree (`Tar`).
    public let tar: Data
    /// `<module>-<version>.tar.gz`, in the folder it was made in.
    public let file: URL
    /// Its SRI integrity (`sha256-<base64>`).
    public let integrity: String
}

public enum Integrity {
    public static func sha256(_ data: Data) -> String {
        "sha256-" + Data(SHA256.hash(data: data)).base64EncodedString()
    }
}

/// Makes an entry's archive: upstream's archive (checked against the entry's integrity), unpacked at its
/// `strip_prefix`, the entry's patches applied in order (each checked against its hash) with GNU patch, as
/// tools/check_registry.py applies them, the result's MODULE.bazel checked against the entry's, then packed again
/// under `<module>-<version>/` (`Tar`) and compressed with `gzip -n -9`. The tree is the one Bazel makes from the
/// registry's entry: compared file by file with Bazel's own fetch of the entry (rules_swift 4.4.0.isomer.1,
/// hermetic_android_toolchains 0.5.0.isomer.3, and rules_apple 5.3.1.applecross.7, whose patch applies with fuzz).
public struct ArchiveBuilder: Sendable {
    public init() {}

    public func build(_ entry: Entry, into output: URL) async throws -> BuiltArchive {
        let fileManager = FileManager.default
        let scratch = fileManager.temporaryDirectory.appending(path: "patched-archives-\(UUID().uuidString)")
        try fileManager.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: scratch) }

        guard entry.url.hasSuffix(".tar.gz") || entry.url.hasSuffix(".tgz") else {
            throw Failure("\(entry): \(entry.url) isn't a .tar.gz (only those are supported)")
        }
        let upstream = try await download(entry.url)
        let upstreamIntegrity = Integrity.sha256(upstream)
        guard upstreamIntegrity == entry.integrity else {
            throw Failure("\(entry): \(entry.url) is \(upstreamIntegrity), not \(entry.integrity)")
        }
        let upstreamFile = scratch.appending(path: "upstream.tar.gz")
        try upstream.write(to: upstreamFile)
        let unpacked = scratch.appending(path: "source")
        try fileManager.createDirectory(at: unpacked, withIntermediateDirectories: true)
        try Command.run(["tar", "-xzf", upstreamFile.path, "-C", unpacked.path])
        let tree = entry.stripPrefix.isEmpty ? unpacked : unpacked.appending(path: entry.stripPrefix)
        guard fileManager.fileExists(atPath: tree.path) else {
            throw Failure("\(entry): the archive has no \(entry.stripPrefix)")
        }

        let before = Set(try Tar.paths(in: tree))
        for patch in entry.patches {
            let file = entry.patchFile(patch)
            let body = try Data(contentsOf: file)
            let integrity = Integrity.sha256(body)
            guard integrity == patch.integrity else {
                throw Failure("\(entry): patches/\(patch.name) is \(integrity), not \(patch.integrity)")
            }
            // GNU patch, leaving no backup files.
            let applied = try Command.run(
                ["patch", "-p\(entry.patchStrip)", "--forward", "--batch", "--no-backup-if-mismatch",
                 "-i", file.path],
                in: tree, check: false)
            guard applied.status == 0 else {
                throw Failure("\(entry): patches/\(patch.name) doesn't apply: \(applied.output)")
            }
        }
        let leftovers = try Tar.paths(in: tree).filter {
            !before.contains($0) && ($0.hasSuffix(".orig") || $0.hasSuffix(".rej"))
        }
        guard leftovers.isEmpty else {
            throw Failure("\(entry): patching left \(leftovers.joined(separator: ", "))")
        }
        // Upstream may have none: a patch can add it.
        let moduleFile = tree.appending(path: "MODULE.bazel")
        guard fileManager.fileExists(atPath: moduleFile.path) else {
            throw Failure("\(entry): the patched archive has no MODULE.bazel")
        }
        guard try Data(contentsOf: moduleFile) == entry.moduleFile() else {
            throw Failure("\(entry): the patched archive's MODULE.bazel differs from the entry's")
        }

        let tar = try Tar.archive(tree, prefix: entry.stem)
        let tarFile = scratch.appending(path: "\(entry.stem).tar")
        try tar.write(to: tarFile)
        try fileManager.createDirectory(at: output, withIntermediateDirectories: true)
        let file = output.appending(path: entry.fileName)
        try Command.run(["gzip", "-n", "-9", "-c", tarFile.path], writingTo: file)
        return BuiltArchive(entry: entry, tar: tar, file: file, integrity: Integrity.sha256(try Data(contentsOf: file)))
    }

    /// The tar inside a .tar.gz (an archive published before, to compare with one made again: the tar, not the
    /// compressed bytes, so another gzip can't make a difference).
    public func tar(of file: URL) throws -> Data {
        try Command.run(["gzip", "-dc", file.path]).data
    }

    func download(_ address: String) async throws -> Data {
        guard let url = URL(string: address) else { throw Failure("\(address) isn't a URL") }
        var lastError: Error = Failure("\(address): not tried")
        for attempt in 1...3 {
            do {
                let (data, response) = try await URLSession.shared.data(from: url)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                    throw Failure("\(address): HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
                }
                return data
            } catch {
                lastError = error
                if attempt < 3 { try await Task.sleep(for: .seconds(5 * attempt)) }
            }
        }
        throw lastError
    }
}

/// The text a consumer needs, for an archive at `url`.
public enum Snippet {
    public static func archiveOverride(_ entry: Entry, url: String, integrity: String) -> String {
        """
        bazel_dep(name = "\(entry.module)", version = "\(entry.version)")
        archive_override(
            module_name = "\(entry.module)",
            urls = ["\(url)"],
            integrity = "\(integrity)",
            strip_prefix = "\(entry.stem)",
        )
        """
    }

    /// A release's notes: what the archive is, its integrity and the override.
    public static func notes(_ archive: BuiltArchive, url: String, registry: String) -> String {
        let entry = archive.entry
        let patches = entry.patches.map { "- `\($0.name)` (`\($0.integrity)`)" }.joined(separator: "\n")
        return """
        \(entry.module) \(entry.version) from this registry (`modules/\(entry.module)/\(entry.version)`), as one \
        archive: \(entry.url) with the entry's patches applied in order, packed again under `\(entry.stem)/`.

        Integrity: `\(archive.integrity)`

        The patches:

        \(patches)

        In a root module's MODULE.bazel, instead of listing the registry (\(registry)):

        ```starlark
        \(archiveOverride(entry, url: url, integrity: archive.integrity))
        ```

        Made by tools/patched_archives (`patched-archives build \(entry)`), which gives the same tar every time: \
        unpacked with `gzip -dc`, this asset's tar is the one it makes.
        """
    }
}
