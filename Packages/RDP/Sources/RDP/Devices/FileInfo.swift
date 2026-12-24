import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// What Windows wants to know of a file, from what the system here does.
struct FileInfo {
    static let readOnly: UInt32 = 0x01
    static let hidden: UInt32 = 0x02
    static let directory: UInt32 = 0x10
    static let archive: UInt32 = 0x20
    static let offline: UInt32 = 0x1000

    var isDirectory: Bool
    var attributes: UInt32
    var size: UInt64
    var links: UInt32
    /// In Windows' time.
    var made: UInt64
    var read: UInt64
    var written: UInt64
    var changed: UInt64

    /// `name` is nil for the shared folder itself, which is never hidden.
    init(_ info: stat, name: String?) {
        isDirectory = info.st_mode & S_IFMT == S_IFDIR
        size = isDirectory ? 0 : UInt64(max(0, info.st_size))
        links = UInt32(clamping: info.st_nlink)
        // Read-only means something else for a folder.
        attributes = isDirectory ? Self.directory : Self.archive
        if !isDirectory, info.st_mode & 0o222 == 0 { attributes |= Self.readOnly }
        if name?.hasPrefix(".") == true { attributes |= Self.hidden }
        #if canImport(Darwin)
        if name != nil, info.st_flags & UInt32(UF_HIDDEN) != 0 { attributes |= Self.hidden }
        // Still in a cloud. Explorer leaves such a file alone until it is
        // opened, where it reads the others for their pictures.
        if !isDirectory, info.st_flags & UInt32(bitPattern: SF_DATALESS) != 0 { attributes |= Self.offline }
        made = FileTime(info.st_birthtimespec).ticks
        read = FileTime(info.st_atimespec).ticks
        written = FileTime(info.st_mtimespec).ticks
        changed = FileTime(info.st_ctimespec).ticks
        #else
        read = FileTime(info.st_atim).ticks
        written = FileTime(info.st_mtim).ticks
        changed = FileTime(info.st_ctim).ticks
        made = min(written, changed)
        #endif
    }

    /// The room it takes up, in whole blocks.
    var allocated: UInt64 { (size + 4095) & ~4095 }

    func writeTimes(_ w: inout WireWriter) {
        w.u64le(made)
        w.u64le(read)
        w.u64le(written)
        w.u64le(changed)
    }

    /// As an entry of a listing, in the shape asked for ([MS-FSCC] 2.4).
    func write(_ w: inout WireWriter, as kind: UInt32, name: String) {
        let name = name.utf16LEBytes
        w.u32le(0)                          // the only one in the message
        w.u32le(0)
        if kind != 0x0C {
            writeTimes(&w)
            w.u64le(size)
            w.u64le(allocated)
            w.u32le(attributes)
        }
        w.u32le(UInt32(name.count))
        if kind == 0x02 || kind == 0x03 { w.u32le(0) }     // extended attributes
        if kind == 0x03 { w.zeros(1 + 24) }                // no short name
        w.bytes(name)
    }
}

/// A moment, counted as Windows does: in tenths of a microsecond from the
/// start of 1601.
struct FileTime: Equatable {
    var ticks: UInt64
    private static let ticksPerSecond: Int64 = 10_000_000
    private static let secondsTo1970: Int64 = 11_644_473_600

    /// Tells `futimens` to leave a time as it is.
    static let unchanged = timespec(tv_sec: 0, tv_nsec: {
        #if canImport(Darwin)
        -2
        #else
        (1 << 30) - 2
        #endif
    }())

    /// A time in a request. Zero, and what is negative, is none.
    init?(_ ticks: UInt64) {
        guard ticks != 0, ticks <= UInt64(Int64.max) else { return nil }
        self.ticks = ticks
    }

    init(_ time: timespec) {
        let seconds = Int64(time.tv_sec) &+ Self.secondsTo1970
        // Nothing is older for Windows than its clock.
        ticks = seconds < 0 || seconds > Int64.max / Self.ticksPerSecond - 1
            ? 0 : UInt64(seconds * Self.ticksPerSecond + Int64(time.tv_nsec) / 100)
    }

    var time: timespec {
        let ticks = Int64(ticks)
        return timespec(
            tv_sec: Int(ticks / Self.ticksPerSecond - Self.secondsTo1970),
            tv_nsec: Int(ticks % Self.ticksPerSecond) * 100)
    }

    #if canImport(Darwin)
    /// Sets when a file was made, which only Apple's systems let one do.
    func setAsBirth(of descriptor: Int32) {
        var list = attrlist()
        list.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        list.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
        var time = time
        _ = fsetattrlist(descriptor, &list, &time, MemoryLayout<timespec>.size, 0)
    }
    #endif
}
