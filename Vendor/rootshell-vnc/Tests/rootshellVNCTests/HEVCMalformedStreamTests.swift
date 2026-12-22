import XCTest
@testable import RFBRendering

/// Slice headers and parameter sets come from the other computer. Whatever is
/// in them, reading them says that they cannot be read and does not stop the
/// app.
final class HEVCMalformedStreamTests: XCTestCase {

    // MARK: - Reference picture sets

    /// A distance between pictures is below 2^15 in the standard, and an
    /// Exp-Golomb number holds up to 2^32. Larger ones did not fit where they
    /// were put, and the app stopped.
    func testADistanceBetweenPicturesPastTheStandardsLimitIsRefused() {
        for coded in [UInt32(1) << 15, UInt32(Int32.max) - 1, UInt32(Int32.max), UInt32.max - 1] {
            var before = HEVCBitWriter()
            before.ue(1); before.ue(0)          // one picture before, none after
            before.ue(coded); before.flag(true)
            XCTAssertThrowsError(try parse(before), "a picture \(coded) before")

            var after = HEVCBitWriter()
            after.ue(0); after.ue(1)            // none before, one after
            after.ue(coded); after.flag(true)
            XCTAssertThrowsError(try parse(after), "a picture \(coded) after")

            var predicted = HEVCBitWriter()
            predicted.flag(true)                // made from the set before
            predicted.flag(false)               // delta_rps_sign
            predicted.ue(coded)                 // abs_delta_rps_minus1
            predicted.flag(true); predicted.flag(true)
            XCTAssertThrowsError(
                try parse(predicted, index: 1, previous: [Self.onePictureBefore]),
                "a set \(coded) away from the one it is made from")
        }
    }

    /// Distances add up over a set. As many as there can be, each as large as
    /// it can be, are still read.
    func testTheLargestDistancesThereCanBeAreRead() throws {
        var bits = HEVCBitWriter()
        bits.ue(16); bits.ue(0)
        for _ in 0..<16 {
            bits.ue((1 << 15) - 1); bits.flag(true)
        }
        let set = try parse(bits)
        XCTAssertEqual(set.negative.count, 16)
        XCTAssertEqual(set.negative.last?.delta, -16 * (1 << 15))
    }

    // MARK: - Picture sizes

    func testAPictureLargerThanAnyLevelAllowsIsRefused() throws {
        // 8K, and two 6K displays side by side, are read.
        XCTAssertEqual(
            try HEVCSequenceParameters(nalUnit: Self.sequence(width: 7680, height: 4320)).width, 7680)
        XCTAssertEqual(
            try HEVCSequenceParameters(nalUnit: Self.sequence(width: 12_032, height: 3384)).width, 12_032)

        // A stand-in for a picture of such a size has a note kept for every
        // block of it.
        for (width, height) in [(UInt32.max - 7, UInt32.max - 7), (UInt32.max - 7, 64), (64, 1 << 20),
                                (32_768, 32_768)] as [(UInt32, UInt32)] {
            XCTAssertThrowsError(
                try HEVCSequenceParameters(nalUnit: Self.sequence(width: width, height: height)),
                "\(width) by \(height)")
        }
    }

    // MARK: - Anything at all

    /// Bytes that were never a parameter set or a slice, and a Mac's own with
    /// some of theirs changed.
    func testNoBytesStopTheReader() {
        var random = SeededGenerator(seed: 27)
        let sets = [
            "420101040800000300be08000003000099900035c400b42c40477229085cfe27e17f437ea1ff5411faa94dc303404020",
            "4401c072f05b24",
            "2801af1160b460140120118108100a210eaa6b854453f5b6b2c71f093d8dd88e84b03e83082401e8",
            "0201d00297441960b4a7398c642a689d96520c631946210842108421084210842108421085f94756",
        ].map(Self.bytes)
        for round in 0..<4_000 {
            var tracker = HEVCReferenceTracker()
            for original in sets {
                var bytes = original
                if round % 4 == 0 {
                    bytes = Data((0..<Int.random(in: 0...64, using: &random)).map { _ in
                        UInt8.random(in: .min ... .max, using: &random)
                    })
                } else {
                    for _ in 0..<Int.random(in: 1...6, using: &random) {
                        bytes[Int.random(in: 2..<bytes.count, using: &random)]
                            = UInt8.random(in: .min ... .max, using: &random)
                    }
                }
                tracker.noteSequenceParameters(bytes)
                tracker.notePictureParameters(bytes)
                guard let picture = tracker.examine(firstSlice: bytes) else { continue }
                _ = tracker.standIns(before: picture)
                tracker.noteGiven(picture)
            }
        }
    }

    // MARK: - Helpers

    private static let onePictureBefore: HEVCShortTermReferenceSet = {
        var set = HEVCShortTermReferenceSet()
        set.negative = [.init(delta: -1, used: true)]
        return set
    }()

    private func parse(
        _ bits: HEVCBitWriter, index: Int = 0, previous: [HEVCShortTermReferenceSet] = []
    ) throws -> HEVCShortTermReferenceSet {
        var bits = bits
        bits.alignWithOne()
        var reader = HEVCBitReader(
            nalUnit: HEVCStandInPictureWriter.escaped(bits.bytes), headerLength: 0)
        return try HEVCShortTermReferenceSet.parse(
            index: index, setCount: index + 1, previous: previous, reader: &reader)
    }

    /// A sequence parameter set of the Main profile, with nothing in it but
    /// what has to be.
    private static func sequence(width: UInt32, height: UInt32) -> Data {
        var bits = HEVCBitWriter()
        bits.bits(0, count: 4)              // sps_video_parameter_set_id
        bits.bits(0, count: 3)              // sps_max_sub_layers_minus1
        bits.flag(true)                     // sps_temporal_id_nesting_flag
        bits.bits(1, count: 8)              // general_profile_idc: Main
        for _ in 0..<11 { bits.bits(0, count: 8) }
        bits.ue(0)                          // sps_seq_parameter_set_id
        bits.ue(1)                          // chroma_format_idc: 4:2:0
        bits.ue(width)
        bits.ue(height)
        bits.flag(false)                    // conformance_window_flag
        bits.ue(0); bits.ue(0)              // bit depths
        bits.ue(4)                          // log2_max_pic_order_cnt_lsb_minus4
        bits.flag(true)                     // sps_sub_layer_ordering_info_present_flag
        bits.ue(4); bits.ue(0); bits.ue(0)
        bits.ue(0); bits.ue(2)              // coding blocks of 8, trees of 32
        for _ in 0..<4 { bits.ue(0) }       // transform sizes and depths
        for _ in 0..<4 { bits.flag(false) } // scaling lists, amp, sao, pcm
        bits.ue(0)                          // num_short_term_ref_pic_sets
        bits.flag(false)                    // long_term_ref_pics_present_flag
        bits.flag(false)                    // sps_temporal_mvp_enabled_flag
        bits.alignWithOne()
        return Data([0x42, 0x01]) + HEVCStandInPictureWriter.escaped(bits.bytes)
    }

    private static func bytes(_ hexadecimal: String) -> Data {
        var data = Data()
        var index = hexadecimal.startIndex
        while index < hexadecimal.endIndex {
            let next = hexadecimal.index(index, offsetBy: 2)
            data.append(UInt8(hexadecimal[index..<next], radix: 16) ?? 0)
            index = next
        }
        return data
    }
}

/// The same numbers every time, so that a failure comes back.
private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9e37_79b9_7f4a_7c15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xbf58_476d_1ce4_e5b9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94d0_49bb_1331_11eb
        return mixed ^ (mixed >> 31)
    }
}
