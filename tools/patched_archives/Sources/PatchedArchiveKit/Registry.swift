import Foundation

/// What went wrong, said plainly.
public struct Failure: Error, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

/// One of an entry's patches, in the order source.json lists them (the order they apply in).
public struct Patch: Sendable {
    public let name: String
    public let integrity: String
}

/// A version of a module in the registry: modules/<module>/<version>, its source.json and MODULE.bazel.
public struct Entry: Sendable, CustomStringConvertible {
    public let module: String
    public let version: String
    public let directory: URL
    public let url: String
    public let integrity: String
    public let stripPrefix: String
    public let patchStrip: Int
    public let patches: [Patch]

    public var description: String { "\(module)@\(version)" }

    /// The archive's name without its extension, the folder everything in it sits in, and its release's tag.
    public var stem: String { "\(module)-\(version)" }

    /// The archive's file name.
    public var fileName: String { "\(stem).tar.gz" }

    /// A patched version: upstream's version and a suffix of the registry's own (`4.4.0.isomer.1`,
    /// `2.10.1.applecross.1`), as the BCR's are `.bcr.N`. A stamped release (`0.70.1`) is not one.
    public var isPatched: Bool { Entry.isPatchedVersion(version) }

    public static func isPatchedVersion(_ version: String) -> Bool {
        version.wholeMatch(of: /[0-9]+(\.[0-9]+)*\.[a-z]+\.[0-9]+/) != nil
    }

    /// The entry's MODULE.bazel, which the patched archive's must equal.
    public func moduleFile() throws -> Data {
        try Data(contentsOf: directory.appending(path: "MODULE.bazel"))
    }

    public func patchFile(_ patch: Patch) -> URL {
        directory.appending(path: "patches").appending(path: patch.name)
    }
}

/// A checkout of the registry.
public struct Registry: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    private struct Source: Decodable {
        let url: String
        let integrity: String
        let strip_prefix: String?
        let patch_strip: Int?
        let patches: [String: String]?
    }

    /// Every version of every module, sorted by module, then version.
    public func entries() throws -> [Entry] {
        let modules = root.appending(path: "modules")
        guard FileManager.default.fileExists(atPath: modules.path) else {
            throw Failure("\(root.path) isn't a checkout of the registry (it has no modules/): give --registry")
        }
        var found: [Entry] = []
        for module in try directories(in: modules) {
            for version in try directories(in: modules.appending(path: module)) {
                found.append(try entry(module: module, version: version))
            }
        }
        return found
    }

    /// Every patched version (`Entry.isPatched`).
    public func patchedEntries() throws -> [Entry] {
        try entries().filter(\.isPatched)
    }

    /// Each module's newest patched version: the one a build of today takes. Older ones stay in the registry for
    /// the builds that pinned them, and are made into archives only when named.
    public func newestPatchedEntries() throws -> [Entry] {
        Registry.newest(try patchedEntries())
    }

    /// The newest of each module's entries, in module order.
    public static func newest(_ entries: [Entry]) -> [Entry] {
        var newest: [String: Entry] = [:]
        for entry in entries {
            if let kept = newest[entry.module], !versionPrecedes(kept.version, entry.version) { continue }
            newest[entry.module] = entry
        }
        return newest.keys.sorted().map { newest[$0]! }
    }

    /// Whether version `a` comes before `b`: dot-separated parts compared in turn, as numbers where both are
    /// (`4.10.0` after `4.9.0`, `.isomer.10` after `.isomer.9`), else as text; a version that is a prefix of the
    /// other comes first.
    public static func versionPrecedes(_ a: String, _ b: String) -> Bool {
        let left = a.split(separator: "."), right = b.split(separator: ".")
        for (x, y) in zip(left, right) where x != y {
            if let m = Int(x), let n = Int(y) { return m < n }
            return x < y
        }
        return left.count < right.count
    }

    public func entry(module: String, version: String) throws -> Entry {
        let directory = root.appending(path: "modules").appending(path: module).appending(path: version)
        let sourceFile = directory.appending(path: "source.json")
        guard FileManager.default.fileExists(atPath: sourceFile.path) else {
            throw Failure("\(module)@\(version): the registry has no \(sourceFile.path)")
        }
        let text = try String(contentsOf: sourceFile, encoding: .utf8)
        let source = try JSONDecoder().decode(Source.self, from: Data(text.utf8))
        // A JSON object's order is lost by a decoder, and patches apply in source.json's order: read it from the
        // text, and check it names the same patches as the decoded object.
        var patches: [Patch] = []
        if let block = text.firstMatch(of: /"patches"\s*:\s*\{([^}]*)\}/) {
            for pair in block.1.matches(of: /"([^"]+)"\s*:\s*"([^"]+)"/) {
                patches.append(Patch(name: String(pair.1), integrity: String(pair.2)))
            }
        }
        let decoded = source.patches ?? [:]
        guard patches.count == decoded.count,
              patches.allSatisfy({ decoded[$0.name] == $0.integrity })
        else {
            throw Failure("\(module)@\(version): source.json's patches couldn't be read in order")
        }
        return Entry(
            module: module, version: version, directory: directory,
            url: source.url, integrity: source.integrity,
            stripPrefix: source.strip_prefix ?? "", patchStrip: source.patch_strip ?? 0,
            patches: patches)
    }

    private func directories(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { name in
            var isDirectory: ObjCBool = false
            return !name.hasPrefix(".")
                && FileManager.default.fileExists(atPath: folder.appending(path: name).path, isDirectory: &isDirectory)
                && isDirectory.boolValue
        }.sorted()
    }
}
