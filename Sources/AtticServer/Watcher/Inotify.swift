import Foundation
#if canImport(Glibc)
    import CAtticSystem
    import Glibc
#elseif canImport(Musl)
    import CAtticSystem
    import Musl
#endif

/// What the watcher learns from the kernel: folders whose contents changed, or that the
/// queue overflowed and everything must be rescanned.
enum WatchEvent: Sendable {
    case changed(folder: String)
    case overflow
}

#if os(Linux)
    /// A small wrapper over Linux inotify. It works inside the container because Samba and
    /// Docker share the NAS's kernel. Each watched folder costs kernel memory; raise
    /// `fs.inotify.max_user_watches` on the host for large trees.
    final class Inotify: @unchecked Sendable {
        private let fd: Int32
        private var paths: [Int32: String] = [:]
        private let lock = NSLock()
        private let mask: UInt32 = UInt32(IN_CREATE | IN_DELETE | IN_MODIFY | IN_CLOSE_WRITE | IN_MOVED_FROM | IN_MOVED_TO
            | IN_ATTRIB | IN_DELETE_SELF | IN_MOVE_SELF)
        private(set) var watchLimitReached = false

        init() throws {
            self.fd = inotify_init1(Int32(IN_CLOEXEC))
            guard self.fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }

        deinit {
            close(self.fd)
        }

        /// Watches a folder and every folder below it.
        func watchTree(_ root: String) {
            var stack = [root]
            while let path = stack.popLast() {
                self.watch(path)
                guard let entries = try? FileManager.default.contentsOfDirectory(atPath: path) else { continue }
                for name in entries where name != ".attic" {
                    let child = path + "/" + name
                    if DiskIO.stat(child)?.isDirectory == true {
                        stack.append(child)
                    }
                }
            }
        }

        private func watch(_ path: String) {
            let wd = inotify_add_watch(self.fd, path, self.mask)
            if wd < 0 {
                if errno == ENOSPC { self.watchLimitReached = true }
                return
            }
            self.lock.lock()
            self.paths[wd] = path
            self.lock.unlock()
        }

        /// Blocks reading events; call from a dedicated thread.
        func read(_ handler: (WatchEvent) -> Void) {
            let size = 64 * 1024
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<inotify_event>.alignment)
            defer { buffer.deallocate() }
            while true {
                let count = systemRead(self.fd, buffer, size)
                if count < 0 {
                    if errno == EINTR { continue }
                    return
                }
                var offset = 0
                while offset < count {
                    let event = buffer.load(fromByteOffset: offset, as: inotify_event.self)
                    let nameLength = Int(event.len)
                    var name = ""
                    if nameLength > 0 {
                        let namePointer = buffer.advanced(by: offset + MemoryLayout<inotify_event>.size)
                            .assumingMemoryBound(to: CChar.self)
                        name = String(cString: namePointer)
                    }
                    offset += MemoryLayout<inotify_event>.size + nameLength
                    if event.mask & UInt32(IN_Q_OVERFLOW) != 0 {
                        handler(.overflow)
                        continue
                    }
                    self.lock.lock()
                    let folder = self.paths[event.wd]
                    if event.mask & UInt32(IN_IGNORED) != 0 {
                        self.paths[event.wd] = nil
                    }
                    self.lock.unlock()
                    guard let folder else { continue }
                    handler(.changed(folder: folder))
                    // A folder created or moved in: watch it and everything inside.
                    let isDirectory = event.mask & UInt32(IN_ISDIR) != 0
                    if isDirectory, event.mask & UInt32(IN_CREATE | IN_MOVED_TO) != 0, !name.isEmpty {
                        let child = folder + "/" + name
                        self.watchTree(child)
                        handler(.changed(folder: child))
                    }
                }
            }
        }
    }
#endif

#if os(Linux)
    /// `read(2)`, named apart from `Inotify.read`; Glibc on the Swift SDK, Musl on the static one.
    private func systemRead(_ fd: Int32, _ buffer: UnsafeMutableRawPointer, _ size: Int) -> Int {
        #if canImport(Glibc)
            Glibc.read(fd, buffer, size)
        #else
            Musl.read(fd, buffer, size)
        #endif
    }
#endif
