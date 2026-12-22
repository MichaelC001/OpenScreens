import Foundation

/// Which pictures of an HEVC stream the decoder has, read off the stream.
///
/// A Mac sends its screen as one chain of pictures, each made from the one
/// or two before it. It does not send a lost packet again, and it does not
/// answer a request for a key frame: it heals a picture by refreshing it bit
/// by bit. A packet lost is a picture lost, and every picture after it is
/// made from one the decoder never had.
///
/// A software decoder takes that in its stride. A hardware decoder, which is
/// what every Mac, iPhone and iPad decodes with, fails the next picture and
/// makes nothing more until a key frame, which never comes: one packet lost
/// on Wi-Fi was a screen that never moved again.
///
/// So the tracker reads each picture's slice header, works out the pictures
/// it is made from, and says whether the decoder has them. When some never
/// came, ``HEVCStandInPictureWriter`` makes pictures to stand in for them,
/// the picture before again, and the decoder goes on as if they had come.
struct HEVCReferenceTracker {
    enum Verdict: Equatable {
        /// The decoder has every picture this one is made from, or it is made
        /// from none.
        case decodable
        /// It is made from a picture the decoder does not have.
        case missingReference
        /// The tracker cannot tell: no random access point was read since it
        /// was reset, or a header could not be read. The decoder judges.
        case unknown
    }

    /// One picture, read and judged.
    struct Picture: Equatable {
        let order: Int
        let pictureParameterSetID: UInt32
        let isIntraRandomAccessPoint: Bool
        let verdict: Verdict
        /// The pictures it is made from, by picture order count.
        let references: [Int]
        /// The pictures the stream keeps after it, by picture order count:
        /// those it lists, made from or not.
        let kept: Set<Int>
    }

    /// A picture to make before a picture can be given to the decoder, and
    /// the pictures it keeps.
    struct StandIn: Equatable {
        let order: Int
        let keeping: [Int]
    }

    /// Pictures stood in for in one go, at most: four seconds of a stream at
    /// sixty a second. A longer gap is an outage, not a loss.
    static let maximumStandIns = 240

    private(set) var sequenceParameters: [UInt32: HEVCSequenceParameters] = [:]
    private(set) var pictureParameters: [UInt32: HEVCPictureParameters] = [:]
    /// The picture order count of the last picture with temporal id zero
    /// that later pictures count theirs from (8.3.1).
    private var previousTemporalZeroOrder: Int?
    /// The pictures the decoder has that later pictures may still be made
    /// from, by picture order count: given to it and not yet let go of by the
    /// stream. Pictures stood in for count.
    private(set) var availablePictures: Set<Int> = []
    /// The last picture given to the decoder, made or stood in for.
    private(set) var lastGivenOrder: Int?
    /// Whether every picture since the last random access point was read.
    /// Until one comes, and after a header that could not be read, nothing
    /// is known of what a picture is made from, and nothing is judged.
    private(set) var isSynchronized = false

    /// Forgets every picture, as a new decoder has none. Pictures are judged
    /// again from the next random access point.
    mutating func reset() {
        previousTemporalZeroOrder = nil
        availablePictures.removeAll()
        lastGivenOrder = nil
        isSynchronized = false
    }

    mutating func noteSequenceParameters(_ nalUnit: Data) {
        guard let parameters = try? HEVCSequenceParameters(nalUnit: nalUnit) else { return }
        sequenceParameters[parameters.id] = parameters
    }

    mutating func notePictureParameters(_ nalUnit: Data) {
        guard let parameters = try? HEVCPictureParameters(nalUnit: nalUnit) else { return }
        pictureParameters[parameters.id] = parameters
    }

    /// Reads and judges the picture whose first slice is `firstSlice`.
    ///
    /// Every picture of the stream comes through here, in decoding order,
    /// with ``noteGiven(_:)`` or ``noteWithheld(_:)`` after it: pictures move
    /// the count of picture order on, and say which pictures the stream lets
    /// go of, whether or not they are decoded.
    mutating func examine(firstSlice: Data) -> Picture? {
        guard firstSlice.count >= 3 else { return nil }
        let base = firstSlice.startIndex
        let type = (firstSlice[base] >> 1) & 0x3f
        let temporalID = Int(firstSlice[base + 1] & 0x07) - 1
        guard type <= 31 else { return nil }
        let header: HEVCSliceReferences
        do {
            header = try HEVCSliceReferences(
                nalUnit: firstSlice,
                sequenceParameters: sequenceParameters,
                pictureParameters: pictureParameters)
        } catch {
            // Nothing can be said of this picture or of the ones made from
            // it, until a random access point.
            reset()
            return nil
        }

        let isIRAP = (16...23).contains(type)
        let isIDR = type == 19 || type == 20
        let maximumLSB = 1 << header.log2MaximumOrderLSB
        let order: Int
        if isIDR {
            order = 0
        } else if isIRAP && previousTemporalZeroOrder == nil {
            order = Int(header.orderLSB)
        } else {
            let previous = previousTemporalZeroOrder ?? 0
            let previousLSB = Self.lowBits(of: previous, modulo: maximumLSB)
            let previousMSB = previous - previousLSB
            let lsb = Int(header.orderLSB)
            let msb: Int
            if lsb < previousLSB && previousLSB - lsb >= maximumLSB / 2 {
                msb = previousMSB + maximumLSB
            } else if lsb > previousLSB && lsb - previousLSB > maximumLSB / 2 {
                msb = previousMSB - maximumLSB
            } else {
                msb = previousMSB
            }
            order = msb + lsb
        }
        // Sub-layer non-reference, RADL and RASL pictures do not anchor the
        // count.
        let isSubLayerNonReference = type <= 14 && type % 2 == 0
        if temporalID == 0 && !(6...9).contains(type) && !isSubLayerNonReference {
            previousTemporalZeroOrder = order
        }
        if isIDR {
            availablePictures.removeAll()
            lastGivenOrder = nil
        }
        if isIRAP {
            isSynchronized = true
        }

        var kept: Set<Int> = []
        var references: [Int] = []
        var longTermUnresolved = false
        for entry in header.shortTerm.negative + header.shortTerm.positive {
            let reference = order + Int(entry.delta)
            kept.insert(reference)
            if entry.used { references.append(reference) }
        }
        var msbCycle = 0
        for (index, entry) in header.longTerm.enumerated() {
            if index == 0 || index == header.longTermFromSequenceCount {
                msbCycle = Int(entry.msbCycle ?? 0)
            } else {
                msbCycle += Int(entry.msbCycle ?? 0)
            }
            let reference: Int?
            if entry.msbCycle != nil {
                reference = order - msbCycle * maximumLSB - (Int(header.orderLSB) - Int(entry.orderLSB))
            } else {
                // Without its high bits, a long-term reference is the picture
                // kept whose low bits are these.
                reference = availablePictures
                    .filter { Self.lowBits(of: $0, modulo: maximumLSB) == Int(entry.orderLSB) }
                    .max()
            }
            guard let reference else {
                if entry.used { longTermUnresolved = true }
                continue
            }
            kept.insert(reference)
            if entry.used { references.append(reference) }
        }

        let verdict: Verdict
        if !isSynchronized {
            verdict = .unknown
        } else if isIRAP
            || (!longTermUnresolved && references.allSatisfy { availablePictures.contains($0) }) {
            verdict = .decodable
        } else {
            verdict = .missingReference
        }
        return Picture(
            order: order,
            pictureParameterSetID: header.pictureParameterSetID,
            isIntraRandomAccessPoint: isIRAP,
            verdict: verdict,
            references: references,
            kept: kept)
    }

    /// The pictures to stand in for before `picture` can be decoded: those
    /// between the last picture given to the decoder and it, which never
    /// came. Nil when standing in for them would not give the decoder every
    /// picture `picture` is made from, or when there are too many.
    func standIns(before picture: Picture) -> [StandIn]? {
        guard isSynchronized, picture.verdict == .missingReference,
              let lastGivenOrder, picture.order > lastGivenOrder + 1,
              picture.order - lastGivenOrder - 1 <= Self.maximumStandIns else { return nil }
        let capacity = sequenceParameters.values.map(\.maximumDecodedPictures).min() ?? 6
        var available = availablePictures
        var plan: [StandIn] = []
        for order in (lastGivenOrder + 1)..<picture.order {
            // Each is made from the picture before it, and keeps what the
            // decoder has, so that whatever comes next finds it there.
            let keeping = Array(available.filter { $0 < order }.sorted(by: >).prefix(max(1, capacity - 1)))
            guard keeping.first == order - 1 else { return nil }
            plan.append(StandIn(order: order, keeping: keeping))
            available = Set(keeping).union([order])
        }
        guard picture.references.allSatisfy({ available.contains($0) }) else { return nil }
        return plan
    }

    /// `picture` went to the decoder.
    mutating func noteGiven(_ picture: Picture) {
        availablePictures.formIntersection(picture.kept)
        availablePictures.insert(picture.order)
        lastGivenOrder = picture.order
    }

    /// `picture` did not go to the decoder. The stream lets go of what it
    /// does not list, all the same.
    mutating func noteWithheld(_ picture: Picture) {
        availablePictures.formIntersection(picture.kept)
    }

    /// A picture made by ``HEVCStandInPictureWriter`` went to the decoder.
    mutating func noteStandIn(_ standIn: StandIn) {
        availablePictures = Set(standIn.keeping).union([standIn.order])
        lastGivenOrder = standIn.order
    }

    static func lowBits(of order: Int, modulo: Int) -> Int {
        ((order % modulo) + modulo) % modulo
    }
}

enum HEVCParseError: Error {
    case truncated
    case malformed
    case missingParameterSets
}

/// The bits of an HEVC NAL unit's payload, with emulation prevention bytes
/// taken out.
struct HEVCBitReader {
    private let bytes: [UInt8]
    private var position = 0

    /// - Parameter limit: How many payload bytes to take out at most. A slice
    ///   header is at the start of a slice that can be large.
    init(nalUnit: Data, headerLength: Int = 2, limit: Int = .max) {
        var payload: [UInt8] = []
        payload.reserveCapacity(min(max(0, nalUnit.count - headerLength), min(limit, 4096)))
        var zeros = 0
        var index = nalUnit.startIndex + headerLength
        while index < nalUnit.endIndex, payload.count < limit {
            let byte = nalUnit[index]
            index += 1
            if zeros >= 2 && byte == 3 {
                zeros = 0
                continue
            }
            zeros = byte == 0 ? zeros + 1 : 0
            payload.append(byte)
        }
        bytes = payload
    }

    mutating func bit() throws -> UInt32 {
        guard position < bytes.count * 8 else { throw HEVCParseError.truncated }
        let value = (bytes[position >> 3] >> (7 - UInt8(position & 7))) & 1
        position += 1
        return UInt32(value)
    }

    mutating func flag() throws -> Bool {
        try bit() == 1
    }

    mutating func bits(_ count: Int) throws -> UInt32 {
        guard count <= 32 else { throw HEVCParseError.malformed }
        var value: UInt32 = 0
        for _ in 0..<count {
            value = value << 1 | (try bit())
        }
        return value
    }

    mutating func skip(_ count: Int) throws {
        guard count >= 0, position + count <= bytes.count * 8 else { throw HEVCParseError.truncated }
        position += count
    }

    /// An unsigned Exp-Golomb number.
    mutating func ue() throws -> UInt32 {
        var leadingZeros = 0
        while try bit() == 0 {
            leadingZeros += 1
            guard leadingZeros < 32 else { throw HEVCParseError.malformed }
        }
        guard leadingZeros > 0 else { return 0 }
        let rest = UInt64(try bits(leadingZeros))
        let value = (UInt64(1) << UInt64(leadingZeros)) - 1 + rest
        guard value <= UInt64(UInt32.max) else { throw HEVCParseError.malformed }
        return UInt32(value)
    }

    /// A signed Exp-Golomb number.
    mutating func se() throws -> Int32 {
        let code = Int64(try ue())
        return code & 1 == 1 ? Int32(clamping: (code + 1) / 2) : -Int32(clamping: code / 2)
    }
}

/// One short-term reference picture set (7.3.7, 7.4.8): the pictures before
/// and after a picture, by their distance in picture order, and whether the
/// picture is made from each or only keeps it.
struct HEVCShortTermReferenceSet: Equatable {
    struct Entry: Equatable {
        let delta: Int32
        let used: Bool
    }

    var negative: [Entry] = []
    var positive: [Entry] = []

    /// A distance in picture order, which is sent less one. The standard has
    /// them below 2^15 (7.4.8). The number they are sent as can hold 2^32,
    /// and is whatever the other computer put there.
    private static func distance(_ reader: inout HEVCBitReader) throws -> Int32 {
        let coded = try reader.ue()
        guard coded < 1 << 15 else { throw HEVCParseError.malformed }
        return Int32(coded) + 1
    }

    static func parse(
        index: Int,
        setCount: Int,
        previous sets: [HEVCShortTermReferenceSet],
        reader: inout HEVCBitReader
    ) throws -> HEVCShortTermReferenceSet {
        var predicted = false
        if index != 0 {
            predicted = try reader.flag()
        }
        guard predicted else {
            let negativeCount = try reader.ue()
            let positiveCount = try reader.ue()
            guard negativeCount <= 16, positiveCount <= 16 else { throw HEVCParseError.malformed }
            var set = HEVCShortTermReferenceSet()
            var order: Int32 = 0
            for _ in 0..<negativeCount {
                order -= try distance(&reader)
                set.negative.append(Entry(delta: order, used: try reader.flag()))
            }
            order = 0
            for _ in 0..<positiveCount {
                order += try distance(&reader)
                set.positive.append(Entry(delta: order, used: try reader.flag()))
            }
            return set
        }

        var deltaIndex = 1
        if index == setCount {
            deltaIndex = Int(try reader.ue()) + 1
        }
        let referenceIndex = index - deltaIndex
        guard sets.indices.contains(referenceIndex) else { throw HEVCParseError.malformed }
        let sign = try reader.bit()
        let magnitude = try distance(&reader)
        let deltaRPS = sign == 1 ? -magnitude : magnitude
        let reference = sets[referenceIndex]
        let count = reference.negative.count + reference.positive.count
        var usedByCurrent = [Bool](repeating: false, count: count + 1)
        var useDelta = [Bool](repeating: true, count: count + 1)
        for j in 0...count {
            usedByCurrent[j] = try reader.flag()
            if !usedByCurrent[j] {
                useDelta[j] = try reader.flag()
            }
        }
        // (7-61) and (7-62).
        let negativeCount = reference.negative.count
        var set = HEVCShortTermReferenceSet()
        for j in stride(from: reference.positive.count - 1, through: 0, by: -1) {
            let delta = reference.positive[j].delta + deltaRPS
            if delta < 0 && useDelta[negativeCount + j] {
                set.negative.append(Entry(delta: delta, used: usedByCurrent[negativeCount + j]))
            }
        }
        if deltaRPS < 0 && useDelta[count] {
            set.negative.append(Entry(delta: deltaRPS, used: usedByCurrent[count]))
        }
        for j in 0..<negativeCount {
            let delta = reference.negative[j].delta + deltaRPS
            if delta < 0 && useDelta[j] {
                set.negative.append(Entry(delta: delta, used: usedByCurrent[j]))
            }
        }
        for j in stride(from: negativeCount - 1, through: 0, by: -1) {
            let delta = reference.negative[j].delta + deltaRPS
            if delta > 0 && useDelta[j] {
                set.positive.append(Entry(delta: delta, used: usedByCurrent[j]))
            }
        }
        if deltaRPS > 0 && useDelta[count] {
            set.positive.append(Entry(delta: deltaRPS, used: usedByCurrent[count]))
        }
        for j in 0..<reference.positive.count {
            let delta = reference.positive[j].delta + deltaRPS
            if delta > 0 && useDelta[negativeCount + j] {
                set.positive.append(Entry(delta: delta, used: usedByCurrent[negativeCount + j]))
            }
        }
        return set
    }
}

/// What the reader and the writer of slice headers need from a sequence
/// parameter set (7.3.2.2). Everything after the long-term reference
/// pictures is left unread.
struct HEVCSequenceParameters: Equatable {
    let id: UInt32
    let profile: UInt32
    let chromaFormat: UInt32
    let separateColourPlanes: Bool
    let width: Int
    let height: Int
    let log2MaximumOrderLSB: Int
    /// How many pictures the decoder keeps, the one being made included.
    let maximumDecodedPictures: Int
    let log2MinimumCodingBlock: Int
    let log2CodingTreeBlock: Int
    let sampleAdaptiveOffset: Bool
    let shortTermSets: [HEVCShortTermReferenceSet]
    let longTermReferencesPresent: Bool
    let longTermOrderLSBs: [UInt32]
    let longTermUsed: [Bool]
    let temporalMotionVectorPrediction: Bool

    /// The most samples a picture has at the highest level the standard sets
    /// limits for, 7.2, and the longest side one of those has (A.4.1). A
    /// stand-in for a picture is made block by block, so what a stream says
    /// its size is has to be a size.
    private static let maximumSamples = 142_606_336
    private static let maximumSide = 33_776

    /// Chroma as the slice header and slice data see it: none with separate
    /// colour planes.
    var chromaArrayType: UInt32 { separateColourPlanes ? 0 : chromaFormat }

    init(nalUnit: Data) throws {
        var reader = HEVCBitReader(nalUnit: nalUnit)
        try reader.skip(4)  // sps_video_parameter_set_id
        let maximumSubLayersMinus1 = Int(try reader.bits(3))
        try reader.skip(1)  // sps_temporal_id_nesting_flag
        profile = try Self.readProfileTierLevel(&reader, maximumSubLayersMinus1: maximumSubLayersMinus1)
        id = try reader.ue()
        chromaFormat = try reader.ue()
        guard chromaFormat <= 3 else { throw HEVCParseError.malformed }
        separateColourPlanes = chromaFormat == 3 ? try reader.flag() : false
        width = Int(try reader.ue())
        height = Int(try reader.ue())
        if try reader.flag() {  // conformance_window_flag
            for _ in 0..<4 { _ = try reader.ue() }
        }
        _ = try reader.ue()  // bit_depth_luma_minus8
        _ = try reader.ue()  // bit_depth_chroma_minus8
        let log2LSB = Int(try reader.ue()) + 4
        guard (4...16).contains(log2LSB) else { throw HEVCParseError.malformed }
        log2MaximumOrderLSB = log2LSB
        let orderingForAllSubLayers = try reader.flag()
        var decodedPictures = 1
        for _ in (orderingForAllSubLayers ? 0 : maximumSubLayersMinus1)...maximumSubLayersMinus1 {
            decodedPictures = Int(try reader.ue()) + 1
            _ = try reader.ue()  // sps_max_num_reorder_pics
            _ = try reader.ue()  // sps_max_latency_increase_plus1
        }
        guard (1...16).contains(decodedPictures) else { throw HEVCParseError.malformed }
        maximumDecodedPictures = decodedPictures
        log2MinimumCodingBlock = Int(try reader.ue()) + 3
        log2CodingTreeBlock = log2MinimumCodingBlock + Int(try reader.ue())
        guard (3...6).contains(log2MinimumCodingBlock), (4...6).contains(log2CodingTreeBlock),
              (1...Self.maximumSide).contains(width), (1...Self.maximumSide).contains(height),
              width * height <= Self.maximumSamples,
              width % (1 << log2MinimumCodingBlock) == 0,
              height % (1 << log2MinimumCodingBlock) == 0 else { throw HEVCParseError.malformed }
        for _ in 0..<4 { _ = try reader.ue() }  // transform sizes and depths
        if try reader.flag() {  // scaling_list_enabled_flag
            if try reader.flag() {  // sps_scaling_list_data_present_flag
                try HEVCScalingList.skip(&reader)
            }
        }
        try reader.skip(1)  // amp_enabled_flag
        sampleAdaptiveOffset = try reader.flag()
        if try reader.flag() {  // pcm_enabled_flag
            try reader.skip(8)
            _ = try reader.ue(); _ = try reader.ue()
            try reader.skip(1)
        }
        let setCount = Int(try reader.ue())
        guard setCount <= 64 else { throw HEVCParseError.malformed }
        var sets: [HEVCShortTermReferenceSet] = []
        for index in 0..<setCount {
            sets.append(try HEVCShortTermReferenceSet.parse(
                index: index, setCount: setCount, previous: sets, reader: &reader))
        }
        shortTermSets = sets
        longTermReferencesPresent = try reader.flag()
        var lsbs: [UInt32] = []
        var used: [Bool] = []
        if longTermReferencesPresent {
            let count = Int(try reader.ue())
            guard count <= 32 else { throw HEVCParseError.malformed }
            for _ in 0..<count {
                lsbs.append(try reader.bits(log2LSB))
                used.append(try reader.flag())
            }
        }
        longTermOrderLSBs = lsbs
        longTermUsed = used
        temporalMotionVectorPrediction = try reader.flag()
    }

    /// Reads profile_tier_level( 1, maximumSubLayersMinus1 ) and answers
    /// general_profile_idc.
    private static func readProfileTierLevel(
        _ reader: inout HEVCBitReader,
        maximumSubLayersMinus1: Int
    ) throws -> UInt32 {
        try reader.skip(3)  // general_profile_space, general_tier_flag
        let profile = try reader.bits(5)
        try reader.skip(88)  // compatibility and constraint flags, general_level_idc
        var profilePresent: [Bool] = []
        var levelPresent: [Bool] = []
        for _ in 0..<maximumSubLayersMinus1 {
            profilePresent.append(try reader.flag())
            levelPresent.append(try reader.flag())
        }
        if maximumSubLayersMinus1 > 0 {
            try reader.skip(2 * (8 - maximumSubLayersMinus1))
        }
        for index in 0..<maximumSubLayersMinus1 {
            if profilePresent[index] { try reader.skip(88) }
            if levelPresent[index] { try reader.skip(8) }
        }
        return profile
    }
}

enum HEVCScalingList {
    /// Reads past scaling_list_data( ) (7.3.4).
    static func skip(_ reader: inout HEVCBitReader) throws {
        for size in 0..<4 {
            var matrix = 0
            while matrix < 6 {
                if try reader.flag() {
                    let coefficients = min(64, 1 << (4 + (size << 1)))
                    if size > 1 { _ = try reader.se() }
                    for _ in 0..<coefficients { _ = try reader.se() }
                } else {
                    _ = try reader.ue()
                }
                matrix += size == 3 ? 3 : 1
            }
        }
    }
}

/// What the reader and the writer of slice headers need from a picture
/// parameter set (7.3.2.3), with its range extension.
struct HEVCPictureParameters: Equatable {
    let id: UInt32
    let sequenceID: UInt32
    let outputFlagPresent: Bool
    let extraSliceHeaderBits: Int
    let cabacInitPresent: Bool
    let defaultActiveReferences: Int
    let initialQP: Int
    let weightedPrediction: Bool
    let transquantBypass: Bool
    let tiles: Bool
    let entropyCodingSync: Bool
    let loopFilterAcrossSlices: Bool
    let deblockingOverride: Bool
    let deblockingDisabled: Bool
    let sliceChromaQPOffsetsPresent: Bool
    let listsModificationPresent: Bool
    let sliceHeaderExtensionPresent: Bool
    let chromaQPOffsetList: Bool
    /// Multilayer, 3D or screen content coding extensions, which change the
    /// slice header in ways nothing here writes.
    let otherExtensions: Bool

    init(nalUnit: Data) throws {
        var reader = HEVCBitReader(nalUnit: nalUnit)
        id = try reader.ue()
        sequenceID = try reader.ue()
        try reader.skip(1)  // dependent_slice_segments_enabled_flag
        outputFlagPresent = try reader.flag()
        extraSliceHeaderBits = Int(try reader.bits(3))
        try reader.skip(1)  // sign_data_hiding_enabled_flag
        cabacInitPresent = try reader.flag()
        defaultActiveReferences = Int(try reader.ue()) + 1
        _ = try reader.ue()  // num_ref_idx_l1_default_active_minus1
        initialQP = 26 + Int(try reader.se())
        try reader.skip(1)  // constrained_intra_pred_flag
        let transformSkip = try reader.flag()
        if try reader.flag() {  // cu_qp_delta_enabled_flag
            _ = try reader.ue()
        }
        _ = try reader.se(); _ = try reader.se()  // pps_cb_qp_offset, pps_cr_qp_offset
        sliceChromaQPOffsetsPresent = try reader.flag()
        weightedPrediction = try reader.flag()
        try reader.skip(1)  // weighted_bipred_flag
        transquantBypass = try reader.flag()
        tiles = try reader.flag()
        entropyCodingSync = try reader.flag()
        if tiles {
            let columns = Int(try reader.ue()) + 1
            let rows = Int(try reader.ue()) + 1
            if !(try reader.flag()) {  // uniform_spacing_flag
                for _ in 0..<(columns - 1) { _ = try reader.ue() }
                for _ in 0..<(rows - 1) { _ = try reader.ue() }
            }
            try reader.skip(1)  // loop_filter_across_tiles_enabled_flag
        }
        loopFilterAcrossSlices = try reader.flag()
        var override = false
        var disabled = false
        if try reader.flag() {  // deblocking_filter_control_present_flag
            override = try reader.flag()
            disabled = try reader.flag()
            if !disabled {
                _ = try reader.se(); _ = try reader.se()
            }
        }
        deblockingOverride = override
        deblockingDisabled = disabled
        if try reader.flag() {  // pps_scaling_list_data_present_flag
            try HEVCScalingList.skip(&reader)
        }
        listsModificationPresent = try reader.flag()
        _ = try reader.ue()  // log2_parallel_merge_level_minus2
        sliceHeaderExtensionPresent = try reader.flag()
        var chromaQPOffsetList = false
        var otherExtensions = false
        if try reader.flag() {  // pps_extension_present_flag
            let range = try reader.flag()
            let multilayer = try reader.flag()
            let threeD = try reader.flag()
            let screenContent = try reader.flag()
            try reader.skip(4)
            otherExtensions = multilayer || threeD || screenContent
            if range {
                if transformSkip { _ = try reader.ue() }
                try reader.skip(1)  // cross_component_prediction_enabled_flag
                chromaQPOffsetList = try reader.flag()
            }
        }
        self.chromaQPOffsetList = chromaQPOffsetList
        self.otherExtensions = otherExtensions
    }
}

/// The reference pictures of the picture a first slice segment opens
/// (7.3.6.1).
struct HEVCSliceReferences: Equatable {
    struct LongTermEntry: Equatable {
        let orderLSB: UInt32
        let used: Bool
        let msbCycle: UInt32?
    }

    let pictureParameterSetID: UInt32
    let log2MaximumOrderLSB: Int
    let orderLSB: UInt32
    let shortTerm: HEVCShortTermReferenceSet
    let longTerm: [LongTermEntry]
    /// How many of `longTerm` come from the sequence parameter set's list.
    let longTermFromSequenceCount: Int

    init(
        nalUnit: Data,
        sequenceParameters: [UInt32: HEVCSequenceParameters],
        pictureParameters: [UInt32: HEVCPictureParameters]
    ) throws {
        let base = nalUnit.startIndex
        guard nalUnit.count >= 3 else { throw HEVCParseError.truncated }
        let type = (nalUnit[base] >> 1) & 0x3f
        var reader = HEVCBitReader(nalUnit: nalUnit, limit: 512)
        guard try reader.flag() else {
            // Not the first slice segment of a picture.
            throw HEVCParseError.malformed
        }
        if (16...23).contains(type) {
            try reader.skip(1)  // no_output_of_prior_pics_flag
        }
        pictureParameterSetID = try reader.ue()
        guard let picture = pictureParameters[pictureParameterSetID],
              let sequence = sequenceParameters[picture.sequenceID] else {
            throw HEVCParseError.missingParameterSets
        }
        log2MaximumOrderLSB = sequence.log2MaximumOrderLSB
        try reader.skip(picture.extraSliceHeaderBits)
        _ = try reader.ue()  // slice_type
        if picture.outputFlagPresent { try reader.skip(1) }
        if sequence.separateColourPlanes { try reader.skip(2) }
        guard type != 19 && type != 20 else {
            orderLSB = 0
            shortTerm = HEVCShortTermReferenceSet()
            longTerm = []
            longTermFromSequenceCount = 0
            return
        }
        orderLSB = try reader.bits(sequence.log2MaximumOrderLSB)
        if try reader.flag() {  // short_term_ref_pic_set_sps_flag
            var index = 0
            if sequence.shortTermSets.count > 1 {
                index = Int(try reader.bits(Self.ceilingLog2(sequence.shortTermSets.count)))
            }
            guard sequence.shortTermSets.indices.contains(index) else { throw HEVCParseError.malformed }
            shortTerm = sequence.shortTermSets[index]
        } else {
            shortTerm = try HEVCShortTermReferenceSet.parse(
                index: sequence.shortTermSets.count,
                setCount: sequence.shortTermSets.count,
                previous: sequence.shortTermSets,
                reader: &reader)
        }
        var entries: [LongTermEntry] = []
        var fromSequence = 0
        if sequence.longTermReferencesPresent {
            if !sequence.longTermOrderLSBs.isEmpty {
                fromSequence = Int(try reader.ue())
            }
            let fromSlice = Int(try reader.ue())
            guard fromSequence + fromSlice <= 32,
                  fromSequence <= sequence.longTermOrderLSBs.count else { throw HEVCParseError.malformed }
            for index in 0..<(fromSequence + fromSlice) {
                let lsb: UInt32
                let used: Bool
                if index < fromSequence {
                    var listIndex = 0
                    if sequence.longTermOrderLSBs.count > 1 {
                        listIndex = Int(try reader.bits(Self.ceilingLog2(sequence.longTermOrderLSBs.count)))
                    }
                    guard sequence.longTermOrderLSBs.indices.contains(listIndex) else {
                        throw HEVCParseError.malformed
                    }
                    lsb = sequence.longTermOrderLSBs[listIndex]
                    used = sequence.longTermUsed[listIndex]
                } else {
                    lsb = try reader.bits(sequence.log2MaximumOrderLSB)
                    used = try reader.flag()
                }
                let msbCycle: UInt32? = try reader.flag() ? try reader.ue() : nil
                entries.append(LongTermEntry(orderLSB: lsb, used: used, msbCycle: msbCycle))
            }
        }
        longTerm = entries
        longTermFromSequenceCount = fromSequence
    }

    static func ceilingLog2(_ value: Int) -> Int {
        var bits = 0
        while (1 << bits) < value { bits += 1 }
        return bits
    }
}
