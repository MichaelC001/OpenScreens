import Foundation

/// The little of ASN.1's Basic and Distinguished Encoding Rules that RDP
/// uses: MCS connection PDUs are BER, CredSSP messages and certificates DER.
/// What is written here is always DER, which every BER reader accepts.
enum ASN1 {

    struct Tag: Equatable, Sendable {
        enum Class: UInt8, Sendable {
            case universal = 0x00
            case application = 0x40
            case contextSpecific = 0x80
            case `private` = 0xC0
        }

        var tagClass: Class
        var constructed: Bool
        var number: UInt32

        static let boolean = Tag(tagClass: .universal, constructed: false, number: 1)
        static let integer = Tag(tagClass: .universal, constructed: false, number: 2)
        static let bitString = Tag(tagClass: .universal, constructed: false, number: 3)
        static let octetString = Tag(tagClass: .universal, constructed: false, number: 4)
        static let null = Tag(tagClass: .universal, constructed: false, number: 5)
        static let objectIdentifier = Tag(tagClass: .universal, constructed: false, number: 6)
        static let enumerated = Tag(tagClass: .universal, constructed: false, number: 10)
        static let sequence = Tag(tagClass: .universal, constructed: true, number: 16)
        static let set = Tag(tagClass: .universal, constructed: true, number: 17)

        /// `[n]` in a SEQUENCE: an explicit, constructed context tag.
        static func context(_ number: UInt32) -> Tag {
            Tag(tagClass: .contextSpecific, constructed: true, number: number)
        }

        /// `[APPLICATION n]`, constructed.
        static func application(_ number: UInt32) -> Tag {
            Tag(tagClass: .application, constructed: true, number: number)
        }

        var encoded: [UInt8] {
            let first = tagClass.rawValue | (constructed ? 0x20 : 0)
            guard number >= 31 else { return [first | UInt8(number)] }
            var digits: [UInt8] = []
            var rest = number
            repeat {
                digits.insert(UInt8(rest & 0x7F), at: 0)
                rest >>= 7
            } while rest > 0
            for i in 0..<(digits.count - 1) { digits[i] |= 0x80 }
            return [first | 0x1F] + digits
        }
    }

    // MARK: Writing

    static func length(_ count: Int) -> [UInt8] {
        if count < 0x80 { return [UInt8(count)] }
        var digits: [UInt8] = []
        var rest = count
        while rest > 0 {
            digits.insert(UInt8(rest & 0xFF), at: 0)
            rest >>= 8
        }
        return [0x80 | UInt8(digits.count)] + digits
    }

    static func element(_ tag: Tag, _ contents: [UInt8]) -> [UInt8] {
        tag.encoded + length(contents.count) + contents
    }

    static func sequence(_ children: [[UInt8]]) -> [UInt8] {
        element(.sequence, children.flatMap { $0 })
    }

    /// `[number] EXPLICIT` around an encoded value.
    static func explicit(_ number: UInt32, _ inner: [UInt8]) -> [UInt8] {
        element(.context(number), inner)
    }

    static func integer(_ value: Int) -> [UInt8] {
        element(.integer, integerContents(value))
    }

    static func integerContents(_ value: Int) -> [UInt8] {
        // Two's complement, as few bytes as keep the sign.
        var bytes: [UInt8] = []
        var rest = value
        repeat {
            bytes.insert(UInt8(truncatingIfNeeded: rest), at: 0)
            rest >>= 8
        } while rest != 0 && rest != -1
        if value >= 0, bytes[0] & 0x80 != 0 { bytes.insert(0, at: 0) }
        if value < 0, bytes[0] & 0x80 == 0 { bytes.insert(0xFF, at: 0) }
        return bytes
    }

    static func enumerated(_ value: Int) -> [UInt8] {
        element(.enumerated, integerContents(value))
    }

    static func octetString<S: Sequence>(_ bytes: S) -> [UInt8] where S.Element == UInt8 {
        element(.octetString, Array(bytes))
    }

    static func boolean(_ value: Bool) -> [UInt8] {
        element(.boolean, [value ? 0xFF : 0x00])
    }

    // MARK: Reading

    /// One encoded value: its tag and the bytes inside it.
    struct Element: Sendable {
        var tag: Tag
        var contents: Data

        /// The values inside a constructed one, in order.
        func children() throws -> [Element] {
            var reader = ASN1.Reader(contents)
            var result: [Element] = []
            while !reader.isAtEnd {
                result.append(try reader.next())
            }
            return result
        }

        /// The value inside an explicit tag, which holds exactly one.
        func unwrapped() throws -> Element {
            let inner = try children()
            guard inner.count == 1 else {
                throw RDPError.malformed("an explicit ASN.1 tag holds \(inner.count) values")
            }
            return inner[0]
        }

        func integerValue() throws -> Int {
            guard tag == .integer || tag == .enumerated, !contents.isEmpty, contents.count <= 8 else {
                throw RDPError.malformed("expected an ASN.1 integer")
            }
            var value = Int(Int8(bitPattern: contents[contents.startIndex]))
            for byte in contents.dropFirst() {
                value = value << 8 | Int(byte)
            }
            return value
        }

        func octets() throws -> Data {
            guard tag == .octetString else {
                throw RDPError.malformed("expected an ASN.1 octet string")
            }
            return contents
        }
    }

    struct Reader {
        private let data: Data
        private var offset = 0

        init(_ data: Data) { self.data = data }

        var isAtEnd: Bool { offset >= data.count }
        var position: Int { offset }

        private mutating func byte() throws -> UInt8 {
            guard offset < data.count else { throw RDPError.truncated("an ASN.1 value") }
            defer { offset += 1 }
            return data[data.startIndex + offset]
        }

        mutating func next() throws -> Element {
            let first = try byte()
            let tagClass = Tag.Class(rawValue: first & 0xC0) ?? .universal
            let constructed = first & 0x20 != 0
            var number = UInt32(first & 0x1F)
            if number == 0x1F {
                number = 0
                var more = true
                var digits = 0
                while more {
                    let next = try byte()
                    number = number << 7 | UInt32(next & 0x7F)
                    more = next & 0x80 != 0
                    digits += 1
                    if digits > 4 { throw RDPError.malformed("an ASN.1 tag number is too long") }
                }
            }
            let lengthByte = try byte()
            var length = 0
            if lengthByte & 0x80 == 0 {
                length = Int(lengthByte)
            } else {
                let digits = Int(lengthByte & 0x7F)
                guard digits > 0, digits <= 4 else {
                    throw RDPError.malformed("an ASN.1 length is indefinite or too long")
                }
                for _ in 0..<digits { length = length << 8 | Int(try byte()) }
            }
            guard length <= data.count - offset else {
                throw RDPError.truncated("an ASN.1 value of \(length) bytes")
            }
            let start = data.startIndex + offset
            offset += length
            return Element(
                tag: Tag(tagClass: tagClass, constructed: constructed, number: number),
                contents: data[start..<start + length])
        }

        /// How many bytes a whole encoded value takes, from its first few
        /// bytes, or nil when they do not say yet. For reading DER off a stream.
        static func encodedLength(of prefix: Data) -> Int? {
            var index = prefix.startIndex
            guard index < prefix.endIndex else { return nil }
            var headerLength = 1
            if prefix[index] & 0x1F == 0x1F {
                repeat {
                    index += 1
                    headerLength += 1
                    // A tag number has four digits at most, as in `next`.
                    guard headerLength <= 5 else { return -1 }
                    guard index < prefix.endIndex else { return nil }
                } while prefix[index] & 0x80 != 0
            }
            index += 1
            guard index < prefix.endIndex else { return nil }
            let lengthByte = prefix[index]
            headerLength += 1
            if lengthByte & 0x80 == 0 { return headerLength + Int(lengthByte) }
            let digits = Int(lengthByte & 0x7F)
            guard digits > 0, digits <= 4 else { return -1 }
            guard prefix.endIndex - index > digits else { return nil }
            var length = 0
            for i in 1...digits { length = length << 8 | Int(prefix[index + i]) }
            return headerLength + digits + length
        }
    }

    static func parse(_ data: Data) throws -> Element {
        var reader = Reader(data)
        return try reader.next()
    }
}
