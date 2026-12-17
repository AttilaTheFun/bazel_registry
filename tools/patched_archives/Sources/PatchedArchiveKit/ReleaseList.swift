import Foundation

/// The patched versions released as archives: released.txt, one `module@version` a line (`#` starts a comment).
/// `publish` releases these and nothing else.
public struct ReleaseList: Sendable, Equatable {
    /// Each `module@version`, in the file's order.
    public let names: [String]

    /// Where the list is in a checkout of the registry.
    public static let path = "tools/patched_archives/released.txt"

    public init(text: String) throws {
        var names: [String] = []
        for (number, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let name = line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map {
                $0.trimmingCharacters(in: .whitespaces)
            } ?? ""
            if name.isEmpty { continue }
            guard name.wholeMatch(of: /[A-Za-z0-9_.-]+@[A-Za-z0-9_.-]+/) != nil else {
                throw Failure("\(ReleaseList.path):\(number + 1): \"\(name)\" isn't module@version")
            }
            guard !names.contains(name) else {
                throw Failure("\(ReleaseList.path):\(number + 1): \(name) is listed twice")
            }
            names.append(name)
        }
        self.names = names
    }

    public init(contentsOf file: URL) throws {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else {
            throw Failure("\(file.path): no list of the versions to release")
        }
        try self.init(text: text)
    }

    /// The list in a checkout of the registry.
    public init(in registry: Registry) throws {
        try self.init(contentsOf: registry.root.appending(path: ReleaseList.path))
    }

    /// The entries to release: every listed one, or those named, each of which must be listed. Every one is a
    /// patched version in the registry; anything else is an error, so nothing unlisted is ever released.
    public func entries(in registry: Registry, named: [String] = []) throws -> [Entry] {
        for name in named where !names.contains(name) {
            throw Failure("\(name) isn't in \(ReleaseList.path): only the versions listed there are released")
        }
        return try (named.isEmpty ? names : named).map { try registry.patchedEntry(name) }
    }
}

extension Registry {
    /// A patched version, named `module@version`.
    public func patchedEntry(_ name: String) throws -> Entry {
        let parts = name.split(separator: "@", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { throw Failure("\(name): give module@version") }
        let entry = try entry(module: parts[0], version: parts[1])
        guard entry.isPatched else { throw Failure("\(name) isn't a patched version") }
        return entry
    }
}
