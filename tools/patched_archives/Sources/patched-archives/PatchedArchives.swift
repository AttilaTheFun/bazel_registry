import ArgumentParser
import Foundation
import PatchedArchiveKit

@main
struct PatchedArchives: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "patched-archives",
        abstract: "Each patched version in the registry as one archive, for archive_override.",
        discussion: """
            A patched version (4.4.0.isomer.1: upstream's source and the entry's patches) is made into \
            <module>-<version>.tar.gz, the patches applied and everything under <module>-<version>/, the same bytes \
            every time. `publish` makes each one a release of the registry's repository, tagged <module>-<version>.
            """,
        subcommands: [List.self, Build.self, Publish.self])
}

struct RegistryOptions: ParsableArguments {
    @Option(help: "The registry's checkout.")
    var registry: String = "."

    @Option(help: "The GitHub repository the archives are released in.")
    var repository: String = "AttilaTheFun/bazel_registry"

    var checkout: Registry { Registry(root: URL(filePath: registry).standardizedFileURL) }

    func url(of entry: Entry) -> String {
        "https://github.com/\(repository)/releases/download/\(entry.stem)/\(entry.fileName)"
    }

    var registryURL: String { "https://raw.githubusercontent.com/\(repository)/main" }

    @Flag(help: "With no versions named: every patched version, not only each module's newest.")
    var all = false

    /// The patched entries named (`module@version`), or each module's newest (every one with --all).
    func entries(_ names: [String]) throws -> [Entry] {
        if names.isEmpty { return try all ? checkout.patchedEntries() : checkout.newestPatchedEntries() }
        return try names.map { name in
            let parts = name.split(separator: "@", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { throw ValidationError("\(name): give module@version") }
            let entry = try checkout.entry(module: parts[0], version: parts[1])
            guard entry.isPatched else { throw ValidationError("\(name) isn't a patched version") }
            return entry
        }
    }
}

extension PatchedArchives {
    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "The registry's patched versions.")

        @OptionGroup var options: RegistryOptions

        func run() throws {
            for entry in try options.checkout.patchedEntries() {
                print("\(entry)\t\(options.url(of: entry))")
            }
        }
    }

    struct Build: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Make archives: <module>-<version>.tar.gz and its release notes (.md) in the output folder.")

        @OptionGroup var options: RegistryOptions

        @Option(help: "Where the archives go.")
        var output: String = "archives"

        @Argument(help: "module@version, each; each module's newest patched version when none.")
        var versions: [String] = []

        func run() async throws {
            let folder = URL(filePath: output).standardizedFileURL
            var problems: [String] = []
            for entry in try options.entries(versions) {
                do {
                    let archive = try await ArchiveBuilder().build(entry, into: folder)
                    let url = options.url(of: entry)
                    let notes = Snippet.notes(archive, url: url, registry: options.registryURL)
                    try Data(notes.utf8).write(to: folder.appending(path: "\(entry.stem).md"))
                    print("\(archive.file.path)\n\(archive.integrity)\n")
                    print(Snippet.archiveOverride(entry, url: url, integrity: archive.integrity) + "\n")
                } catch {
                    problems.append("\(error)")
                }
            }
            for problem in problems { print(problem) }
            if !problems.isEmpty { throw ExitCode.failure }
        }
    }

    struct Publish: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Release each patched version's archive that has none yet; check the ones that have.",
            discussion: """
                With `gh`, authenticated for the repository (GH_TOKEN). A version with a release has its asset \
                downloaded and unpacked, and its tar compared with the one made again: a difference is an error. \
                A version without one is made and released, tagged <module>-<version> at --target, not marked as \
                the repository's latest release.
                """)

        @OptionGroup var options: RegistryOptions

        @Option(help: "The commit a new release's tag names (default: $GITHUB_SHA).")
        var target: String?

        @Flag(help: "Say what would be released; release nothing.")
        var dryRun = false

        @Flag(help: "Make each new release a draft, published by hand. Its archive's URL answers once it is.")
        var draft = false

        @Argument(help: "module@version, each; each module's newest patched version when none.")
        var versions: [String] = []

        func run() async throws {
            let fileManager = FileManager.default
            let scratch = fileManager.temporaryDirectory.appending(path: "patched-archives-\(UUID().uuidString)")
            try fileManager.createDirectory(at: scratch, withIntermediateDirectories: true)
            defer { try? fileManager.removeItem(at: scratch) }
            let commit = target ?? ProcessInfo.processInfo.environment["GITHUB_SHA"]
            var problems: [String] = []
            for entry in try options.entries(versions) {
                do {
                    try await publish(entry, in: scratch.appending(path: entry.stem), commit: commit)
                } catch {
                    problems.append("\(error)")
                }
            }
            for problem in problems { print(problem) }
            if !problems.isEmpty { throw ExitCode.failure }
        }

        /// Releases the entry's archive, or checks the one released.
        func publish(_ entry: Entry, in folder: URL, commit: String?) async throws {
            let view = try Command.run(
                ["gh", "release", "view", entry.stem, "--repo", options.repository,
                 "--json", "assets", "--jq", ".assets[].name"],
                check: false)
            if view.status == 0 {
                guard view.output.split(separator: "\n").contains(Substring(entry.fileName)) else {
                    throw Failure("\(entry): its release has no \(entry.fileName)")
                }
                try Command.run(
                    ["gh", "release", "download", entry.stem, "--repo", options.repository,
                     "--pattern", entry.fileName, "--dir", folder.appending(path: "published").path])
                let builder = ArchiveBuilder()
                let made = try await builder.build(entry, into: folder)
                let published = try builder.tar(of: folder.appending(path: "published").appending(path: entry.fileName))
                guard published == made.tar else {
                    throw Failure("\(entry): the released archive differs from the one made again")
                }
                print("\(entry): released, and the same as made again")
                return
            }
            guard view.output.contains("release not found") else {
                throw Failure("gh release view \(entry.stem): \(view.output)")
            }
            let archive = try await ArchiveBuilder().build(entry, into: folder)
            let notes = folder.appending(path: "\(entry.stem).md")
            try Data(Snippet.notes(archive, url: options.url(of: entry), registry: options.registryURL).utf8)
                .write(to: notes)
            if dryRun {
                print("\(entry): would release \(entry.fileName), \(archive.integrity)")
                return
            }
            guard let commit else { throw ValidationError("give --target (no GITHUB_SHA)") }
            try Command.run(
                ["gh", "release", "create", entry.stem, archive.file.path, "--repo", options.repository,
                 "--target", commit, "--title", "\(entry.module) \(entry.version)", "--notes-file", notes.path,
                 "--latest=false"] + (draft ? ["--draft"] : []))
            print("\(entry): \(draft ? "drafted" : "released") \(entry.fileName), \(archive.integrity)")
        }
    }
}
