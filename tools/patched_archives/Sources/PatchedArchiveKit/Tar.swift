import Foundation

/// A tar archive that depends only on a tree's paths, contents and executable bits: entries sorted by path,
/// every time the same (`mtime`), owner 0 and no owner names, modes 0755 (directories, executables) or 0644.
/// The same tree always gives the same bytes, wherever and whenever it is made. POSIX ustar, with a PAX
/// header for a path or link target too long for one.
public enum Tar {
    /// Every entry's modification time: 0, as reproducible builds' SOURCE_DATE_EPOCH=0.
    public static let mtime = 0

    /// The tree at `tree`, each path under `prefix/`.
    public static func archive(_ tree: URL, prefix: String) throws -> Data {
        var archive = Data()
        let fileManager = FileManager.default
        archive.append(header(path: prefix + "/", type: .directory, mode: 0o755, size: 0))
        for relative in try paths(in: tree) {
            let path = prefix + "/" + relative
            let full = tree.appending(path: relative).path
            let attributes = try fileManager.attributesOfItem(atPath: full)
            switch attributes[.type] as? FileAttributeType {
            case .typeDirectory:
                archive.append(header(path: path + "/", type: .directory, mode: 0o755, size: 0))
            case .typeSymbolicLink:
                let target = try fileManager.destinationOfSymbolicLink(atPath: full)
                archive.append(header(path: path, type: .symlink, mode: 0o777, size: 0, link: target))
            case .typeRegular:
                let contents = try Data(contentsOf: URL(filePath: full))
                let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0o644
                let mode = permissions & 0o111 != 0 ? 0o755 : 0o644
                archive.append(header(path: path, type: .file, mode: mode, size: contents.count))
                archive.append(contents)
                archive.append(Data(count: padding(contents.count)))
            default:
                throw Failure("\(full): neither a file, a folder nor a symbolic link")
            }
        }
        archive.append(Data(count: 1024))
        return archive
    }

    /// Every path under `tree`, relative to it, sorted bytewise (a folder before what it holds).
    static func paths(in tree: URL) throws -> [String] {
        var found: [String] = []
        func walk(_ relative: String) throws {
            let folder = relative.isEmpty ? tree : tree.appending(path: relative)
            for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
                let path = relative.isEmpty ? name : relative + "/" + name
                found.append(path)
                let attributes = try FileManager.default.attributesOfItem(atPath: tree.appending(path: path).path)
                if attributes[.type] as? FileAttributeType == .typeDirectory {
                    try walk(path)
                }
            }
        }
        try walk("")
        return found.sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }
    }

    enum EntryType: UInt8 {
        case file = 0x30  // "0"
        case symlink = 0x32  // "2"
        case directory = 0x35  // "5"
        case pax = 0x78  // "x"
    }

    static func padding(_ size: Int) -> Int { (512 - size % 512) % 512 }

    /// One entry's header block, preceded by a PAX header when its path or link doesn't fit ustar's fields.
    static func header(path: String, type: EntryType, mode: Int, size: Int, link: String = "") -> Data {
        var records: [(String, String)] = []
        let split = ustarSplit(path)
        if split == nil { records.append(("path", path)) }
        if link.utf8.count > 100 { records.append(("linkpath", link)) }
        var data = Data()
        if !records.isEmpty {
            let body = Data(records.map { paxRecord($0.0, $0.1) }.joined().utf8)
            data.append(block(name: Array("././@PaxHeader".utf8), prefix: [], type: .pax, mode: 0o644,
                              size: body.count, link: []))
            data.append(body)
            data.append(Data(count: padding(body.count)))
        }
        let (prefix, name) = split ?? ([], Array(path.utf8.prefix(100)))
        data.append(block(name: name, prefix: prefix, type: type, mode: mode, size: size,
                          link: Array(link.utf8.prefix(100))))
        return data
    }

    /// The path as ustar's prefix (up to 155 bytes) and name (up to 100), split at a slash, or nil.
    static func ustarSplit(_ path: String) -> (prefix: [UInt8], name: [UInt8])? {
        let bytes = Array(path.utf8)
        if bytes.count <= 100 { return ([], bytes) }
        // The last slash that leaves a name of 100 bytes or fewer, and a prefix of 155 or fewer. A folder's
        // trailing slash stays in the name.
        for index in bytes.indices.reversed() where bytes[index] == UInt8(ascii: "/") && index < bytes.count - 1 {
            let prefix = Array(bytes[..<index])
            let name = Array(bytes[(index + 1)...])
            if name.count > 100 { break }
            if prefix.count <= 155 && !name.isEmpty { return (prefix, name) }
        }
        return nil
    }

    /// A PAX record: "<length> <key>=<value>\n", the length counting itself.
    static func paxRecord(_ key: String, _ value: String) -> String {
        let rest = " \(key)=\(value)\n".utf8.count
        var length = rest + 1
        while String(length).utf8.count + rest != length { length += 1 }
        return "\(length) \(key)=\(value)\n"
    }

    static func block(name: [UInt8], prefix: [UInt8], type: EntryType, mode: Int, size: Int, link: [UInt8]) -> Data {
        var block = [UInt8](repeating: 0, count: 512)
        func put(_ bytes: [UInt8], at offset: Int) {
            for (index, byte) in bytes.enumerated() { block[offset + index] = byte }
        }
        func octal(_ value: Int, width: Int) -> [UInt8] {
            let digits = String(value, radix: 8)
            return Array((String(repeating: "0", count: width - 1 - digits.count) + digits).utf8) + [0]
        }
        put(name, at: 0)
        put(octal(mode, width: 8), at: 100)
        put(octal(0, width: 8), at: 108)  // uid
        put(octal(0, width: 8), at: 116)  // gid
        put(octal(size, width: 12), at: 124)
        put(octal(mtime, width: 12), at: 136)
        put(Array(repeating: UInt8(ascii: " "), count: 8), at: 148)  // the checksum's field, while it's summed
        block[156] = type.rawValue
        put(link, at: 157)
        put(Array("ustar".utf8) + [0], at: 257)
        put(Array("00".utf8), at: 263)
        put(octal(0, width: 8), at: 329)  // devmajor
        put(octal(0, width: 8), at: 337)  // devminor
        put(prefix, at: 345)
        let sum = block.reduce(0) { $0 + Int($1) }
        let digits = String(sum, radix: 8)
        put(Array((String(repeating: "0", count: 6 - digits.count) + digits).utf8) + [0, UInt8(ascii: " ")], at: 148)
        return Data(block)
    }
}
