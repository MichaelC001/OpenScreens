import Foundation

/// Makes an HEVC picture that stands in for one that never came: the picture
/// before it, again.
///
/// It is a P slice in which every coding unit is skipped with no motion,
/// so the decoder copies the picture it is made from. Given to the decoder
/// in the place of a lost picture, under that picture's number, it lets the
/// pictures made from the lost one be decoded: what changed in the lost
/// picture is missing from them until the sender refreshes it, where without
/// it a hardware decoder makes nothing at all.
///
/// It writes only what it knows how to: a stream with separate colour
/// planes, long-term references, tiles or extensions other than the range
/// extension gets no writer.
struct HEVCStandInPictureWriter {
    private let sequence: HEVCSequenceParameters
    private let picture: HEVCPictureParameters
    private let codingTreeBlockColumns: Int
    private let codingTreeBlockRows: Int

    init?(sequence: HEVCSequenceParameters, picture: HEVCPictureParameters) {
        guard picture.sequenceID == sequence.id,
              // Main, Main 10, Main Still Picture and the range extensions.
              (1...4).contains(sequence.profile),
              !sequence.separateColourPlanes,
              !sequence.longTermReferencesPresent,
              !picture.tiles,
              !picture.otherExtensions else { return nil }
        self.sequence = sequence
        self.picture = picture
        let blockSize = 1 << sequence.log2CodingTreeBlock
        codingTreeBlockColumns = (sequence.width + blockSize - 1) / blockSize
        codingTreeBlockRows = (sequence.height + blockSize - 1) / blockSize
    }

    /// The NAL unit of a picture with picture order count `order`, made from
    /// the first picture of `keeping` and keeping all of them for the
    /// pictures that come after it. `keeping` is in decreasing order and
    /// every picture in it comes before `order`.
    func makePicture(order: Int, keeping: [Int]) -> Data? {
        guard let reference = keeping.first, reference < order,
              keeping.count < sequence.maximumDecodedPictures,
              zip(keeping, keeping.dropFirst()).allSatisfy({ $0 > $1 }) else { return nil }

        // The slice data, one substream for each row of coding tree blocks
        // when rows are decoded in parallel.
        let substreams = sliceData()
        let escapedSubstreams = substreams.map(Self.escaped)

        var header = HEVCBitWriter()
        header.flag(true)  // first_slice_segment_in_pic_flag
        header.ue(picture.id)  // slice_pic_parameter_set_id
        header.bits(0, count: picture.extraSliceHeaderBits)  // slice_reserved_flag
        header.ue(1)  // slice_type: P
        if picture.outputFlagPresent { header.flag(true) }  // pic_output_flag
        header.bits(UInt32(HEVCReferenceTracker.lowBits(
            of: order, modulo: 1 << sequence.log2MaximumOrderLSB)),
            count: sequence.log2MaximumOrderLSB)
        // The reference picture set, written out here: inter-RPS prediction
        // off, every picture kept before this one, made from the nearest.
        header.flag(false)  // short_term_ref_pic_set_sps_flag
        if !sequence.shortTermSets.isEmpty {
            header.flag(false)  // inter_ref_pic_set_prediction_flag
        }
        header.ue(UInt32(keeping.count))  // num_negative_pics
        header.ue(0)  // num_positive_pics
        var previous = order
        for (index, kept) in keeping.enumerated() {
            header.ue(UInt32(previous - kept - 1))  // delta_poc_s0_minus1
            header.flag(index == 0)  // used_by_curr_pic_s0_flag
            previous = kept
        }
        if sequence.temporalMotionVectorPrediction {
            // Off, so that no motion comes from the picture before: the
            // copy is exact.
            header.flag(false)  // slice_temporal_mvp_enabled_flag
        }
        if sequence.sampleAdaptiveOffset {
            header.flag(false)  // slice_sao_luma_flag
            if sequence.chromaArrayType != 0 {
                header.flag(false)  // slice_sao_chroma_flag
            }
        }
        if picture.defaultActiveReferences != 1 {
            header.flag(true)  // num_ref_idx_active_override_flag
            header.ue(0)  // num_ref_idx_l0_active_minus1
        } else {
            header.flag(false)
        }
        // One picture made from: no list modification is written.
        if picture.cabacInitPresent {
            header.flag(false)  // cabac_init_flag
        }
        if picture.weightedPrediction {
            // pred_weight_table( ), which a P slice has to have when the
            // stream weighs its predictions. It says that this one is not
            // weighed, and the copy stays exact.
            let hasChroma = sequence.chromaArrayType != 0
            header.ue(0)  // luma_log2_weight_denom
            if hasChroma { header.se(0) }  // delta_chroma_log2_weight_denom
            header.flag(false)  // luma_weight_l0_flag
            if hasChroma { header.flag(false) }  // chroma_weight_l0_flag
        }
        header.ue(4)  // five_minus_max_num_merge_cand: one candidate, no merge_idx
        header.se(0)  // slice_qp_delta
        if picture.sliceChromaQPOffsetsPresent {
            header.se(0); header.se(0)
        }
        if picture.chromaQPOffsetList {
            header.flag(false)  // cu_chroma_qp_offset_enabled_flag
        }
        var deblockingDisabled = picture.deblockingDisabled
        if picture.deblockingOverride {
            header.flag(true)  // deblocking_filter_override_flag
            header.flag(true)  // slice_deblocking_filter_disabled_flag
            deblockingDisabled = true
        }
        if picture.loopFilterAcrossSlices && !deblockingDisabled {
            header.flag(false)  // slice_loop_filter_across_slices_enabled_flag
        }
        if picture.entropyCodingSync {
            let offsets = escapedSubstreams.dropLast().map { $0.count - 1 }
            header.ue(UInt32(offsets.count))  // num_entry_point_offsets
            if !offsets.isEmpty {
                let length = max(1, Self.bitLength(offsets.max() ?? 0))
                header.ue(UInt32(length - 1))  // offset_len_minus1
                for offset in offsets {
                    header.bits(UInt32(offset), count: length)  // entry_point_offset_minus1
                }
            }
        }
        if picture.sliceHeaderExtensionPresent {
            header.ue(0)  // slice_segment_header_extension_length
        }
        header.alignWithOne()  // byte_alignment( )

        // TRAIL_R, layer 0, temporal id 0. Every part ends in a byte that is
        // not zero, so each can be escaped on its own.
        var unit = Data([0x02, 0x01])
        unit.append(Self.escaped(header.bytes))
        for substream in escapedSubstreams {
            unit.append(substream)
        }
        return unit
    }

    // MARK: - Slice data

    /// The coded slice data, as one substream for each row of coding tree
    /// blocks with wavefront parallel processing, or as one.
    private func sliceData() -> [[UInt8]] {
        let minimumBlock = 1 << sequence.log2MinimumCodingBlock
        let gridColumns = sequence.width / minimumBlock
        var depths = [UInt8](repeating: 0, count: gridColumns * (sequence.height / minimumBlock))
        let quantizer = min(51, max(0, picture.initialQP))
        // initType 1: a P slice without cabac_init_flag.
        let initialContexts = CABACContexts(
            split: [107, 139, 126].map { CABACContext(initValue: $0, quantizer: quantizer) },
            skip: [197, 185, 201].map { CABACContext(initValue: $0, quantizer: quantizer) },
            transquantBypass: CABACContext(initValue: 154, quantizer: quantizer))
        var contexts = initialContexts
        var synchronized = initialContexts
        var substreams: [[UInt8]] = []
        var encoder = CABACEncoder()
        let sync = picture.entropyCodingSync

        for row in 0..<codingTreeBlockRows {
            if sync && row > 0 {
                // A row starts from the contexts the row above had after its
                // second block, or afresh when it has no second block.
                contexts = codingTreeBlockColumns > 1 ? synchronized : initialContexts
                encoder = CABACEncoder()
            }
            for column in 0..<codingTreeBlockColumns {
                let size = 1 << sequence.log2CodingTreeBlock
                encodeQuadtree(
                    x: column * size, y: row * size,
                    log2Size: sequence.log2CodingTreeBlock, depth: 0,
                    contexts: &contexts, encoder: &encoder,
                    depths: &depths, gridColumns: gridColumns)
                if sync && column == 1 {
                    synchronized = contexts
                }
                let isLast = row == codingTreeBlockRows - 1 && column == codingTreeBlockColumns - 1
                encoder.encodeTerminate(isLast)  // end_of_slice_segment_flag
                if isLast {
                    // The last bit flushed is rbsp_stop_one_bit.
                    encoder.alignWithZeros()
                    substreams.append(encoder.bytes)
                } else if sync && column == codingTreeBlockColumns - 1 {
                    encoder.encodeTerminate(true)  // end_of_subset_one_bit
                    // The last bit flushed is alignment_bit_equal_to_one.
                    encoder.alignWithZeros()
                    substreams.append(encoder.bytes)
                }
            }
        }
        return substreams
    }

    /// coding_quadtree( ) of a picture where every coding unit is as large as
    /// it can be and skipped.
    private func encodeQuadtree(
        x: Int, y: Int, log2Size: Int, depth: Int,
        contexts: inout CABACContexts, encoder: inout CABACEncoder,
        depths: inout [UInt8], gridColumns: Int
    ) {
        let size = 1 << log2Size
        let minimum = sequence.log2MinimumCodingBlock
        let split: Bool
        if x + size <= sequence.width && y + size <= sequence.height && log2Size > minimum {
            // split_cu_flag, from the depth of the blocks left and above.
            var increment = 0
            if x > 0, depths[(y >> minimum) * gridColumns + ((x - 1) >> minimum)] > depth { increment += 1 }
            if y > 0, depths[((y - 1) >> minimum) * gridColumns + (x >> minimum)] > depth { increment += 1 }
            encoder.encodeDecision(&contexts.split[increment], false)
            split = false
        } else {
            // A block over the edge of the picture splits without saying so.
            split = log2Size > minimum
        }
        if split {
            let half = size / 2
            for (dx, dy) in [(0, 0), (half, 0), (0, half), (half, half)]
            where x + dx < sequence.width && y + dy < sequence.height {
                encodeQuadtree(
                    x: x + dx, y: y + dy, log2Size: log2Size - 1, depth: depth + 1,
                    contexts: &contexts, encoder: &encoder,
                    depths: &depths, gridColumns: gridColumns)
            }
            return
        }
        // coding_unit( ): skipped, and with a single merge candidate there is
        // no merge_idx. Every unit before this one was skipped too, so the
        // context counts the neighbours that are there.
        if picture.transquantBypass {
            encoder.encodeDecision(&contexts.transquantBypass, false)
        }
        let increment = (x > 0 ? 1 : 0) + (y > 0 ? 1 : 0)
        encoder.encodeDecision(&contexts.skip[increment], true)
        let cells = size >> minimum
        for row in 0..<cells where y + row << minimum < sequence.height {
            for column in 0..<cells where x + column << minimum < sequence.width {
                depths[((y >> minimum) + row) * gridColumns + (x >> minimum) + column] = UInt8(depth)
            }
        }
    }

    // MARK: - Bytes

    /// `rbsp` with emulation prevention bytes put in (7.4.2).
    static func escaped(_ rbsp: [UInt8]) -> Data {
        var data = Data(capacity: rbsp.count + rbsp.count / 64 + 4)
        var zeros = 0
        for byte in rbsp {
            if zeros >= 2 && byte <= 3 {
                data.append(3)
                zeros = 0
            }
            data.append(byte)
            zeros = byte == 0 ? zeros + 1 : 0
        }
        return data
    }

    static func bitLength(_ value: Int) -> Int {
        var bits = 0
        while (1 << bits) <= value { bits += 1 }
        return bits
    }
}

/// Bits written most significant first.
struct HEVCBitWriter {
    private(set) var bytes: [UInt8] = []
    private var used = 8

    var isAligned: Bool { used == 8 }

    mutating func bit(_ value: Bool) {
        if used == 8 {
            bytes.append(0)
            used = 0
        }
        if value {
            bytes[bytes.count - 1] |= 0x80 >> UInt8(used)
        }
        used += 1
    }

    mutating func flag(_ value: Bool) {
        bit(value)
    }

    mutating func bits(_ value: UInt32, count: Int) {
        guard count > 0 else { return }
        for shift in stride(from: count - 1, through: 0, by: -1) {
            bit((value >> UInt32(shift)) & 1 == 1)
        }
    }

    mutating func ue(_ value: UInt32) {
        let coded = UInt64(value) + 1
        var length = 0
        while (UInt64(1) << UInt64(length + 1)) <= coded { length += 1 }
        bits(0, count: length)
        for shift in stride(from: length, through: 0, by: -1) {
            bit((coded >> UInt64(shift)) & 1 == 1)
        }
    }

    mutating func se(_ value: Int32) {
        ue(value > 0 ? UInt32(2 * Int64(value) - 1) : UInt32(-2 * Int64(value)))
    }

    /// A one, then zeros to the next byte.
    mutating func alignWithOne() {
        bit(true)
        alignWithZeros()
    }

    mutating func alignWithZeros() {
        while !isAligned { bit(false) }
    }
}

/// One CABAC context variable (9.3.2.2).
struct CABACContext: Equatable {
    var state: UInt8
    var mostProbable: Bool

    init(initValue: Int, quantizer: Int) {
        let slope = initValue >> 4
        let offset = initValue & 15
        let m = slope * 5 - 45
        let n = (offset << 3) - 16
        let preState = min(126, max(1, ((m * quantizer) >> 4) + n))
        mostProbable = preState > 63
        state = UInt8(mostProbable ? preState - 64 : 63 - preState)
    }
}

struct CABACContexts: Equatable {
    var split: [CABACContext]
    var skip: [CABACContext]
    var transquantBypass: CABACContext
}

/// The arithmetic encoder of 9.3.4.3, as the standard describes it.
struct CABACEncoder {
    private var writer = HEVCBitWriter()
    private var low: UInt32 = 0
    private var range: UInt32 = 510
    private var bitsOutstanding = 0
    private var isFirstBit = true

    var bytes: [UInt8] { writer.bytes }

    mutating func encodeDecision(_ context: inout CABACContext, _ bin: Bool) {
        let leastProbable = UInt32(Self.rangeTableLPS[Int(context.state)][Int((range >> 6) & 3)])
        range -= leastProbable
        if bin != context.mostProbable {
            low += range
            range = leastProbable
            if context.state == 0 {
                context.mostProbable.toggle()
            }
            context.state = Self.transitionLPS[Int(context.state)]
        } else if context.state < 62 {
            context.state += 1
        }
        renormalize()
    }

    mutating func encodeTerminate(_ bin: Bool) {
        range -= 2
        if bin {
            low += range
            flush()
        } else {
            renormalize()
        }
    }

    /// Writes zeros to the next byte, after a flush.
    mutating func alignWithZeros() {
        writer.alignWithZeros()
    }

    private mutating func flush() {
        range = 2
        renormalize()
        putBit((low >> 9) & 1 == 1)
        writer.bits(((low >> 7) & 3) | 1, count: 2)
    }

    private mutating func renormalize() {
        while range < 256 {
            if low < 256 {
                putBit(false)
            } else if low >= 512 {
                low -= 512
                putBit(true)
            } else {
                low -= 256
                bitsOutstanding += 1
            }
            range <<= 1
            low <<= 1
        }
    }

    private mutating func putBit(_ value: Bool) {
        if isFirstBit {
            isFirstBit = false
        } else {
            writer.bit(value)
        }
        while bitsOutstanding > 0 {
            writer.bit(!value)
            bitsOutstanding -= 1
        }
    }

    /// rangeTabLps (Table 9-52).
    static let rangeTableLPS: [[UInt8]] = [
        [128, 176, 208, 240], [128, 167, 197, 227], [128, 158, 187, 216], [123, 150, 178, 205],
        [116, 142, 169, 195], [111, 135, 160, 185], [105, 128, 152, 175], [100, 122, 144, 166],
        [95, 116, 137, 158], [90, 110, 130, 150], [85, 104, 123, 142], [81, 99, 117, 135],
        [77, 94, 111, 128], [73, 89, 105, 122], [69, 85, 100, 116], [66, 80, 95, 110],
        [62, 76, 90, 104], [59, 72, 86, 99], [56, 69, 81, 94], [53, 65, 77, 89],
        [51, 62, 73, 85], [48, 59, 69, 80], [46, 56, 66, 76], [43, 53, 63, 72],
        [41, 50, 59, 69], [39, 48, 56, 65], [37, 45, 54, 62], [35, 43, 51, 59],
        [33, 41, 48, 56], [32, 39, 46, 53], [30, 37, 43, 50], [29, 35, 41, 48],
        [27, 33, 39, 45], [26, 31, 37, 43], [24, 30, 35, 41], [23, 28, 33, 39],
        [22, 27, 32, 37], [21, 26, 30, 35], [20, 24, 29, 33], [19, 23, 27, 31],
        [18, 22, 26, 30], [17, 21, 25, 28], [16, 20, 23, 27], [15, 19, 22, 25],
        [14, 18, 21, 24], [14, 17, 20, 23], [13, 16, 19, 22], [12, 15, 18, 21],
        [12, 14, 17, 20], [11, 14, 16, 19], [11, 13, 15, 18], [10, 12, 15, 17],
        [10, 12, 14, 16], [9, 11, 13, 15], [9, 11, 12, 14], [8, 10, 12, 14],
        [8, 9, 11, 13], [7, 9, 11, 12], [7, 9, 10, 12], [7, 8, 10, 11],
        [6, 8, 9, 11], [6, 7, 9, 10], [6, 7, 8, 9], [2, 2, 2, 2],
    ]

    /// transIdxLps (Table 9-53).
    static let transitionLPS: [UInt8] = [
        0, 0, 1, 2, 2, 4, 4, 5, 6, 7, 8, 9, 9, 11, 11, 12,
        13, 13, 15, 15, 16, 16, 18, 18, 19, 19, 21, 21, 22, 22, 23, 24,
        24, 25, 26, 26, 27, 27, 28, 29, 29, 30, 30, 30, 31, 32, 32, 33,
        33, 33, 34, 34, 35, 35, 35, 36, 36, 36, 37, 37, 37, 38, 38, 63,
    ]
}
