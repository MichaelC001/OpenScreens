import CommonCrypto
import Foundation
import RFBProtocol

/// Receive-side SRTP unprotect for Apple's AVC media stream packets.
///
/// The media profile carries 46-byte keys and selects SRTP/SRTCP cipher suite
/// `5`: **AES_256_CM_HMAC_SHA1_80**, with a 32-byte AES-256 master
/// key followed by a 14-byte master salt (32 + 14 = 46), with an 80-bit
/// (10-byte) HMAC-SHA1 authentication tag. The server-to-viewer key
/// (`...EncryptionKeyServerToViewer`) is the one used to decrypt inbound video.
///
/// A picture arrives as thousands of packets a second, and every one goes
/// through here. A packet is read where it lies, and nothing is built on the
/// way but the packet that is handed back.
public final class AppleSRTPContext: @unchecked Sendable {
    private struct SSRCState {
        var roc: UInt32 = 0
        var highestSequence: UInt16?
    }

    private static let masterKeyLength = 32
    private static let masterSaltLength = 14
    /// How many times a source's sequence numbers may have started again
    /// unseen before its packets are no longer looked for. At three thousand
    /// packets a second they start again every 22 seconds, so this is about
    /// three minutes without a packet.
    private static let maximumMissedRollovers: UInt32 = 8

    private let authenticationKey: [UInt8]
    private let saltKey: [UInt8]
    private var cryptor: CCCryptorRef?
    private let tagLength = 10
    private let lock = NSLock()
    private var states: [UInt32: SSRCState] = [:]

    public init(mediaKey: Data) throws {
        let required = Self.masterKeyLength + Self.masterSaltLength
        guard mediaKey.count >= required else {
            throw VNCProtocolError.protocolViolation(
                "Apple SRTP media key must be at least \(required) bytes, got \(mediaKey.count)")
        }

        let masterKey = Data(mediaKey.prefix(Self.masterKeyLength))
        let masterSalt = Data(mediaKey.dropFirst(Self.masterKeyLength).prefix(Self.masterSaltLength))
        let encryptionKey = try Self.deriveSessionKey(masterKey: masterKey, masterSalt: masterSalt, label: 0x00, length: Self.masterKeyLength)
        let authenticationKey = try Self.deriveSessionKey(masterKey: masterKey, masterSalt: masterSalt, label: 0x01, length: 20)
        self.authenticationKey = [UInt8](authenticationKey)
        self.saltKey = [UInt8](try Self.deriveSessionKey(masterKey: masterKey, masterSalt: masterSalt, label: 0x02, length: 14))
        self.cryptor = try Self.makeCryptor(key: encryptionKey)
    }

    deinit {
        if let cryptor {
            CCCryptorRelease(cryptor)
        }
    }

    public func unprotect(_ packet: Data) throws -> Data {
        lock.lock()
        defer { lock.unlock() }

        guard packet.count >= 12 + tagLength else {
            throw VNCProtocolError.protocolViolation("SRTP packet too short: \(packet.count)")
        }
        return try packet.withUnsafeBytes { try unprotect($0) }
    }

    private func unprotect(_ packet: UnsafeRawBufferPointer) throws -> Data {
        guard (packet[0] >> 6) == 2 else {
            throw VNCProtocolError.protocolViolation("SRTP packet has invalid RTP version")
        }

        let sequence = UInt16(packet[2]) << 8 | UInt16(packet[3])
        let ssrc = UInt32(packet[8]) << 24
            | UInt32(packet[9]) << 16
            | UInt32(packet[10]) << 8
            | UInt32(packet[11])

        var state = states[ssrc] ?? SSRCState()
        let roc = try authenticatedROC(of: packet, sequence: sequence, state: state)

        let payloadOffset = try Self.payloadOffset(in: packet)
        let encryptedEnd = packet.count - tagLength
        guard payloadOffset <= encryptedEnd else {
            throw VNCProtocolError.protocolViolation("SRTP packet has invalid payload bounds")
        }

        let packetIndex = (UInt64(roc) << 16) | UInt64(sequence)
        let rtp = try decryptPacket(
            packet,
            payloadOffset: payloadOffset,
            encryptedEnd: encryptedEnd,
            ssrc: ssrc,
            packetIndex: packetIndex)

        updateState(&state, sequence: sequence, roc: roc)
        states[ssrc] = state

        return rtp
    }

    /// How often the source's sequence numbers had started again when it sent
    /// `packet`, which is what the packet's tag was made with.
    ///
    /// The number of the packet tells while fewer than half of the numbers
    /// have gone by unseen. After a longer silence it does not, and a count
    /// that is behind stays behind: every packet after it is refused and the
    /// picture never moves again. So when the count the number suggests does
    /// not fit, the ones the source may have reached meanwhile are tried. Only
    /// the right one can match the tag. A source nothing was opened from yet
    /// has no count to be behind, and its packets are often tried against the
    /// key of another stream, so for those there is one attempt.
    private func authenticatedROC(
        of packet: UnsafeRawBufferPointer,
        sequence: UInt16,
        state: SSRCState
    ) throws -> UInt32 {
        let estimate = estimatedROC(for: sequence, state: state)
        if isAuthentic(packet, roc: estimate) { return estimate }
        if state.highestSequence != nil {
            for missed in 0...Self.maximumMissedRollovers {
                let (candidate, overflow) = state.roc.addingReportingOverflow(missed)
                if overflow { break }
                if candidate != estimate, isAuthentic(packet, roc: candidate) { return candidate }
            }
        }
        throw VNCProtocolError.protocolViolation("SRTP authentication failed")
    }

    private func isAuthentic(_ packet: UnsafeRawBufferPointer, roc: UInt32) -> Bool {
        let authenticatedEnd = packet.count - tagLength
        var authenticator = CCHmacContext()
        authenticationKey.withUnsafeBytes { key in
            CCHmacInit(&authenticator, CCHmacAlgorithm(kCCHmacAlgSHA1), key.baseAddress, key.count)
        }
        CCHmacUpdate(&authenticator, packet.baseAddress, authenticatedEnd)
        var rocBE = roc.bigEndian
        CCHmacUpdate(&authenticator, &rocBE, MemoryLayout<UInt32>.size)

        let tagLength = tagLength
        return withUnsafeTemporaryAllocation(
            byteCount: Int(CC_SHA1_DIGEST_LENGTH), alignment: 1
        ) { mac in
            CCHmacFinal(&authenticator, mac.baseAddress)
            var difference: UInt8 = 0
            for offset in 0..<tagLength {
                difference |= mac[offset] ^ packet[authenticatedEnd + offset]
            }
            return difference == 0
        }
    }

    private func decryptPacket(
        _ packet: UnsafeRawBufferPointer,
        payloadOffset: Int,
        encryptedEnd: Int,
        ssrc: UInt32,
        packetIndex: UInt64
    ) throws -> Data {
        let payloadCount = encryptedEnd - payloadOffset
        // The header goes over as it is; the payload is written over with
        // what it deciphers to.
        var output = Data(bytes: packet.baseAddress!, count: encryptedEnd)
        guard payloadCount > 0 else { return output }

        guard let cryptor else {
            throw VNCProtocolError.ioError("AES-CTR context is unavailable")
        }
        // AES-CM is AES-CTR with a big-endian counter whose low 16 bits are the
        // per-block counter. RTP payloads are well under 2^16 blocks, so a
        // single hardware AES-CTR pass (initial counter = block 0) produces the
        // same keystream as stepping the counter block by block — but with one
        // CommonCrypto call instead of ~90, which matters at thousands of
        // packets per second.
        let resetStatus = withFirstCounterBlock(ssrc: ssrc, packetIndex: packetIndex) { iv in
            CCCryptorReset(cryptor, iv.baseAddress)
        }
        guard resetStatus == kCCSuccess else {
            throw VNCProtocolError.ioError("AES-CTR reset failed: \(resetStatus)")
        }

        var moved = 0
        let updateStatus = output.withUnsafeMutableBytes { outPtr in
            CCCryptorUpdate(
                cryptor,
                packet.baseAddress?.advanced(by: payloadOffset),
                payloadCount,
                outPtr.baseAddress?.advanced(by: payloadOffset),
                payloadCount,
                &moved)
        }
        guard updateStatus == kCCSuccess, moved == payloadCount else {
            throw VNCProtocolError.ioError("AES-CTR update failed: \(updateStatus)")
        }
        return output
    }

    private static func makeCryptor(key: Data) throws -> CCCryptorRef {
        let zeroIV = [UInt8](repeating: 0, count: kCCBlockSizeAES128)
        var cryptorRef: CCCryptorRef?
        let status = zeroIV.withUnsafeBytes { ivPtr in
            key.withUnsafeBytes { keyPtr in
                CCCryptorCreateWithMode(
                    CCOperation(kCCEncrypt), CCMode(kCCModeCTR), CCAlgorithm(kCCAlgorithmAES),
                    CCPadding(ccNoPadding), ivPtr.baseAddress, keyPtr.baseAddress, key.count,
                    nil, 0, 0, CCModeOptions(kCCModeOptionCTR_BE), &cryptorRef)
            }
        }
        guard status == kCCSuccess, let cryptorRef else {
            throw VNCProtocolError.ioError("AES-CTR init failed: \(status)")
        }
        return cryptorRef
    }

    /// The counter the cipher starts a packet from: the session's salt with
    /// the source and the packet's index folded in, and the number of the
    /// block, which is nought for the first, in the last two bytes.
    private func withFirstCounterBlock<Result>(
        ssrc: UInt32,
        packetIndex: UInt64,
        _ body: (UnsafeRawBufferPointer) -> Result
    ) -> Result {
        withUnsafeTemporaryAllocation(
            byteCount: kCCBlockSizeAES128, alignment: 1
        ) { block in
            block.initializeMemory(as: UInt8.self, repeating: 0)
            block.copyBytes(from: saltKey)

            block[4] ^= UInt8(truncatingIfNeeded: ssrc >> 24)
            block[5] ^= UInt8(truncatingIfNeeded: ssrc >> 16)
            block[6] ^= UInt8(truncatingIfNeeded: ssrc >> 8)
            block[7] ^= UInt8(truncatingIfNeeded: ssrc)

            block[8] ^= UInt8(truncatingIfNeeded: packetIndex >> 40)
            block[9] ^= UInt8(truncatingIfNeeded: packetIndex >> 32)
            block[10] ^= UInt8(truncatingIfNeeded: packetIndex >> 24)
            block[11] ^= UInt8(truncatingIfNeeded: packetIndex >> 16)
            block[12] ^= UInt8(truncatingIfNeeded: packetIndex >> 8)
            block[13] ^= UInt8(truncatingIfNeeded: packetIndex)

            return body(UnsafeRawBufferPointer(block))
        }
    }

    private func estimatedROC(for sequence: UInt16, state: SSRCState) -> UInt32 {
        guard let highestSequence = state.highestSequence else { return state.roc }
        // RFC 3711 Appendix A ROC guess. Use signed arithmetic so the
        // wraparound comparisons never underflow UInt32.
        let maxSeq = Int64(highestSequence)
        let seq = Int64(sequence)
        let roc = Int64(state.roc)
        if maxSeq < 0x8000 {
            if seq - maxSeq > 0x8000, roc > 0 {
                return UInt32(roc - 1)
            }
            return state.roc
        }
        if maxSeq - seq > 0x8000 {
            return UInt32(min(roc + 1, Int64(UInt32.max)))
        }
        return state.roc
    }

    /// RFC 3711, 3.3.1. A packet from after the numbers started again moves
    /// both the count and the highest number on, wherever in the numbers it
    /// is: after a gap neither side of the start need be close to it.
    private func updateState(_ state: inout SSRCState, sequence: UInt16, roc: UInt32) {
        guard let highest = state.highestSequence, roc == state.roc else {
            if state.highestSequence == nil || roc > state.roc {
                state.roc = roc
                state.highestSequence = sequence
            }
            return
        }
        if sequence > highest {
            state.highestSequence = sequence
        }
    }

    private static func payloadOffset(in packet: UnsafeRawBufferPointer) throws -> Int {
        let csrcCount = Int(packet[0] & 0x0f)
        let hasExtension = (packet[0] & 0x10) != 0
        var offset = 12 + csrcCount * 4
        guard offset <= packet.count else {
            throw VNCProtocolError.protocolViolation("RTP CSRC header exceeds packet length")
        }

        if hasExtension {
            guard offset + 4 <= packet.count else {
                throw VNCProtocolError.protocolViolation("RTP extension header exceeds packet length")
            }
            let extensionLength = Int(UInt16(packet[offset + 2]) << 8 | UInt16(packet[offset + 3]))
            offset += 4 + extensionLength * 4
            guard offset <= packet.count else {
                throw VNCProtocolError.protocolViolation("RTP extension payload exceeds packet length")
            }
        }

        return offset
    }

    private static func deriveSessionKey(masterKey: Data, masterSalt: Data, label: UInt8, length: Int) throws -> Data {
        guard masterSalt.count == 14 else {
            throw VNCProtocolError.protocolViolation("SRTP master salt must be 14 bytes")
        }

        var input = Data(count: 16)
        input[7] = label
        for i in 0..<masterSalt.count {
            input[i] ^= masterSalt[masterSalt.startIndex + i]
        }

        var output = Data(capacity: length)
        var counter: UInt16 = 0
        while output.count < length {
            var block = input
            block[14] = UInt8((counter >> 8) & 0xff)
            block[15] = UInt8(counter & 0xff)
            output.append(try aesEncrypt(block: block, key: masterKey))
            counter &+= 1
        }
        return Data(output.prefix(length))
    }

    private static func aesEncrypt(block: Data, key: Data) throws -> Data {
        guard block.count == kCCBlockSizeAES128 else {
            throw VNCProtocolError.protocolViolation("AES block must be 16 bytes")
        }
        guard key.count == kCCKeySizeAES128 || key.count == kCCKeySizeAES256 else {
            throw VNCProtocolError.protocolViolation("AES key must be 16 or 32 bytes, got \(key.count)")
        }

        var output = Data(count: kCCBlockSizeAES128)
        let outputCapacity = output.count
        var outputLength = 0
        let status = output.withUnsafeMutableBytes { outputPtr in
            key.withUnsafeBytes { keyPtr in
                block.withUnsafeBytes { blockPtr in
                    CCCrypt(
                        CCOperation(kCCEncrypt),
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionECBMode),
                        keyPtr.baseAddress,
                        key.count,
                        nil,
                        blockPtr.baseAddress,
                        block.count,
                        outputPtr.baseAddress,
                        outputCapacity,
                        &outputLength
                    )
                }
            }
        }
        guard status == kCCSuccess, outputLength == kCCBlockSizeAES128 else {
            throw VNCProtocolError.ioError("AES block encrypt failed: \(status)")
        }
        return output
    }
}
