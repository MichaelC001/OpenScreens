import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// How a request about a file ended, in the server's terms: an NTSTATUS code.
struct FileStatus: Error, Equatable, Hashable {
    var code: UInt32
    init(_ code: UInt32) { self.code = code }

    static let success = FileStatus(0)
    /// A watch that ended because what it watched was closed.
    static let notifyCleanup = FileStatus(0x0000_010B)
    /// Something changed, and the server is to look for itself what.
    static let notifyEnumerate = FileStatus(0x0000_010C)

    static let noMoreFiles = FileStatus(0x8000_0006)
    static let unsuccessful = FileStatus(0xC000_0001)
    static let invalidParameter = FileStatus(0xC000_000D)
    /// There is one more code for a name that is not there, 0xC0000034. To
    /// Windows the two are the same, and xrdp only knows this one.
    static let noSuchFile = FileStatus(0xC000_000F)
    static let invalidDeviceRequest = FileStatus(0xC000_0010)
    static let endOfFile = FileStatus(0xC000_0011)
    static let accessDenied = FileStatus(0xC000_0022)
    static let nameInvalid = FileStatus(0xC000_0033)
    static let nameCollision = FileStatus(0xC000_0035)
    static let pathNotFound = FileStatus(0xC000_003A)
    static let sharingViolation = FileStatus(0xC000_0043)
    static let lockNotGranted = FileStatus(0xC000_0055)
    static let diskFull = FileStatus(0xC000_007F)
    static let writeProtected = FileStatus(0xC000_00A2)
    static let isADirectory = FileStatus(0xC000_00BA)
    static let notSupported = FileStatus(0xC000_00BB)
    static let directoryNotEmpty = FileStatus(0xC000_0101)
    static let notADirectory = FileStatus(0xC000_0103)
    static let tooManyOpenFiles = FileStatus(0xC000_011F)
    static let cancelled = FileStatus(0xC000_0120)
    /// It may only be read, and Windows does not delete such a file either.
    static let cannotDelete = FileStatus(0xC000_0121)
    static let deviceError = FileStatus(0xC000_0185)

    /// What a call of the system's failed with.
    init(errno code: Int32) {
        switch code {
        case ENOENT: self = .noSuchFile
        case ENOTDIR: self = .pathNotFound
        case EACCES, EPERM: self = .accessDenied
        // A symbolic link, where none is followed.
        case ELOOP: self = .accessDenied
        case EEXIST: self = .nameCollision
        case EISDIR: self = .isADirectory
        case ENOTEMPTY: self = .directoryNotEmpty
        case ENOSPC, EDQUOT, EFBIG: self = .diskFull
        case EROFS: self = .writeProtected
        case ENAMETOOLONG, EILSEQ: self = .nameInvalid
        case EMFILE, ENFILE: self = .tooManyOpenFiles
        case EBUSY, ETXTBSY: self = .sharingViolation
        case EINVAL, EXDEV: self = .invalidParameter
        case ENOTSUP, ENOSYS: self = .notSupported
        case EIO, ENXIO, ETIMEDOUT: self = .deviceError
        default: self = .unsuccessful
        }
    }
}
