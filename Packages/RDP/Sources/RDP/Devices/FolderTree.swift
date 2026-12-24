import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// A file descriptor, closed once nobody uses it.
final class Descriptor: Sendable {
    private let number: Int32

    /// Takes over what a call that opens something gave back.
    init(opened number: Int32) throws(FileStatus) {
        guard number >= 0 else { throw FileStatus(errno: errno) }
        self.number = number
    }

    /// Makes a call with the number, which is not to be had in another way.
    /// By itself it would not keep the file open: the compiler lets go of
    /// what is not used any more, and a call would come too late, or meet
    /// another file that has the number by then.
    func use<T>(_ call: (Int32) throws -> T) rethrows -> T {
        try withExtendedLifetime(self) { try call(number) }
    }

    deinit {
        // Whoever made the last call may yet ask why it failed.
        let error = errno
        close(number)
        errno = error
    }
}

/// A folder here with all that is in it, and nothing that is not.
///
/// The names come from another computer. They are looked up one at a time,
/// each within the folder found before it and without following a symbolic
/// link, so that whatever is asked for, and whatever is moved about here
/// meanwhile, no way leads out.
struct FolderTree: Sendable {
    let root: Descriptor

    init(path: String) throws(FileStatus) {
        // The folder itself was chosen by the user, and may be a link.
        root = try Descriptor(opened: open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC))
    }

    /// What is known of a file without opening it.
    struct Entry {
        /// What it is called here, which may differ in capitals from what it
        /// was asked for by.
        var name: String
        var info: stat

        var isDirectory: Bool { info.st_mode & S_IFMT == S_IFDIR }
        /// Links are left out, as following one could lead anywhere, and so
        /// are the sockets and pipes that are no files to anybody else.
        var isShared: Bool { isDirectory || info.st_mode & S_IFMT == S_IFREG }
        var identity: Identity { Identity(info) }
    }

    /// Which file it is, whatever it is called by now.
    struct Identity: Equatable, Hashable {
        private var volume: UInt64
        private var number: UInt64
        init(_ info: stat) {
            volume = UInt64(truncatingIfNeeded: info.st_dev)
            number = UInt64(truncatingIfNeeded: info.st_ino)
        }
    }

    /// Opens a folder in this one.
    func directory<Path: Sequence>(_ path: Path) throws -> Descriptor where Path.Element == String {
        try walk(path).folder
    }

    /// Opens a folder in this one, and says what the folders on the way are
    /// called here.
    func walk<Path: Sequence>(_ path: Path) throws -> (folder: Descriptor, names: [String]) where Path.Element == String {
        var folder = root
        var names: [String] = []
        for name in path {
            guard let entry = try find(name, in: folder) else { throw FileStatus.pathNotFound }
            guard entry.isDirectory else { throw entry.isShared ? FileStatus.pathNotFound : .accessDenied }
            folder = try Descriptor(opened: folder.use {
                openat($0, entry.name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            })
            names.append(entry.name)
        }
        return (folder, names)
    }

    /// Looks for a file in a folder, as Windows would: not minding capitals,
    /// where the file system here does.
    func find(_ name: String, in folder: Descriptor) throws -> Entry? {
        if var entry = try exact(name, in: folder) {
            #if canImport(Darwin)
            entry.name = nameOnDisk(name, in: folder) ?? name
            #endif
            return entry
        }
        #if os(macOS)
        guard Self.mindsCapitals(folder) else { return nil }
        #endif
        for other in try names(in: folder) where DriveName.isSame(other, name) {
            if let entry = try exact(other, in: folder) { return entry }
        }
        return nil
    }

    func exact(_ name: String, in folder: Descriptor) throws -> Entry? {
        var info = stat()
        if folder.use({ fstatat($0, name, &info, AT_SYMLINK_NOFOLLOW) }) == 0 { return Entry(name: name, info: info) }
        guard errno == ENOENT else { throw FileStatus(errno: errno) }
        return nil
    }

    /// The names in a folder, without the two that stand for itself and for
    /// the one it is in. One that is not text could not be asked for again.
    func names(in folder: Descriptor) throws -> [String] {
        // A descriptor of its own, which starts at the beginning.
        let number = folder.use { openat($0, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC) }
        guard number >= 0 else { throw FileStatus(errno: errno) }
        guard let stream = fdopendir(number) else {
            let status = FileStatus(errno: errno)
            close(number)
            throw status
        }
        defer { closedir(stream) }
        var names: [String] = []
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: $0.pointee)) {
                    String(validatingCString: $0)
                }
            }
            if let name, name != ".", name != ".." { names.append(name) }
        }
        return names
    }

    #if os(macOS)
    /// What a file is really called. A Mac's disk finds it by other capitals,
    /// and by letters whose accents are put another way.
    private func nameOnDisk(_ name: String, in folder: Descriptor) -> String? {
        var list = attrlist()
        list.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        list.commonattr = attrgroup_t(ATTR_CMN_NAME)
        // Its length, where the name is, and the name.
        var buffer = [UInt8](repeating: 0, count: 4 + MemoryLayout<attrreference_t>.size + 3 * Int(NAME_MAX) + 1)
        let size = buffer.count
        guard folder.use({ getattrlistat($0, name, &list, &buffer, size, UInt(FSOPT_NOFOLLOW)) }) == 0 else { return nil }
        let place = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: attrreference_t.self) }
        let start = 4 + Int(place.attr_dataoffset)
        guard buffer.indices.contains(start) else { return nil }
        return String(validating: buffer[start...].prefix { $0 != 0 }, as: UTF8.self)
    }
    #elseif canImport(Darwin)
    /// What a file is really called. An iPhone's disk finds it by letters
    /// whose accents are put another way, and one that is plugged in by other
    /// capitals too.
    ///
    /// The call that says so on a Mac is one of those Apple wants a reason
    /// for here, as it can also tell how full the disk is.
    private func nameOnDisk(_ name: String, in folder: Descriptor) -> String? {
        let mindsCapitals = Self.mindsCapitals(folder)
        if mindsCapitals, name.utf8.allSatisfy({ $0 < 0x80 }) { return name }
        let names = (try? names(in: folder)) ?? []
        // To Swift the two ways to put an accent are the same.
        return names.first { $0 == name } ?? (mindsCapitals ? nil : names.first { DriveName.isSame($0, name) })
    }
    #endif

    #if canImport(Darwin)
    /// Whether the disk a folder is on says that it finds a file only by the
    /// capitals it has. An iPhone's does, and a Mac's as a rule does not. A
    /// simulated iPhone's says that it does not, and minds them all the same.
    private static func mindsCapitals(_ folder: Descriptor) -> Bool {
        folder.use { fpathconf($0, _PC_CASE_SENSITIVE) } != 0
    }
    #endif
}
