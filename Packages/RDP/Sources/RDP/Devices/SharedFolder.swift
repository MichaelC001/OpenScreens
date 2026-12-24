import Dispatch
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// One shared folder, as the drive the server sees: it opens, reads, writes,
/// lists and watches what is in the folder, one request at a time.
///
/// The requests are answered on queues of the folder's own, as a disk may
/// take its time, and a file that has to be fetched from a cloud first
/// longer still.
final class SharedFolder: @unchecked Sendable {

    /// What the drive is called.
    let name: String
    let isReadOnly: Bool
    private let tree: FolderTree

    /// Everything below is only touched on this queue.
    private let queue = DispatchQueue(label: "openscreens.rdp.folder")
    /// Contents are read and written here, several at once, so that one file
    /// that is slow to come does not hold up the rest.
    private let contents = DispatchQueue(label: "openscreens.rdp.folder.contents", attributes: .concurrent)

    private var files: [UInt32: OpenFile] = [:]
    private var lastID: UInt32 = 0
    private var watches: [Watch] = []
    private var watchTimer: (any DispatchSourceTimer)?
    private var locks: [Lock] = []
    private var waitingLocks: [WaitingLock] = []
    private var isClosed = false

    /// How many files a server may hold open at once, and how many of those
    /// to read or write in. A program here has room for only so many.
    static let mostOpenFiles = 4096
    static let mostOpenContents = 128
    /// The most that is read at once. A server that asks for more asks again
    /// for the rest.
    static let largestRead = 1 << 20

    private struct OpenFile {
        /// Where it is in the folder, by the names here.
        var path: [String]
        var isDirectory: Bool
        var identity: FolderTree.Identity
        /// What its contents are read and written by, where that was asked for.
        var contents: Descriptor?
        var isToBeDeleted = false
        /// What a listing of it has yet to give, from the end.
        var listing: [String]?
        /// When it was last listed, or a watch last said that it changed.
        var lastSeen: Moment?
    }

    /// - Throws: ``FileStatus`` when the folder is gone or may not be read.
    init(path: String, name: String, isReadOnly: Bool) throws(FileStatus) {
        tree = try FolderTree(path: path)
        self.name = name
        self.isReadOnly = isReadOnly
    }

    /// Answers a request about the file with this id, however long it takes.
    func perform(_ request: DriveRequest, on id: UInt32) async -> DriveAnswer {
        do {
            switch request {
            case .read(let length, let offset):
                let descriptor = try await run(on: queue) { try self.contents(of: id) }
                return try await run(on: contents) { try Self.read(descriptor, length: length, offset: offset) }
            case .write(let data, let offset):
                let descriptor = try await run(on: queue) {
                    try self.mayChange()
                    return try self.contents(of: id)
                }
                return try await run(on: contents) { try Self.write(data, to: descriptor, offset: offset) }
            case .notifyChange:
                return await withCheckedContinuation { continuation in
                    queue.async { self.watch(id, continuation) }
                }
            case .lock(let lock):
                return await withCheckedContinuation { continuation in
                    queue.async { self.lock(lock, on: id, continuation) }
                }
            default:
                return try await run(on: queue) { try self.answer(request, on: id) }
            }
        } catch {
            return request.failure(error as? FileStatus ?? .unsuccessful)
        }
    }

    /// Lets go of everything that is open, and of whoever still waits.
    func close() {
        queue.async { [self] in
            isClosed = true
            files.removeAll()
            locks.removeAll()
            for lock in waitingLocks { lock.continuation.resume(returning: lock.request.failure(.cancelled)) }
            waitingLocks.removeAll()
            for watch in watches { watch.continuation.resume(returning: .length(0, .cancelled)) }
            watches.removeAll()
            endWatchingIfIdle()
        }
    }

    private func run<T: Sendable>(
        on queue: DispatchQueue, _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result(catching: work)) }
        }
    }

    private func answer(_ request: DriveRequest, on id: UInt32) throws -> DriveAnswer {
        guard !isClosed else { throw FileStatus.cancelled }
        switch request {
        case .create(let request): return try create(request)
        case .close: return try close(id)
        case .queryInformation(let kind): return try information(kind, of: id)
        case .setInformation(let kind, let data): return try setInformation(kind, data, of: id)
        case .queryDirectory(let kind, let pattern): return try list(kind, pattern, id)
        case .queryVolume(let kind): return try volume(kind)
        case .setVolume, .control: throw FileStatus.notSupported
        case .read, .write, .notifyChange, .lock, .unknown: throw FileStatus.unsuccessful
        }
    }

    private func file(_ id: UInt32) throws -> OpenFile {
        guard let file = files[id] else { throw FileStatus.unsuccessful }
        return file
    }

    private func mayChange() throws {
        if isReadOnly { throw FileStatus.writeProtected }
    }

    // MARK: Opening

    /// What a program wants a file for ([MS-SMB2] 2.2.13.1), as far as it
    /// matters here.
    private struct Access: OptionSet {
        let rawValue: UInt32
        static let read = Access(rawValue: 0x8000_0000 | 0x2000_0000 | 0x20 | 0x01)
        static let write = Access(rawValue: 0x4000_0000 | 0x1000_0000 | 0x04 | 0x02)
        /// To change more than its contents, or to delete it.
        static let change = Access(rawValue: write.rawValue | 0x000D_0000 | 0x0150)
        /// As much as can be had.
        static let most = Access(rawValue: 0x0200_0000)

        func contains(anyOf other: Access) -> Bool { !isDisjoint(with: other) }
    }

    private func create(_ request: DriveRequest.Create) throws -> DriveAnswer {
        guard files.count < Self.mostOpenFiles else { throw FileStatus.tooManyOpenFiles }
        let path = try DriveName.components(request.path)
        let access = Access(rawValue: request.access)
        let wantsDirectory = request.options & 0x01 != 0
        let wantsFile = request.options & 0x40 != 0
        let isDeletedOnClose = request.options & 0x1000 != 0
        if access.contains(anyOf: .change) || isDeletedOnClose { try mayChange() }

        let (parent, folders) = try tree.walk(path.dropLast())
        var file: OpenFile
        if let name = path.last {
            if let entry = try tree.find(name, in: parent) {
                guard request.disposition != .create else { throw FileStatus.nameCollision }
                guard entry.isShared else { throw FileStatus.accessDenied }
                if wantsDirectory, !entry.isDirectory { throw FileStatus.notADirectory }
                if wantsFile, entry.isDirectory { throw FileStatus.isADirectory }
                file = try open(entry, in: parent, at: folders + [entry.name], request, access)
            } else {
                guard request.disposition != .open, request.disposition != .overwrite else { throw FileStatus.noSuchFile }
                file = try make(name, in: parent, at: folders + [name], asDirectory: wantsDirectory, request)
            }
        } else {
            // The shared folder itself.
            guard request.disposition == .open || request.disposition == .openIf else { throw FileStatus.nameCollision }
            guard !wantsFile else { throw FileStatus.isADirectory }
            guard !isDeletedOnClose else { throw FileStatus.accessDenied }
            var info = stat()
            guard parent.use({ fstat($0, &info) }) == 0 else { throw FileStatus(errno: errno) }
            file = OpenFile(path: [], isDirectory: true, identity: .init(info))
        }
        if isDeletedOnClose { file.isToBeDeleted = true }

        repeat { lastID = lastID &+ 1 } while lastID == 0 || files[lastID] != nil
        files[lastID] = file
        var w = WireWriter(capacity: 5)
        w.u32le(lastID)
        switch request.disposition {
        case .openIf: w.u8(1)
        case .overwriteIf: w.u8(3)
        default: w.u8(0)
        }
        return DriveAnswer(body: w.data)
    }

    /// Opens what is there.
    private func open(
        _ entry: FolderTree.Entry, in parent: Descriptor, at path: [String],
        _ request: DriveRequest.Create, _ access: Access
    ) throws -> OpenFile {
        var file = OpenFile(path: path, isDirectory: entry.isDirectory, identity: entry.identity)
        let isEmptied = [.supersede, .overwrite, .overwriteIf].contains(request.disposition)
        if isEmptied { try mayChange() }
        guard !entry.isDirectory else {
            if isEmptied { throw FileStatus.isADirectory }
            return file
        }
        let writes = access.contains(anyOf: .write) || isEmptied
        let reads = access.contains(anyOf: .read)
        // Most files are opened to be asked about, which takes no more. Not
        // to open them leaves a file alone that is still in a cloud.
        guard reads || writes || access.contains(.most) else { return file }
        let contents = try contents(
            of: entry.name, in: parent, writes: writes, mayWrite: access.contains(.most) && !isReadOnly)
        var info = stat()
        guard contents.use({ fstat($0, &info) }) == 0 else { throw FileStatus(errno: errno) }
        // It may be another by now, and no file.
        guard info.st_mode & S_IFMT == S_IFREG else { throw FileStatus.accessDenied }
        file.identity = .init(info)
        if isEmptied, contents.use({ ftruncate($0, 0) }) != 0 { throw FileStatus(errno: errno) }
        file.contents = contents
        return file
    }

    private func contents(
        of name: String, in parent: Descriptor, writes: Bool, mayWrite: Bool
    ) throws -> Descriptor {
        guard files.values.count(where: { $0.contents != nil }) < Self.mostOpenContents else { throw FileStatus.tooManyOpenFiles }
        // Not to wait is for a pipe that has come in the file's place.
        let flags = O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
        if writes || mayWrite {
            let number = parent.use { openat($0, name, O_RDWR | flags) }
            if number >= 0 { return try Descriptor(opened: number) }
            // What may only be written is written.
            if writes { return try Descriptor(opened: parent.use { openat($0, name, O_WRONLY | flags) }) }
        }
        return try Descriptor(opened: parent.use { openat($0, name, O_RDONLY | flags) })
    }

    /// Makes what is not there.
    private func make(
        _ name: String, in parent: Descriptor, at path: [String], asDirectory: Bool, _ request: DriveRequest.Create
    ) throws -> OpenFile {
        try mayChange()
        var info = stat()
        if asDirectory {
            guard parent.use({ mkdirat($0, name, 0o777) }) == 0,
                parent.use({ fstatat($0, name, &info, AT_SYMLINK_NOFOLLOW) }) == 0
            else { throw FileStatus(errno: errno) }
            return OpenFile(path: path, isDirectory: true, identity: .init(info))
        }
        guard files.values.count(where: { $0.contents != nil }) < Self.mostOpenContents else { throw FileStatus.tooManyOpenFiles }
        let contents = try Descriptor(opened: parent.use {
            openat($0, name, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o666)
        })
        guard contents.use({ fstat($0, &info) }) == 0 else { throw FileStatus(errno: errno) }
        // Closed to writing from now on, though not for whoever made it.
        if request.attributes & FileInfo.readOnly != 0 { _ = contents.use { fchmod($0, info.st_mode & 0o7555) } }
        return OpenFile(path: path, isDirectory: false, identity: .init(info), contents: contents)
    }

    private func close(_ id: UInt32) throws -> DriveAnswer {
        let file = try file(id)
        files[id] = nil
        locks.removeAll { $0.owner == id }
        grantWaitingLocks()
        for watch in watches where watch.file == id { watch.continuation.resume(returning: .length(0, .notifyCleanup)) }
        watches.removeAll { $0.file == id }
        endWatchingIfIdle()
        if file.isToBeDeleted { try delete(file) }
        return .length(0)
    }

    // MARK: Contents

    private func contents(of id: UInt32) throws -> Descriptor {
        let file = try file(id)
        guard let contents = file.contents else {
            throw file.isDirectory ? FileStatus.invalidDeviceRequest : .accessDenied
        }
        return contents
    }

    private static func read(_ descriptor: Descriptor, length: Int, offset: UInt64) throws -> DriveAnswer {
        let wanted = min(max(0, length), largestRead)
        guard let start = off_t(exactly: offset) else { throw FileStatus.invalidParameter }
        var body = Data(count: 4 + wanted)
        var count = 0
        try body.withUnsafeMutableBytes { buffer in
            while count < wanted {
                let read = descriptor.use {
                    pread($0, buffer.baseAddress! + 4 + count, wanted - count, start + off_t(count))
                }
                if read < 0, errno == EINTR { continue }
                guard read >= 0 else {
                    if count > 0 { return }
                    throw FileStatus(errno: errno)
                }
                if read == 0 { return }
                count += read
            }
        }
        guard count > 0 || wanted == 0 else { throw FileStatus.endOfFile }
        body.removeLast(wanted - count)
        for i in 0..<4 { body[i] = UInt8(truncatingIfNeeded: count >> (8 * i)) }
        return DriveAnswer(body: body)
    }

    private static func write(_ data: Data, to descriptor: Descriptor, offset: UInt64?) throws -> DriveAnswer {
        var start: off_t
        if let offset {
            guard let place = off_t(exactly: offset) else { throw FileStatus.invalidParameter }
            start = place
        } else {
            var info = stat()
            guard descriptor.use({ fstat($0, &info) }) == 0 else { throw FileStatus(errno: errno) }
            start = info.st_size
        }
        try data.withUnsafeBytes { buffer in
            var done = 0
            while done < buffer.count {
                let written = descriptor.use { pwrite($0, buffer.baseAddress! + done, buffer.count - done, start) }
                if written < 0, errno == EINTR { continue }
                guard written > 0 else { throw FileStatus(errno: written < 0 ? errno : ENOSPC) }
                done += written
                start += off_t(written)
            }
        }
        return .length(data.count)
    }

    // MARK: What is known of a file

    /// The file as it is now, wherever it has been moved to from the server.
    private func info(_ file: OpenFile) throws -> FileInfo {
        var info = stat()
        if let contents = file.contents {
            guard contents.use({ fstat($0, &info) }) == 0 else { throw FileStatus(errno: errno) }
        } else if let name = file.path.last {
            guard let entry = try tree.exact(name, in: tree.directory(file.path.dropLast())), entry.isShared
            else { throw FileStatus.noSuchFile }
            info = entry.info
        } else {
            guard tree.root.use({ fstat($0, &info) }) == 0 else { throw FileStatus(errno: errno) }
        }
        return FileInfo(info, name: file.path.last)
    }

    private func information(_ kind: UInt32, of id: UInt32) throws -> DriveAnswer {
        let file = try file(id)
        let info = try info(file)
        switch kind {
        case 0x04:  // basic
            return .buffer { w in
                info.writeTimes(&w)
                w.u32le(info.attributes)
            }
        case 0x05:  // standard
            return .buffer { w in
                w.u64le(info.allocated)
                w.u64le(info.size)
                w.u32le(info.links)
                w.u8(file.isToBeDeleted ? 1 : 0)
                w.u8(info.isDirectory ? 1 : 0)
            }
        case 0x23:  // attributes and reparse tag
            return .buffer { w in
                w.u32le(info.attributes)
                w.u32le(0)
            }
        default:
            throw FileStatus.notSupported
        }
    }

    // MARK: Changing it

    private func setInformation(_ kind: UInt32, _ data: Data, of id: UInt32) throws -> DriveAnswer {
        let file = try file(id)
        try mayChange()
        var r = WireReader(data)
        switch kind {
        case 0x04:
            try setBasics(of: file, &r)
        case 0x0A:
            let replaces = try r.u8("a new name") != 0
            _ = try r.u8()
            let count = Int(try r.u32le())
            try rename(id, to: try r.utf16le(byteCount: min(count, r.remaining)), replaces: replaces)
        case 0x0D:
            // As a rule the message has nothing in it, and means yes.
            let isToBeDeleted = r.isAtEnd ? true : try r.u8() != 0
            if isToBeDeleted { try checkCanBeDeleted(file) }
            files[id]?.isToBeDeleted = isToBeDeleted
        case 0x13, 0x14:  // the room it takes up, and where it ends
            guard let size = off_t(exactly: try r.u64le("a size")) else { throw FileStatus.invalidParameter }
            guard !file.isDirectory else { throw FileStatus.invalidParameter }
            let contents = try file.contents ?? contentsToChange(file)
            // More room than it needs is made when it is needed.
            if kind == 0x13, try info(file).size <= UInt64(size) { break }
            guard contents.use({ ftruncate($0, size) }) == 0 else { throw FileStatus(errno: errno) }
        default:
            throw FileStatus.notSupported
        }
        return .length(data.count)
    }

    private func contentsToChange(_ file: OpenFile) throws -> Descriptor {
        guard let name = file.path.last else { throw FileStatus.accessDenied }
        return try contents(of: name, in: tree.directory(file.path.dropLast()), writes: true, mayWrite: true)
    }

    /// Times and attributes. A zero leaves one as it is.
    private func setBasics(of file: OpenFile, _ r: inout WireReader) throws {
        let made = FileTime(try r.u64le("the times of a file"))
        let read = FileTime(try r.u64le())
        let written = FileTime(try r.u64le())
        _ = try r.u64le()
        let attributes = try r.u32le()
        guard made != nil || read != nil || written != nil || attributes != 0 else { return }

        // By its descriptor, so that it is this file and no other.
        let descriptor: Descriptor
        if let contents = file.contents {
            descriptor = contents
        } else if let name = file.path.last {
            descriptor = try Descriptor(opened: tree.directory(file.path.dropLast()).use {
                openat($0, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            })
        } else {
            descriptor = tree.root
        }
        var info = stat()
        guard descriptor.use({ fstat($0, &info) }) == 0 else { throw FileStatus(errno: errno) }
        guard FolderTree.Identity(info) == file.identity else { throw FileStatus.noSuchFile }

        if attributes != 0 {
            if !file.isDirectory {
                let mode = attributes & FileInfo.readOnly != 0 ? info.st_mode & 0o7555 : info.st_mode & 0o7777 | 0o200
                if mode != info.st_mode & 0o7777, descriptor.use({ fchmod($0, mode) }) != 0 {
                    throw FileStatus(errno: errno)
                }
            }
            #if canImport(Darwin)
            let hidden = UInt32(UF_HIDDEN)
            let flags = attributes & FileInfo.hidden != 0 ? info.st_flags | hidden : info.st_flags & ~hidden
            // What is hidden by its name is so anyway.
            if flags != info.st_flags, file.path.last?.hasPrefix(".") != true {
                _ = descriptor.use { fchflags($0, flags) }
            }
            #endif
        }
        #if canImport(Darwin)
        if let made { descriptor.use { made.setAsBirth(of: $0) } }
        #endif
        if read != nil || written != nil {
            let times = [read?.time ?? FileTime.unchanged, written?.time ?? FileTime.unchanged]
            guard descriptor.use({ futimens($0, times) }) == 0 else { throw FileStatus(errno: errno) }
        }
    }

    private func rename(_ id: UInt32, to path: String, replaces: Bool) throws {
        let file = try file(id)
        let target = try DriveName.components(path)
        guard let name = file.path.last, var newName = target.last else { throw FileStatus.accessDenied }
        let parent = try tree.directory(file.path.dropLast())
        guard try tree.exact(name, in: parent)?.identity == file.identity else { throw FileStatus.noSuchFile }
        let (newParent, folders) = try tree.walk(target.dropLast())
        // What has the new name already is to give way. The file has it
        // itself when only its capitals change.
        var givesWay = false
        if let there = try tree.find(newName, in: newParent) {
            if there.identity != file.identity {
                guard replaces else { throw FileStatus.nameCollision }
                guard there.isShared, !there.isDirectory, !file.isDirectory else { throw FileStatus.accessDenied }
                newName = there.name
            }
            givesWay = true
        }
        let result = parent.use { from in
            newParent.use { to in
                #if canImport(Darwin)
                // Something may have come there since.
                renameatx_np(from, name, to, newName, givesWay ? 0 : UInt32(RENAME_EXCL))
                #else
                renameat(from, name, to, newName)
                #endif
            }
        }
        guard result == 0 else { throw FileStatus(errno: errno) }
        // Whatever is open in it has moved along.
        for (other, open) in files where open.path.starts(with: file.path) {
            files[other]!.path = folders + [newName] + open.path.dropFirst(file.path.count)
        }
    }

    // MARK: Deleting

    private func checkCanBeDeleted(_ file: OpenFile) throws {
        guard !file.path.isEmpty else { throw FileStatus.accessDenied }
        let info = try info(file)
        guard file.isDirectory else {
            if info.attributes & FileInfo.readOnly != 0 { throw FileStatus.cannotDelete }
            return
        }
        let folder = try tree.directory(file.path)
        for name in try tree.names(in: folder) where try tree.exact(name, in: folder)?.isShared == true {
            throw FileStatus.directoryNotEmpty
        }
    }

    private func delete(_ file: OpenFile) throws {
        guard let name = file.path.last else { throw FileStatus.accessDenied }
        let parent = try tree.directory(file.path.dropLast())
        // Something else may be called that by now.
        guard try tree.exact(name, in: parent)?.identity == file.identity else { throw FileStatus.noSuchFile }
        guard file.isDirectory else {
            guard parent.use({ unlinkat($0, name, 0) }) == 0 else { throw FileStatus(errno: errno) }
            return
        }
        // To the server it is empty when only links are left, which it is
        // not shown. They go with the folder, and what they lead to stays.
        let folder = try tree.directory(file.path)
        for other in try tree.names(in: folder) where try tree.exact(other, in: folder)?.isShared == false {
            _ = folder.use { unlinkat($0, other, 0) }
        }
        guard parent.use({ unlinkat($0, name, AT_REMOVEDIR) }) == 0 else { throw FileStatus(errno: errno) }
    }

    // MARK: Listing

    private func list(_ kind: UInt32, _ pattern: String?, _ id: UInt32) throws -> DriveAnswer {
        let file = try file(id)
        guard file.isDirectory else { throw FileStatus.invalidParameter }
        guard [0x01, 0x02, 0x03, 0x0C].contains(kind) else { throw FileStatus.notSupported }
        let folder = try tree.directory(file.path)
        if let pattern {
            files[id]!.lastSeen = try moment(of: file)
            files[id]!.listing = try names(matching: pattern, in: folder, isTop: file.path.isEmpty).reversed()
        }
        while let name = files[id]!.listing?.popLast() {
            guard let info = try info(name, in: folder, of: file) else { continue }
            return .buffer { info.write(&$0, as: kind, name: DriveName.there(name)) }
        }
        throw pattern == nil ? FileStatus.noMoreFiles : .noSuchFile
    }

    private func names(matching pattern: String, in folder: Descriptor, isTop: Bool) throws -> [String] {
        guard DriveName.isWild(pattern) else {
            // One file is looked for, by its name.
            guard let name = try? DriveName.here(pattern[...]) else { return [] }
            return try tree.find(name, in: folder).map { [$0.name] } ?? []
        }
        // A folder on a Windows disk begins with itself and the one it is in.
        let names = (isTop ? [] : [".", ".."]) + (try tree.names(in: folder)).sorted()
        return names.filter { DriveName.matches(DriveName.there($0), pattern) }
    }

    /// What is known of a file that is being listed, unless it is gone or is
    /// not shown.
    private func info(_ name: String, in folder: Descriptor, of file: OpenFile) throws -> FileInfo? {
        if name == "." || name == ".." {
            var info = stat()
            let folder = name == "." ? folder : try tree.directory(file.path.dropLast())
            guard folder.use({ fstat($0, &info) }) == 0 else { return nil }
            return FileInfo(info, name: nil)
        }
        guard let entry = try? tree.exact(name, in: folder), entry.isShared else { return nil }
        return FileInfo(entry.info, name: name)
    }

    // MARK: The volume

    private func volume(_ kind: UInt32) throws -> DriveAnswer {
        let block: UInt64, blocks: UInt64, free: UInt64
        #if os(iOS)
        // Apple lets no app tell another computer how full an iPhone is, so
        // it is a terabyte with nothing in it. What there is no room for
        // fails as it is written, and Windows says why.
        (block, blocks, free) = (4096, 1 << 28, 1 << 28)
        #elseif canImport(Darwin)
        var info = statfs()
        guard tree.root.use({ fstatfs($0, &info) }) == 0 else { throw FileStatus(errno: errno) }
        (block, blocks, free) = (UInt64(info.f_bsize), info.f_blocks, info.f_bavail)
        #else
        var info = statvfs()
        guard tree.root.use({ fstatvfs($0, &info) }) == 0 else { throw FileStatus(errno: errno) }
        (block, blocks, free) = (UInt64(info.f_frsize), UInt64(info.f_blocks), UInt64(info.f_bavail))
        #endif
        let sectors = UInt32(clamping: max(1, block / 512))

        switch kind {
        case 0x01:  // the volume
            let label = name.utf16LEBytes
            var info = stat()
            guard tree.root.use({ fstat($0, &info) }) == 0 else { throw FileStatus(errno: errno) }
            return .buffer { w in
                w.u64le(FileInfo(info, name: nil).made)
                w.u32le(UInt32(truncatingIfNeeded: info.st_ino) ^ UInt32(truncatingIfNeeded: info.st_dev))
                w.u32le(UInt32(label.count))
                w.u8(0)
                w.bytes(label)
            }
        case 0x03:  // how large it is
            return .buffer { w in
                w.u64le(blocks)
                w.u64le(free)
                w.u32le(sectors)
                w.u32le(512)
            }
        case 0x04:  // what it is: a disk
            return .buffer { w in
                w.u32le(0x0000_0007)
                w.u32le(0)
            }
        case 0x05:  // what it can do
            // Some programs know files over 4 GB to fit here only by this name.
            let name = "NTFS".utf16LEBytes
            return .buffer { w in
                // Names keep their capitals, and may have any character.
                w.u32le(0x0000_0006 | (isReadOnly ? 0x0008_0000 : 0))
                w.u32le(255)
                w.u32le(UInt32(name.count))
                w.bytes(name)
            }
        case 0x07:  // how large it is, in full
            return .buffer { w in
                w.u64le(blocks)
                w.u64le(free)
                w.u64le(free)
                w.u32le(sectors)
                w.u32le(512)
            }
        default:
            throw FileStatus.notSupported
        }
    }

    // MARK: Watching

    /// When a folder last changed, and which it was.
    private struct Moment: Equatable {
        var identity: FolderTree.Identity
        var changed: UInt64
    }

    private struct Watch {
        var file: UInt32
        var continuation: CheckedContinuation<DriveAnswer, Never>
    }

    /// How often what is watched is looked at. It is how soon a file made
    /// here shows in a window that is open there.
    static let watchInterval = DispatchTimeInterval.milliseconds(1000)

    private func moment(of file: OpenFile) throws -> Moment {
        Moment(identity: file.identity, changed: try info(file).written)
    }

    private func watch(_ id: UInt32, _ continuation: CheckedContinuation<DriveAnswer, Never>) {
        guard !isClosed, let file = files[id], file.isDirectory, watches.count < Self.mostOpenFiles,
              let now = try? moment(of: file)
        else {
            continuation.resume(returning: .length(0, isClosed ? .cancelled : .unsuccessful))
            return
        }
        if file.lastSeen == nil { files[id]!.lastSeen = now }
        watches.append(Watch(file: id, continuation: continuation))
        guard watchTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.watchInterval, repeating: Self.watchInterval, leeway: .milliseconds(200))
        timer.setEventHandler { [weak self] in self?.lookAtWatched() }
        watchTimer = timer
        timer.resume()
    }

    /// Tells of the folders that have changed since they were last listed or
    /// told of, and leaves the server to see what is different.
    private func lookAtWatched() {
        watches.removeAll { watch in
            guard let file = files[watch.file] else { return true }
            let now = try? moment(of: file)
            guard now != file.lastSeen else { return false }
            files[watch.file]!.lastSeen = now
            watch.continuation.resume(returning: .length(0, .notifyEnumerate))
            return true
        }
        endWatchingIfIdle()
    }

    private func endWatchingIfIdle() {
        guard watches.isEmpty else { return }
        watchTimer?.cancel()
        watchTimer = nil
    }

    // MARK: Locks

    /// Part of a file that one of those who have it open keeps to itself.
    /// The programs of one session are kept from one another by them. Nobody
    /// here is.
    private struct Lock {
        var owner: UInt32
        var identity: FolderTree.Identity
        var isExclusive: Bool
        var range: DriveRequest.Lock.Range

        func isInTheWay(of other: Lock) -> Bool {
            guard identity == other.identity, isExclusive || other.isExclusive else { return false }
            let end = range.offset.addingReportingOverflow(range.length)
            let otherEnd = other.range.offset.addingReportingOverflow(other.range.length)
            return (otherEnd.overflow || range.offset < otherEnd.partialValue)
                && (end.overflow || other.range.offset < end.partialValue)
        }
    }

    private struct WaitingLock {
        var locks: [Lock]
        var request: DriveRequest
        var continuation: CheckedContinuation<DriveAnswer, Never>
    }

    private func lock(
        _ lock: DriveRequest.Lock, on id: UInt32, _ continuation: CheckedContinuation<DriveAnswer, Never>
    ) {
        guard !isClosed, let file = files[id] else {
            continuation.resume(returning: DriveRequest.lock(lock).failure(.unsuccessful))
            return
        }
        switch lock.operation {
        case .unlock, .unlockMultiple:
            for range in lock.ranges {
                if let index = locks.firstIndex(where: { $0.owner == id && $0.range == range }) { locks.remove(at: index) }
            }
            continuation.resume(returning: .length(0))
            grantWaitingLocks()
        case .shared, .exclusive:
            let wanted = lock.ranges.map {
                Lock(owner: id, identity: file.identity, isExclusive: lock.operation == .exclusive, range: $0)
            }
            if isFree(wanted) {
                locks += wanted
                continuation.resume(returning: .length(0))
            } else if lock.waits, waitingLocks.count < Self.mostOpenFiles {
                waitingLocks.append(WaitingLock(locks: wanted, request: .lock(lock), continuation: continuation))
            } else {
                continuation.resume(returning: DriveRequest.lock(lock).failure(.lockNotGranted))
            }
        }
    }

    private func isFree(_ wanted: [Lock]) -> Bool {
        !wanted.contains { lock in locks.contains { $0.isInTheWay(of: lock) } }
    }

    private func grantWaitingLocks() {
        waitingLocks.removeAll { waiting in
            guard waiting.locks.allSatisfy({ files[$0.owner] != nil }) else {
                waiting.continuation.resume(returning: waiting.request.failure(.cancelled))
                return true
            }
            guard isFree(waiting.locks) else { return false }
            locks += waiting.locks
            waiting.continuation.resume(returning: .length(0))
            return true
        }
    }
}
