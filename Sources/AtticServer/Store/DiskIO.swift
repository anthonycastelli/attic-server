import Foundation
#if canImport(Glibc)
    import CAtticSystem
    import Glibc
#elseif canImport(Musl)
    import CAtticSystem
    import Musl
#elseif canImport(Darwin)
    import Darwin
#endif

/// Thin wrappers over the system calls the store needs: extended attributes, `lstat`
/// and `statvfs`. Works on Linux (the container) and macOS (development and tests).
enum DiskIO {
    /// The extended attribute that carries each item's UUID, so the ID survives renames
    /// made in Finder over SMB.
    static let idAttribute = "user.attic.id"

    struct Stat: Equatable {
        var inode: Int64
        var size: Int64
        var mtime: Double
        var isDirectory: Bool
        var isSymlink: Bool
        var isRegular: Bool
    }

    static func stat(_ path: String) -> Stat? {
        var info = Foundation.stat()
        guard lstat(path, &info) == 0 else { return nil }
        let mode = info.st_mode & S_IFMT
        #if canImport(Darwin)
            let mtime = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
        #else
            let mtime = Double(info.st_mtim.tv_sec) + Double(info.st_mtim.tv_nsec) / 1e9
        #endif
        return Stat(
            inode: Int64(bitPattern: UInt64(info.st_ino)),
            size: Int64(info.st_size),
            mtime: mtime,
            isDirectory: mode == S_IFDIR,
            isSymlink: mode == S_IFLNK,
            isRegular: mode == S_IFREG,
        )
    }

    static func readID(_ path: String) -> UUID? {
        var buffer = [UInt8](repeating: 0, count: 64)
        #if canImport(Darwin)
            let count = getxattr(path, self.idAttribute, &buffer, buffer.count, 0, XATTR_NOFOLLOW)
        #else
            let count = lgetxattr(path, self.idAttribute, &buffer, buffer.count)
        #endif
        guard count > 0 else { return nil }
        return UUID(uuidString: String(decoding: buffer[0..<count], as: UTF8.self))
    }

    @discardableResult
    static func writeID(_ id: UUID, to path: String) -> Bool {
        let value = Array(id.uuidString.utf8)
        #if canImport(Darwin)
            return setxattr(path, self.idAttribute, value, value.count, 0, XATTR_NOFOLLOW) == 0
        #else
            return lsetxattr(path, self.idAttribute, value, value.count, 0) == 0
        #endif
    }

    /// Takes the ID tag off, as a copy tool that drops extended attributes would.
    @discardableResult
    static func removeID(at path: String) -> Bool {
        #if canImport(Darwin)
            return removexattr(path, self.idAttribute, XATTR_NOFOLLOW) == 0
        #else
            return lremovexattr(path, self.idAttribute) == 0
        #endif
    }

    /// Whether the file system at `directory` keeps extended attributes.
    static func supportsExtendedAttributes(at directory: String) -> Bool {
        let probe = directory + "/.attic-xattr-probe-\(UUID().uuidString)"
        guard FileManager.default.createFile(atPath: probe, contents: Data()) else { return false }
        defer { try? FileManager.default.removeItem(atPath: probe) }
        let id = UUID()
        return self.writeID(id, to: probe) && self.readID(probe) == id
    }

    struct Volume {
        var totalBytes: Int64
        var freeBytes: Int64
    }

    static func volume(_ path: String) -> Volume? {
        var info = statvfs()
        guard statvfs(path, &info) == 0 else { return nil }
        let block = Int64(info.f_frsize)
        return Volume(totalBytes: Int64(info.f_blocks) * block, freeBytes: Int64(info.f_bavail) * block)
    }

    /// `rename(2)`: atomic within a volume, which is why uploads, versions and trash all
    /// live on the data volume.
    static func rename(_ from: String, _ to: String) throws {
        guard Foundation.rename(from, to) == 0 else {
            throw CocoaError(.fileWriteUnknown, userInfo: [
                NSFilePathErrorKey: to,
                NSUnderlyingErrorKey: POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO),
            ])
        }
    }

    /// Whether `path` is certainly gone, rather than unreadable for now: a disk that failed
    /// or a folder without permission also can't be listed, but its files are still there.
    static func isGone(_ path: String) -> Bool {
        var info = Foundation.stat()
        if lstat(path, &info) == 0 { return false }
        return errno == ENOENT || errno == ENOTDIR
    }

    /// Moves something to a name that should be free. `rename(2)` replaces whatever is there
    /// without a word, such as a file copied in over SMB that isn't in the index yet.
    static func moveToFreeName(_ from: String, _ to: String) throws {
        // The same file under both names: a change of case on a disk that ignores case.
        if let there = self.stat(to), there.inode != self.stat(from)?.inode {
            throw AtticError(.nameTaken, "An item named “\((to as NSString).lastPathComponent)” already exists there.")
        }
        try self.rename(from, to)
    }

    static func exists(_ path: String) -> Bool {
        self.stat(path) != nil
    }

    /// Whether something is mounted at `path`, as a Docker volume or bind mount is. Only
    /// Linux can tell; elsewhere nothing is.
    static func isMountPoint(_ path: String) -> Bool {
        #if os(Linux)
            guard let table = try? String(contentsOfFile: "/proc/self/mountinfo", encoding: .utf8) else { return false }
            return self.mountPoints(inMountInfo: table).contains(path)
        #else
            return false
        #endif
    }

    /// The mount points listed in `/proc/self/mountinfo`: the fifth field of each line,
    /// with the kernel's octal escapes (`\040` for a space) undone.
    static func mountPoints(inMountInfo table: String) -> Set<String> {
        var points = Set<String>()
        for line in table.split(separator: "\n") {
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            guard fields.count > 4 else { continue }
            points.insert(self.unescapeMountField(String(fields[4])))
        }
        return points
    }

    private static func unescapeMountField(_ field: String) -> String {
        guard field.contains("\\") else { return field }
        var bytes: [UInt8] = []
        var utf8 = Array(field.utf8)[...]
        while let byte = utf8.popFirst() {
            if byte == UInt8(ascii: "\\"), utf8.count >= 3,
               let value = UInt8(String(decoding: utf8.prefix(3), as: UTF8.self), radix: 8) {
                bytes.append(value)
                utf8 = utf8.dropFirst(3)
            } else {
                bytes.append(byte)
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
