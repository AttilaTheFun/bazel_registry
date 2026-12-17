import Foundation

/// Another program, found on PATH, run to its end.
public enum Command {
    public struct Result: Sendable {
        public let status: Int32
        /// Standard output (or nothing, when it went to a file).
        public let data: Data
        /// Standard output and error, as text, trimmed.
        public let output: String
    }

    private final class Collected: @unchecked Sendable {
        var data = Data()
    }

    /// Runs `arguments`; when `check`, a non-zero exit throws, saying what it printed.
    @discardableResult
    public static func run(_ arguments: [String], in directory: URL? = nil, writingTo file: URL? = nil,
                           check: Bool = true) throws -> Result {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/env")
        process.arguments = arguments
        if let directory { process.currentDirectoryURL = directory }
        let output = Pipe()
        let errors = Pipe()
        var handle: FileHandle?
        if let file {
            _ = FileManager.default.createFile(atPath: file.path, contents: nil)
            handle = try FileHandle(forWritingTo: file)
            process.standardOutput = handle
        } else {
            process.standardOutput = output
        }
        process.standardError = errors
        try process.run()
        // Standard error is read beside standard output, so neither pipe fills and stops it.
        let errorData = Collected()
        let reading = DispatchGroup()
        reading.enter()
        DispatchQueue.global().async {
            errorData.data = errors.fileHandleForReading.readDataToEndOfFile()
            reading.leave()
        }
        let data = file == nil ? output.fileHandleForReading.readDataToEndOfFile() : Data()
        process.waitUntilExit()
        reading.wait()
        try handle?.close()
        let text = (String(decoding: data, as: UTF8.self) + String(decoding: errorData.data, as: UTF8.self))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let result = Result(status: process.terminationStatus, data: data, output: text)
        if check && result.status != 0 {
            throw Failure("\(arguments.joined(separator: " ")) exited \(result.status): \(text)")
        }
        return result
    }
}
