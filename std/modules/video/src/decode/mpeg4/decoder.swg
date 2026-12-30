//! Format: MPEG-4 Part 2 (Simple and Advanced Simple Profile) decoder component.
//! Supported: Rectangular 8-bit 4:2:0 video object layers: I, P, B and GMC planes, half- and quarter-sample motion, four motion vectors a macroblock, unrestricted vectors, interlaced pictures, intra AC/DC prediction, data partitioning with reversible codes, and both the H.263 and MPEG quantisers.
//! Not supported: Static sprites, sprite brightness, scalability, reduced resolution, new prediction, complexity estimation, and arbitrary object shapes.
//! Role: This file owns decoder state, the macroblock layer, intra prediction, and picture reconstruction.
//
#global namespace Mpeg4
#global internal
#global #[Swag.StrictSafety]

using Core, Core.Errors, Pixel

// What a neighbour that is missing, or not intra, contributes to a prediction, clause 7.4.3.1.
const DefaultNeighbourDc = 1024_s32

// What a block outside the picture or the video packet predicts with: the default direct
// current and no coefficients, which predict nothing whatever its quantiser.
private const OutsideBlock = BlockState{dc: DefaultNeighbourDc}

// Derived macroblock types, clause 6.3.7. Five is the stuffing code, which carries no macroblock.
const TypeInter    = 0_u32
const TypeInterQ   = 1_u32
const TypeInter4V  = 2_u32
const TypeIntra    = 3_u32
const TypeIntraQ   = 4_u32
const TypeStuffing = 5_u32

// Bidirectional macroblock types, Table B.4, in the order their codes name them.
const TypeDirect       = 0_u32
const TypeInterpolated = 1_u32
const TypeBackward     = 2_u32
const TypeForward      = 3_u32

// What one block leaves behind for the blocks that predict from it.
struct BlockState
{
    dc:    s32         // The reconstructed direct current, before the transform.
    row:   [7] s16     // The first row of quantised coefficients, after prediction.
    col:   [7] s16     // The first column.
    quant: u8
    intra: bool
}

// What one macroblock leaves behind for the macroblocks that predict from it.
struct MacroblockState
{
    motion: Motion
    intra:  bool
    coded:  bool
}

// How the blocks of the macroblock being read are coded.
struct BlockMode
{
    pattern:    u32     // The blocks that carry coefficients, the first in the highest of six bits.
    intra:      bool
    acPred:     bool
    separateDc: bool     // The direct current has a code of its own, clause 6.3.5.
    fieldDct:   bool     // Each luminance block holds the lines of one field.
}

// What the first two partitions of a packet say about one macroblock, clause 6.2.5.3.
struct PartitionedMacroblock
{
    dc:    [6] s16     // The coded direct-current differences.
    mode:  BlockMode
    kind:  u32
    quant: u32
}

alias Mpeg4Stream = ReorderedStream!{Decoder}

// Decodes one MPEG-4 Part 2 elementary stream, one plane at a time.
#[Swag.NoCopy]
struct Decoder
{
    layer:          Layer
    habits:         EncoderHabits
    anchorOld:      Frame     // The older of the two planes a bidirectional one sits between.
    anchorNew:      Frame     // The last intra or predicted plane, which a predicted one refers to.
    current:        Frame
    blocks:         Array!{BlockState}     // Six per macroblock, in decoding order.
    macroblocks:    Array!{MacroblockState}
    coLocated:      Array!{MacroblockState}           // The macroblocks of `anchorNew`, for the direct mode.
    partitioned:    Array!{PartitionedMacroblock}     // The macroblocks of a partitioned plane.
    mode:           BlockMode
    quant:          u32
    packetStart:    u64     // The first macroblock of the packet being read.
    anchors:        u32     // How many anchors have been decoded, saturating at two.
    timeBase:       s64     // The stream clock, clause 6.3.5, in time-increment units.
    lastTimeBase:   s64
    anchorTime:     s64            // Stream time of the newer anchor.
    anchorSpan:     s64            // Stream time between the two anchors.
    planeSpan:      s64            // Stream time from the older anchor to this plane.
    fieldSpan:      s64            // Stream time a frame of two fields lasts, once a plane tells.
    forward:        [2] Vector     // The running vector predictors of a bidirectional plane, by field.
    backward:       [2] Vector
    sampleAt:       u64     // Where in the access unit the next plane is looked for.
    planesInSample: u32
    leadingB:       u64      // Pictures that need an anchor before the current decode point.
    pictureTime:    s64      // Stream time of the picture just produced.
    readsAnchor:    bool     // The plane read last, decoded or not, is one that others refer to.
    paddingOwed:    u32      // Padding planes a sample that carried two pictures still owes.
    showsCurrent:   bool     // The last plane decoded is in `current` rather than in an anchor.
}

impl Decoder
{
    // Reads the setup headers a container carries beside the stream.
    mtd configure(config: [..] const u8) fail
    {
        if not config.count
        {
            fail InvalidFormatError{"MPEG-4 track has no decoder configuration"}
        }

        discard try .readStartCodes(config, null)
        if not .layer.configured
        {
            fail InvalidFormatError{"MPEG-4 decoder configuration holds no video object layer"}
        }
    }

    // Takes the time resolution that the planes of `known` were found to use. A decode that starts at a later
    // plane relies on what the first ones showed.
    mtd takeResolution(known: *const Layer)
    {
        if known.statedResolution == .layer.timeResolution
        {
            .layer.statedResolution  = known.statedResolution
            .layer.timeResolution    = known.timeResolution
            .layer.timeIncrementBits = known.timeIncrementBits
        }
    }

    mtd const layout()->PictureLayout
    {
        return {{cast(s32, .layer.width), cast(s32, .layer.height), .layer.sampleAspectWidth, .layer.sampleAspectHeight}, .layer.lowDelay}
    }

    // Walks the start codes of one byte run from `from`, reading what each introduces.
    //
    // When `header` is given, a video object plane stops the walk and its header is read into it;
    // the answer is the bit its payload starts at, or -1 when the run holds no further plane.
    mtd readStartCodes(bytes: [..] const u8, header: maybe *PlaneHeader, from = 0_u64)->s64 fail
    {
        var at = nextStartCode(bytes, from)
        while at + 4 <= bytes.count
        {
            let code = cast(u32, bytes[at + 3])
            let body = at + 4
            if code == CodeVop
            {
                if not header
                {
                    return cast(s64, (body * 8))
                }

                if not .layer.configured
                {
                    fail InvalidFormatError{"MPEG-4 plane arrived before its layer"}
                }

                var reader = BitReader.create(bytes[body until bytes.count])
                try readPlaneHeader(ref .layer, ref reader, header)
                return cast(s64, (body * 8 + reader.bitPos))
            }

            if code >= 0x20 and code <= 0x2F
            {
                var reader = BitReader.create(bytes[body until bytes.count])
                try .layer.readVideoObjectLayer(ref reader)
            }

            if code == CodeGroupOfVop and header
            {
                var reader = BitReader.create(bytes[body until bytes.count])
                .readGroupTime(ref reader)
            }

            if code == CodeUserData
            {
                .habits.read(bytes[body until nextStartCode(bytes, body)])
            }

            at = nextStartCode(bytes, body)
        }

        return -1
    }

    // Starts reading one access unit.
    mtd beginSample()
    {
        .sampleAt       = 0
        .planesInSample = 0
        .readsAnchor    = false
    }

    // Reads planes of the access unit until one produces a picture, and says whether one did.
    //
    // A sample can carry more than one plane, so a caller asks again, handing the same bytes back
    // each time, until the answer is no.
    mtd nextPicture(bytes: [..] const u8)->bool fail
        where ends .anchorOld
        where ends .anchorNew
        where ends .current
        where ends .blocks
        where ends .coLocated
        where ends .macroblocks
        where ends .partitioned
    {
        for
        {
            .readsAnchor = false
            var header: PlaneHeader
            let bitAt = try .readStartCodes(bytes, ref header, .sampleAt)
            if bitAt < 0
            {
                return false
            }

            if not .layer.configured
            {
                fail InvalidFormatError{"MPEG-4 sample arrived before its video object layer"}
            }

            .sampleAt = (cast(u64, bitAt) + 7) / 8
            .allocate()
            let time = .readClock(ref header)

            if not header.coded
            {
                // A plane that codes nothing repeats the one before it, which is what a stream
                // says when nothing moved. A packed stream also writes one to pad the sample a
                // plane it stored early would have taken, and there it stands for nothing. The two
                // are told apart by counting: padding is owed only by a sample that gave up more
                // than one picture, so a debt is what a padding plane pays off, and a plane that
                // pays off no debt is a repeat.
                if .paddingOwed
                {
                    .paddingOwed -= 1
                    continue
                }

                if not .anchors
                {
                    continue
                }

                .pictureTime  = time
                .showsCurrent = false
                return true
            }

            if header.isForward() and not .anchors
            {
                continue
            }

            if header.codingType == VopBidirectional and .anchors < 2
            {
                if .anchors
                {
                    .leadingB += 1
                    .countCodedPlane()
                }

                continue
            }

            var reader = BitReader.create(bytes)
            reader.bitPos = cast(u64, bitAt)
            .readsAnchor  = header.codingType != VopBidirectional
            try .decodePlane(ref reader, ref header)
            .sampleAt    = (reader.bitPos + 7) / 8
            .pictureTime = time

            .countCodedPlane()

            if header.codingType == VopBidirectional
            {
                // A bidirectional plane is shown and forgotten: no plane refers back to it.
                .showsCurrent = true
                return true
            }

            // An intra or predicted plane becomes the newer anchor, and the newer becomes the older.
            .rotateAnchors()
            .showsCurrent = false
            return true
        }
    }

    private mtd countCodedPlane()
    {
        // A sample that gives up more than one picture takes the place of a later one, which
        // the stream pads out. A leading B-picture skipped after seeking still owes that padding.
        .planesInSample += 1
        if .planesInSample > 1
        {
            .paddingOwed += 1
        }
    }

    // Reads the time a group of planes states, clause 6.3.4: the next anchor counts its seconds from
    // there. Some encoders leave it at zero, so it never takes the clock back.
    private mtd readGroupTime(reader: *BitReader)
    {
        let hours   = reader.read(5)
        let minutes = reader.read(6)
        discard reader.bit()
        let seconds = reader.read(6)
        if not reader.overran()
        {
            .timeBase = Math.max(.timeBase, cast(s64, (hours * 60 + minutes) * 60 + seconds))
        }
    }

    // Advances the stream clock and answers the time of the plane about to be read, clause 6.3.5.
    //
    // Direct prediction and reordered presentation use this clock. Container timestamps do
    // not necessarily have the resolution or order needed for those operations.
    mtd readClock(header: *const PlaneHeader)->s64
    {
        let resolution = cast(s64, .layer.timeResolution)
        if header.codingType == VopBidirectional
        {
            let time = (.lastTimeBase + cast(s64, header.moduloTime)) * resolution + cast(s64, header.timeIncrement)
            .planeSpan = .anchorSpan - (.anchorTime - time)

            // A plane left out after a seek has no older anchor to measure from.
            if .fieldSpan <= 0 and .anchors == 2
            {
                .fieldSpan = .planeSpan
            }

            return time
        }

        .lastTimeBase = .timeBase
        .timeBase     += cast(s64, header.moduloTime)
        let time = .timeBase * resolution + cast(s64, header.timeIncrement)
        .anchorSpan = time - .anchorTime
        .anchorTime = time
        return time
    }

    // Moves the picture just decoded into the anchor pair.
    mtd rotateAnchors()
        where ends .anchorOld
        where ends .anchorNew
        where ends .current
    {
        var temp: Frame = #move .anchorOld
        .anchorOld = #move .anchorNew
        .anchorNew = #move .current
        .current   = #move temp

        for index in .macroblocks.count
        {
            .coLocated[index] = .macroblocks[index]
        }

        .anchors = Math.min(.anchors + 1, 2_u32)
    }

    // The picture the last call produced.
    mtd reference()->*Frame => .showsCurrent ? ref .current : ref .anchorNew

    // Sizes the pictures and the prediction state for the layer geometry.
    mtd allocate()
        where ends .anchorOld.luma
        where ends .anchorOld.chromaB
        where ends .anchorOld.chromaR
        where ends .anchorNew.luma
        where ends .anchorNew.chromaB
        where ends .anchorNew.chromaR
        where ends .current.luma
        where ends .current.chromaB
        where ends .current.chromaR
        where ends .blocks
        where ends .coLocated
        where ends .macroblocks
        where ends .partitioned
    {
        let coded = .layer.mbWidth * 16
        let rows  = .layer.mbHeight * 16
        .anchorOld.prepare(coded, rows, .layer.width, .layer.height)
        .anchorNew.prepare(coded, rows, .layer.width, .layer.height)
        .current.prepare(coded, rows, .layer.width, .layer.height)

        let count = cast(u64, .layer.mbWidth) * cast(u64, .layer.mbHeight)
        .blocks.resize(count * 6)
        .macroblocks.resize(count)
        .coLocated.resize(count)
        if .layer.dataPartitioned
        {
            .partitioned.resize(count)
        }
    }

    // Forgets every reference, which is what a seek to a random access point needs.
    mtd reset()
    {
        .anchors        = 0
        .timeBase       = 0
        .lastTimeBase   = 0
        .anchorTime     = 0
        .anchorSpan     = 0
        .planeSpan      = 0
        .fieldSpan      = 0
        .sampleAt       = 0
        .planesInSample = 0
        .paddingOwed    = 0
        .leadingB       = 0
    }

    // The state of one block of one macroblock, or the default when it is outside the picture
    // or the video packet.
    mtd const neighbour(mbX, mbY: s32, block: u64)->*const BlockState
        where result from .blocks
    {
        if mbX < 0 or mbY < 0 or mbX >= cast(s32, .layer.mbWidth) or mbY >= cast(s32, .layer.mbHeight)
        {
            return ref OutsideBlock
        }

        let macroblock = cast(u64, mbY) * cast(u64, .layer.mbWidth) + cast(u64, mbX)
        if macroblock < .packetStart
        {
            return ref OutsideBlock
        }

        // A block that is not intra predicts as one outside the picture does, clause 7.4.3.
        let state = ref .blocks[macroblock * 6 + block]
        return state.intra ? state : ref OutsideBlock
    }

    // Decodes one video object plane into `current`.
    //
    // A plane may be cut into video packets, each announced by a resync marker and a header of
    // its own. A packet starts a fresh prediction: nothing before it may be predicted from, and
    // its header may move the quantiser and the thresholds the rest of the plane reads with.
    mtd decodePlane(reader: *BitReader, header: *const PlaneHeader) fail
    {
        var active = deref header
        .current.order = not .layer.interlaced ? .Progressive : header.topFieldFirst ? .TopFirst : .BottomFirst
        .quant         = active.quant
        .packetStart   = 0
        .forward       = [Vector{}, Vector{}]
        .backward      = [Vector{}, Vector{}]

        let columns = cast(u64, .layer.mbWidth)
        let total   = columns * cast(u64, .layer.mbHeight)
        var index   = 0_u64
        while index < total
        {
            // A predicted macroblock with a leading one spends that bit alone. A run of
            // eight ones therefore cannot contain a video packet boundary.
            if active.codingType == VopPredicted and
               not .layer.dataPartitioned and
               (reader.bitPos & 7) == 0 and
               reader.bitPos + 8 <= reader.bitEnd and
               reader.data[reader.bitPos >> 3] == 0xFF
            {
                let x = index % columns
                if x + 8 <= columns
                {
                    .copyUncodedRun(index, x, index / columns)
                    reader.bitPos += 8
                    index         += 8
                    continue
                }
            }

            if index and not .layer.resyncDisabled
            {
                let after = .findResyncMarker(reader, ref active)
                if after >= 0
                {
                    reader.bitPos = cast(u64, after)
                    let first = index
                    try .readPacketHeader(reader, ref active, ref index)
                    if index > first and active.codingType == VopBidirectional
                    {
                        // A B macroblock whose future anchor is uncoded spends no bits. A
                        // marker can therefore appear before the preceding packet is filled.
                        for skipped in first until index
                        {
                            if .coLocated[skipped].coded
                            {
                                fail InvalidFormatError{"MPEG-4 B-picture packet skips a coded macroblock"}
                            }

                            try .decodeBidirectionalMacroblock(reader, ref active, cast(s32, skipped % columns), cast(s32, skipped / columns))
                        }
                    }

                    .packetStart = index
                    .forward     = [Vector{}, Vector{}]
                    .backward    = [Vector{}, Vector{}]
                    if index >= total
                    {
                        break
                    }
                }
            }

            if .layer.dataPartitioned and active.codingType != VopBidirectional
            {
                index += try .decodePartitions(reader, ref active, index)
                continue
            }

            try .decodeMacroblock(reader, ref active, cast(s32, (index % columns)), cast(s32, (index / columns)))
            index += 1
        }

        // Motion compensation reads through the padding rather than clamping, so the padding has
        // to hold what a clamp would have produced.
        .current.extendEdges()
    }

    // Reads one bit of the reader without moving it.
    mtd const peekBit(reader: *const BitReader, at: u64)->u32
    {
        if at >= reader.bitEnd
        {
            return 0
        }

        return cast(u32, (reader.data[at >> 3] >> (7 - cast(u32, (at & 7))))) & 1
    }

    // How long the marker that opens a video packet is, clause 6.3.3.
    mtd const resyncMarkerBits(header: *const PlaneHeader)->u32
    {
        if header.codingType == VopIntra
        {
            return 17
        }

        if header.codingType == VopBidirectional
        {
            return Math.max(15 + Math.max(header.fcodeForward, header.fcodeBackward), 17_u32) + 1
        }

        return 16 + header.fcodeForward
    }

    // Returns the bit position past a resync marker at the reader, or minus one when there is
    // none there.
    //
    // A marker is byte aligned, and the encoder pads up to that boundary with a zero followed by
    // ones. The marker itself is a run of zeros closed by a one, which no macroblock can produce.
    mtd const findResyncMarker(reader: *const BitReader, header: *const PlaneHeader)->s64
    {
        // The stuffing is always there, even when the position is already on a byte: a zero, then
        // ones up to the next boundary. That is what makes the pattern impossible to mistake for
        // macroblock data.
        var at = reader.bitPos
        if .peekBit(reader, at) != 0
        {
            return -1
        }

        at += 1
        while (at & 7) != 0
        {
            if .peekBit(reader, at) != 1
            {
                return -1
            }

            at += 1
        }

        let bits = cast(u64, .resyncMarkerBits(header))
        if at + bits > reader.bitEnd
        {
            return -1
        }

        for index in bits - 1 where .peekBit(reader, at + index) != 0
        {
            return -1
        }

        if .peekBit(reader, at + bits - 1) != 1
        {
            return -1
        }

        return cast(s64, (at + bits))
    }

    // Reads the header of one video packet, clause 6.2.5.2.
    mtd readPacketHeader(reader: *BitReader, header: *PlaneHeader, index: *u64) fail
    {
        let total = cast(u64, .layer.mbWidth) * cast(u64, .layer.mbHeight)
        var width = 1_u32
        while (1_u64 << width) < total
        {
            width += 1
        }

        let number = cast(u64, reader.read(width))
        if number >= total
        {
            fail InvalidFormatError{"MPEG-4 video packet starts past the end of its plane"}
        }

        deref index = number

        .quant = reader.read(.layer.quantPrecision)
        if not .quant
        {
            fail InvalidFormatError{"MPEG-4 video packet states a zero quantiser"}
        }

        header.quant = .quant

        if reader.bit() != 0
        {
            // The packet repeats enough of the plane header to stand on its own.
            var guard = 0_u32
            while reader.bit() != 0
            {
                guard += 1
                if guard > 64
                {
                    fail InvalidFormatError{"MPEG-4 video packet states an unbounded time base"}
                }
            }

            try reader.marker()
            discard reader.read(.layer.timeIncrementBits)
            try reader.marker()
            header.codingType       = reader.read(2)
            header.intraDcThreshold = reader.read(3)
            if header.codingType == VopSprite
            {
                try header.warp.read(ref .layer, reader)
            }

            if header.codingType != VopIntra
            {
                header.fcodeForward = reader.read(3)
                if not header.fcodeForward
                {
                    fail InvalidFormatError{"MPEG-4 video packet states a zero forward code"}
                }
            }

            if header.codingType == VopBidirectional
            {
                header.fcodeBackward = reader.read(3)
                if not header.fcodeBackward
                {
                    fail InvalidFormatError{"MPEG-4 video packet states a zero backward code"}
                }
            }
        }
    }

    // Decodes one macroblock, clause 6.3.7.
    mtd decodeMacroblock(reader: *BitReader, header: *const PlaneHeader, mbX, mbY: s32) fail
    {
        let mbIndex = cast(u64, mbY) * cast(u64, .layer.mbWidth) + cast(u64, mbX)
        let state   = ref .macroblocks[mbIndex]
        deref state = {}

        if header.codingType == VopBidirectional
        {
            try .decodeBidirectionalMacroblock(reader, header, mbX, mbY)
            return
        }

        // Stuffing may stand before the code of any macroblock, and in a predicted plane before
        // its first bit too.
        var kind: MacroblockKind
        for
        {
            if header.isForward() and reader.bit() != 0
            {
                .skipMacroblock(header, mbX, mbY)
                return
            }

            kind = try readMacroblockKind(reader, header)
            if kind.type != TypeStuffing
            {
                break
            }
        }

        let intra = kind.type == TypeIntra or kind.type == TypeIntraQ
        state.intra = intra
        state.coded = true

        let followsWarp = header.codingType == VopSprite and
                          (kind.type == TypeInter or kind.type == TypeInterQ) and
                          reader.bit() != 0
        .mode = try readBlockPattern(reader, kind, intra)
        .mode.separateDc = usesDcCode(header.intraDcThreshold, .quant)
        if kind.type == TypeInterQ or kind.type == TypeIntraQ
        {
            .moveQuantiser(cast(s32, DquantDelta[cast(u64, reader.read(2))]))
        }

        if .layer.interlaced
        {
            .mode.fieldDct = (intra or .mode.pattern != 0) and reader.bit() != 0
        }

        if not intra
        {
            if followsWarp
            {
                state.motion = .globalMotion(header, mbX, mbY)
            }
            else if .layer.interlaced and kind.type != TypeInter4V and reader.bit() != 0
            {
                try .readFieldMotion(reader, header, mbX, mbY, ref state.motion)
            }
            else
            {
                try .readMotion(reader, header, mbX, mbY, kind.type == TypeInter4V, ref state.motion)
            }

            .predictFrom(ref .anchorNew, header, mbX, mbY, ref state.motion, false)
        }

        for block in 6_u64
        {
            try .decodeBlock(reader, header, mbX, mbY, block, null)
        }

        if reader.overran()
        {
            fail InvalidFormatError{"MPEG-4 plane is truncated"}
        }
    }

    // Reconstructs a macroblock the plane did not code: it repeats what the reference holds,
    // unmoved, or in a sprite plane moved as the whole picture is.
    private mtd skipMacroblock(header: *const PlaneHeader, mbX, mbY: s32)
    {
        let mbIndex = cast(u64, mbY) * cast(u64, .layer.mbWidth) + cast(u64, mbX)
        .clearBlockState(mbIndex)
        if header.codingType != VopSprite
        {
            .copyMacroblock(ref .anchorNew, mbX, mbY)
            return
        }

        // A later bidirectional plane codes this macroblock, which did move.
        let state = ref .macroblocks[mbIndex]
        state.coded  = true
        state.motion = .globalMotion(header, mbX, mbY)
        .predictFrom(ref .anchorNew, header, mbX, mbY, ref state.motion, false)
    }

    private mtd const globalMotion(header: *const PlaneHeader, mbX, mbY: s32)->Motion
    {
        var result: #returntype = Motion.uniform(header.warp.averageVector(mbX, mbY, header.fcodeForward, .layer.quarterSample))
        result.shape = .Global
        return result
    }

    private mtd moveQuantiser(step: s32)
    {
        .quant = cast(u32, Math.clamp(cast(s32, .quant) + step, 1_s32, 31_s32))
    }

    // Reads the vector of a predicted macroblock, or its four, each predicted from the blocks
    // around it.
    private mtd readMotion(reader: *BitReader, header: *const PlaneHeader, mbX, mbY: s32, fourVectors: bool, motion: *Motion) fail
    {
        for index in fourVectors ? 4_u64 : 1_u64
        {
            var delta: Vector
            let predicted = .predictVector(mbX, mbY, index, fourVectors)
            if not readVectorDelta(reader, header.fcodeForward, ref delta)
            {
                fail InvalidFormatError{"MPEG-4 macroblock states no motion vector"}
            }

            motion.vectors[index] = addVectors(predicted, delta, header.fcodeForward)
        }

        if fourVectors
        {
            motion.shape = .Four
            return
        }

        deref motion = Motion.uniform(motion.vectors[0])
    }

    // Reads the two field vectors of a predicted macroblock, clause 7.6.5. Both start from the
    // prediction of the frame, its lines halved.
    private mtd readFieldMotion(reader: *BitReader, header: *const PlaneHeader, mbX, mbY: s32, motion: *Motion) fail
    {
        let selects   = readFieldSelects(reader)
        var predicted = .predictVector(mbX, mbY, 0, false)
        predicted.y /= 2

        var fields: [2] Vector
        for index in 2_u64
        {
            var delta: Vector
            if not readVectorDelta(reader, header.fcodeForward, ref delta)
            {
                fail InvalidFormatError{"MPEG-4 macroblock states no field vector"}
            }

            fields[index] = addVectors(predicted, delta, header.fcodeForward)
        }

        deref motion = Motion.ofFields(fields, selects)
    }

    // Decodes one packet of a partitioned plane from its first macroblock, and says how many it
    // held, clause 6.2.5.3.
    //
    // The packet states the kind and the motion, or the direct current, of all its macroblocks,
    // then a marker, then the block patterns of all of them, and last the coefficients.
    private mtd decodePartitions(reader: *BitReader, header: *const PlaneHeader, first: u64)->u64 fail
    {
        let total      = cast(u64, .layer.mbWidth) * cast(u64, .layer.mbHeight)
        let intraPlane = header.codingType == VopIntra
        let markerBits = intraPlane ? DcMarkerBits : MotionMarkerBits
        let marker     = intraPlane ? DcMarker : MotionMarker
        var index      = first
        while index < total and .peekBits(reader, markerBits) != marker
        {
            if try .readFirstPartition(reader, header, index)
            {
                index += 1
            }
        }

        if index == first or reader.read(markerBits) != marker
        {
            fail InvalidFormatError{"MPEG-4 partitioned packet holds no marker"}
        }

        for at in first until index
        {
            try .readSecondPartition(reader, header, at)
        }

        for at in first until index
        {
            let x = cast(s32, at % cast(u64, .layer.mbWidth))
            let y = cast(s32, at / cast(u64, .layer.mbWidth))
            if not intraPlane and .partitioned[at].kind == TypeStuffing
            {
                .skipMacroblock(header, x, y)
                continue
            }

            // A copy: decoding a block fills the state it predicts the next ones from.
            let entry = .partitioned[at]
            .mode  = entry.mode
            .quant = entry.quant
            if not entry.mode.intra
            {
                .predictFrom(ref .anchorNew, header, x, y, ref .macroblocks[at].motion, false)
            }

            for block in 6_u64
            {
                try .decodeBlock(reader, header, x, y, block, ref entry.dc)
            }

            if reader.overran()
            {
                fail InvalidFormatError{"MPEG-4 plane is truncated"}
            }
        }

        return index - first
    }

    // Reads what the first partition says of one macroblock: its kind, and its motion or, in an
    // intra plane, its direct current. Answers whether it was a macroblock and not stuffing.
    private mtd readFirstPartition(reader: *BitReader, header: *const PlaneHeader, index: u64)->bool fail
    {
        let mbX   = cast(s32, index % cast(u64, .layer.mbWidth))
        let mbY   = cast(s32, index / cast(u64, .layer.mbWidth))
        let entry = ref .partitioned[index]
        let state = ref .macroblocks[index]
        if reader.overran()
        {
            fail InvalidFormatError{"MPEG-4 plane is truncated"}
        }

        // The stuffing kind stands for a macroblock that is not coded. Its motion is settled now,
        // because the next ones predict from it.
        deref entry = {kind: TypeStuffing}
        deref state = {}
        if header.isForward() and reader.bit() != 0
        {
            if header.codingType == VopSprite
            {
                state.motion = .globalMotion(header, mbX, mbY)
            }

            return true
        }

        let kind = try readMacroblockKind(reader, header)
        if kind.type == TypeStuffing
        {
            return false
        }

        entry.kind         = kind.type
        entry.mode.pattern = kind.chroma
        entry.mode.intra   = kind.type == TypeIntra or kind.type == TypeIntraQ
        state.intra        = entry.mode.intra
        state.coded        = true
        if header.codingType == VopIntra
        {
            entry.mode.separateDc = usesDcCode(header.intraDcThreshold, .quant)
            if kind.type == TypeIntraQ
            {
                .moveQuantiser(cast(s32, DquantDelta[cast(u64, reader.read(2))]))
            }

            try readDcDeltas(reader, entry)
            entry.quant = .quant
            return true
        }

        if entry.mode.intra
        {
            return true
        }

        if header.codingType == VopSprite and kind.type != TypeInter4V and reader.bit() != 0
        {
            state.motion = .globalMotion(header, mbX, mbY)
            return true
        }

        try .readMotion(reader, header, mbX, mbY, kind.type == TypeInter4V, ref state.motion)
        return true
    }

    // Reads what the second partition says of one macroblock: which blocks carry coefficients
    // and, in a predicted plane, the quantiser and the direct current.
    private mtd readSecondPartition(reader: *BitReader, header: *const PlaneHeader, index: u64) fail
    {
        let entry = ref .partitioned[index]
        if entry.kind == TypeStuffing
        {
            return
        }

        let separateDc = entry.mode.separateDc
        entry.mode = try readBlockPattern(reader, MacroblockKind{entry.kind, entry.mode.pattern}, entry.mode.intra)
        entry.mode.separateDc = separateDc
        if header.codingType == VopIntra
        {
            return
        }

        entry.mode.separateDc = usesDcCode(header.intraDcThreshold, .quant)
        if entry.kind == TypeInterQ or entry.kind == TypeIntraQ
        {
            .moveQuantiser(cast(s32, DquantDelta[cast(u64, reader.read(2))]))
        }

        entry.quant = .quant
        if entry.mode.intra
        {
            try readDcDeltas(reader, entry)
        }
    }

    // Reads `count` bits without moving the reader.
    private mtd const peekBits(reader: *const BitReader, count: u32)->u32
    {
        var ahead = deref reader
        return ahead.read(count)
    }

    // Decodes one macroblock of a bidirectional plane, clause 6.2.6.
    //
    // A bidirectional macroblock says which of its two references it uses, or says nothing at all
    // and takes the motion of the plane that follows it, lastMv to where it sits between them.
    mtd decodeBidirectionalMacroblock(reader: *BitReader, header: *const PlaneHeader, mbX, mbY: s32) fail
    {
        let mbIndex = cast(u64, mbY) * cast(u64, .layer.mbWidth) + cast(u64, mbX)
        let state   = ref .macroblocks[mbIndex]
        deref state = {}
        .clearBlockState(mbIndex)

        // Each direction predicts from the macroblock before it, and a row starts over: the
        // macroblock at the end of a row is no neighbour of the one that opens the next.
        if not mbX
        {
            .forward  = [Vector{}, Vector{}]
            .backward = [Vector{}, Vector{}]
        }

        .mode = {}

        // The next anchor copied this macroblock from the preceding anchor without motion.
        // The B-picture does the same, and its bitstream has no code for this macroblock.
        if not .coLocated[mbIndex].coded
        {
            if .anchorSpan > 0
            {
                .copyMacroblock(ref .anchorOld, mbX, mbY)
            }

            return
        }

        var kind = TypeDirect
        var delta:    Vector
        var forward:  Motion
        var backward: Motion

        if reader.bit() == 0
        {
            let hasPattern = reader.bit() == 0

            // The type is a run of zeros closed by a one: 1, 01, 001, 0001.
            if reader.bit() == 0
            {
                if reader.bit() != 0
                {
                    kind = TypeInterpolated
                }
                else if reader.bit() != 0
                {
                    kind = TypeBackward
                }
                else
                {
                    discard reader.bit()
                    kind = TypeForward
                }
            }

            if hasPattern
            {
                .mode.pattern = reader.read(6)
            }

            // The quantiser moves only when the macroblock carries something to quantise.
            if kind != TypeDirect and .mode.pattern and reader.bit() != 0
            {
                .moveQuantiser(reader.bit() != 0 ? 2_s32 : -2_s32)
            }

            .mode.fieldDct = .layer.interlaced and .mode.pattern != 0 and reader.bit() != 0

            if kind == TypeDirect
            {
                // The direct mode states one delta, read as though the code were one.
                if not readVectorDelta(reader, 1, ref delta)
                {
                    fail InvalidFormatError{"MPEG-4 direct macroblock states no motion vector"}
                }
            }
            else
            {
                // Each direction names the reference fields of both its vectors before any vector.
                let usesForward  = kind != TypeBackward
                let usesBackward = kind != TypeForward
                let byField      = .layer.interlaced and reader.bit() != 0
                var forwardSelects, backwardSelects: [2] u8
                if byField and usesForward
                {
                    forwardSelects = readFieldSelects(reader)
                }

                if byField and usesBackward
                {
                    backwardSelects = readFieldSelects(reader)
                }

                if usesForward
                {
                    forward = try readRunningMotion(reader, header.fcodeForward, byField, forwardSelects, ref .forward)
                }

                if usesBackward
                {
                    backward = try readRunningMotion(reader, header.fcodeBackward, byField, backwardSelects, ref .backward)
                }
            }
        }

        if kind == TypeDirect
        {
            .predictDirect(header, mbX, mbY, delta)
        }
        else
        {
            if kind != TypeBackward
            {
                .predictFrom(ref .anchorOld, header, mbX, mbY, ref forward, false)
            }

            if kind != TypeForward
            {
                .predictFrom(ref .anchorNew, header, mbX, mbY, ref backward, kind == TypeInterpolated)
            }
        }

        // A bidirectional macroblock is never intra, so its blocks carry a residual or nothing.
        for block in 6_u64 where (.mode.pattern & (32 >> block)) != 0
        {
            try .decodeBlock(reader, header, mbX, mbY, block, null)
        }

        if reader.overran()
        {
            fail InvalidFormatError{"MPEG-4 plane is truncated"}
        }
    }

    // Predicts one macroblock the way the plane that follows it moved, clause 7.6.7.
    private mtd predictDirect(header: *const PlaneHeader, mbX, mbY: s32, delta: Vector)
    {
        let mbIndex = cast(u64, mbY) * cast(u64, .layer.mbWidth) + cast(u64, mbX)
        let source  = ref .coLocated[mbIndex]
        let trd     = .anchorSpan
        let trb     = .planeSpan
        if trd <= 0
        {
            return
        }

        // A macroblock that moved as one still does, and needs no motion of four blocks.
        if source.motion.shape == .One and not .layer.quarterSample
        {
            let mv    = source.motion.vectors[0]
            let ahead = scaleForward(mv, trb, trd, delta)
            .predictWhole(ref .anchorOld, header.rounding, mbX, mbY, ahead, false)
            .predictWhole(ref .anchorNew, header.rounding, mbX, mbY, scaleBackward(mv, trb, trd, delta, ahead), true)
            return
        }

        var forward:  Motion
        var backward: Motion
        if source.motion.shape == .Fields
        {
            .scaleFieldMotion(header, ref source.motion, delta, ref forward, ref backward)
            .predictFrom(ref .anchorOld, header, mbX, mbY, ref forward, false)
            .predictFrom(ref .anchorNew, header, mbX, mbY, ref backward, true)
            return
        }

        // Every direct macroblock predicts its four luminance blocks apart, which shows only in
        // the ends of the quarter-sample filter.
        let whole = .habits.wholeDirect and source.motion.shape != .Four
        forward.shape  = whole ? MotionShape.One : .Four
        backward.shape = forward.shape

        // The scaling divides, and the four blocks of a co-located macroblock that coded one
        // vector share its result.
        var lastMv: Vector
        for block in 4_u64
        {
            let mv = source.motion.vectors[block]
            if block and mv.x == lastMv.x and mv.y == lastMv.y
            {
                forward.vectors[block]  = forward.vectors[block - 1]
                backward.vectors[block] = backward.vectors[block - 1]
                continue
            }

            lastMv = mv
            forward.vectors[block]  = scaleForward(mv, trb, trd, delta)
            backward.vectors[block] = scaleBackward(mv, trb, trd, delta, forward.vectors[block])
        }

        .predictFrom(ref .anchorOld, header, mbX, mbY, ref forward, false)
        .predictFrom(ref .anchorNew, header, mbX, mbY, ref backward, true)
    }

    // The field motion of a direct macroblock whose anchor moved by fields, clause 7.6.7.2. Each
    // field of the plane follows the field of the anchor in the same place, over the time that
    // separates the fields, counted in fields.
    private mtd const scaleFieldMotion(header: *const PlaneHeader, source: *const Motion, delta: Vector, forward, backward: *Motion)
    {
        let unit   = Math.max(.fieldSpan, 1_s64)
        let from   = divideNearest(.anchorTime - .anchorSpan, unit)
        var trdAll = (divideNearest(.anchorTime, unit) - from) * 2
        var trbAll = (divideNearest(.anchorTime - .anchorSpan + .planeSpan, unit) - from) * 2
        if trdAll <= trbAll or trbAll <= 1
        {
            trdAll = 4
            trbAll = 2
        }

        for field in 2_u64
        {
            let select = source.selects[field]
            let apart  = (cast(s64, field) - cast(s64, select)) * (header.topFieldFirst ? 1_s64 : -1_s64)
            let trd    = trdAll + apart
            let trb    = trbAll + apart
            let mv     = source.fields[field]
            forward.selects[field]  = select
            backward.selects[field] = cast(u8, field)
            forward.fields[field]   = scaleForward(mv, trb, trd, delta)
            backward.fields[field]  = scaleBackward(mv, trb, trd, delta, forward.fields[field])
        }

        forward.shape  = .Fields
        backward.shape = .Fields
    }

    // Fills one macroblock from one anchor, either outright or averaged into what is there.
    private mtd predictFrom(anchor: *const Frame, header: *const PlaneHeader, mbX, mbY: s32, motion: *const Motion, average: bool)
    {
        if not .anchors
        {
            return
        }

        let quarter = .layer.quarterSample
        if motion.shape == .One and not quarter
        {
            .predictWhole(anchor, header.rounding, mbX, mbY, motion.vectors[0], average)
            return
        }

        let luma   = anchor.reference(0)
        let x      = mbX * 16
        let y      = mbY * 16
        let target = .current.samplesAt(0, x, y)
        let stride = .current.strideLuma
        switch motion.shape
        {
        case .Global:
            .predictGlobal(anchor, header, mbX, mbY)
            return

        case .Fields:
            for field in 2_u64
            {
                let source = luma.field(motion.selects[field])
                let into   = target[field * stride until]
                if quarter and .habits.splitFields
                {
                    fetch!{8, 8}(into, stride * 2, ref source, x, y / 2, motion.fields[field], header.rounding, true, average)
                    fetch!{8, 8}(into[8 until], stride * 2, ref source, x + 8, y / 2, motion.fields[field], header.rounding, true, average)
                }
                else
                {
                    fetch!{16, 8}(into, stride * 2, ref source, x, y / 2, motion.fields[field], header.rounding, quarter, average)
                }
            }

            for plane in 1_u64 until 3
            {
                let whole = anchor.reference(plane)
                let into  = .current.samplesAt(plane, mbX * 8, mbY * 8)
                for field in 2_u64
                {
                    let source = whole.field(motion.selects[field])
                    let vector = chromaFieldVector(motion.fields[field], quarter, .habits.fieldChroma)
                    fetch!{8, 4}(into[field * .current.strideChroma until], .current.strideChroma * 2, ref source, mbX * 8, mbY * 4, vector, header.rounding, false, average)
                }
            }

            return

        case .Four:

            // Four equal vectors make one prediction, except that the quarter-sample filter
            // stops at the ends of each block.
            if quarter or not sameVectors(motion.vectors)
            {
                for block in 4_u64
                {
                    let bx = cast(s32, (block & 1)) * 8
                    let by = cast(s32, (block >> 1)) * 8
                    fetch!{8, 8}(.current.samplesAt(0, x + bx, y + by), stride, ref luma, x + bx, y + by, motion.vectors[block], header.rounding, quarter, average)
                }
            }
            else
            {
                .predictWhole(anchor, header.rounding, mbX, mbY, motion.vectors[0], average)
                return
            }

        case .One:
            fetch!{16, 16}(target, stride, ref luma, x, y, motion.vectors[0], header.rounding, true, average)
        }

        .predictChroma(anchor, header.rounding, mbX, mbY, chromaVectorOf(motion, quarter, .habits.quarterChroma), average)
    }

    // Fills one macroblock that has a single vector, in half samples.
    private mtd predictWhole(anchor: *const Frame, rounding: u32, mbX, mbY: s32, vector: Vector, average: bool)
    {
        let luma = anchor.reference(0)
        fetch!{16, 16}(.current.samplesAt(0, mbX * 16, mbY * 16), .current.strideLuma, ref luma, mbX * 16, mbY * 16, vector, rounding, false, average)
        .predictChroma(anchor, rounding, mbX, mbY, singleChromaVector(vector), average)
    }

    // Fills the two chrominance blocks of a macroblock. Both planes have the same layout.
    private mtd predictChroma(anchor: *const Frame, rounding: u32, mbX, mbY: s32, vector: Vector, average: bool)
    {
        var source = anchor.reference(1)
        fetch!{8, 8}(.current.samplesAt(1, mbX * 8, mbY * 8), .current.strideChroma, ref source, mbX * 8, mbY * 8, vector, rounding, false, average)
        source.samples = anchor.chromaR.toSlice()
        fetch!{8, 8}(.current.samplesAt(2, mbX * 8, mbY * 8), .current.strideChroma, ref source, mbX * 8, mbY * 8, vector, rounding, false, average)
    }

    // Fills one macroblock under the motion of the whole picture.
    private mtd predictGlobal(anchor: *const Frame, header: *const PlaneHeader, mbX, mbY: s32)
    {
        let warp = ref header.warp
        for plane in 3_u64
        {
            let source = anchor.reference(plane)
            let size   = plane ? 8_s32 : 16_s32
            let finer  = plane ? ChromaWarpBits : 0_u32
            var origin: [2] s64 = plane ? warp.chromaOrigin : warp.origin
            if not warp.translation
            {
                for component in 2_u64
                {
                    origin[component] += ((warp.across[component] * mbX + warp.down[component] * mbY) * size) << finer
                }
            }

            let into = .current.samplesAt(plane, mbX * size, mbY * size)
            if plane
            {
                compensateWarp!{8}(into, .current.strideChroma, ref source, mbX * size, mbY * size, origin, warp, finer, header.rounding)
            }
            else
            {
                compensateWarp!{16}(into, .current.strideLuma, ref source, mbX * size, mbY * size, origin, warp, finer, header.rounding)
            }
        }
    }

    // Marks the six blocks of a macroblock as carrying no intra prediction.
    mtd clearBlockState(mbIndex: u64)
    {
        for block in 6_u64
        {
            .blocks[mbIndex * 6 + block].intra = false
        }
    }

    // The vector a block is predicted with, clause 7.6.5.
    mtd const predictVector(mbX, mbY: s32, block: u64, fourVectors: bool)->Vector
    {
        // Which neighbouring block each of the three candidates comes from, figure 7-8.
        var candidates: [3] Vector
        var valid:      [3] bool

        for slot in 3_u64
        {
            var nx    = mbX
            var ny    = mbY
            var which = 0_u64
            switch block
            {
            case 0:
                if not slot
                {
                    nx    -= 1
                    which = 1
                }
                else if slot == 1
                {
                    ny    -= 1
                    which = 2
                }
                else
                {
                    nx    += 1
                    ny    -= 1
                    which = 2
                }

            case 1:
                if not slot
                {
                    which = 0
                }
                else if slot == 1
                {
                    ny    -= 1
                    which = 3
                }
                else
                {
                    nx    += 1
                    ny    -= 1
                    which = 2
                }

            case 2:
                if not slot
                {
                    nx    -= 1
                    which = 3
                }
                else if slot == 1
                {
                    which = 0
                }
                else
                {
                    which = 1
                }

            default:
                if not slot
                {
                    which = 2
                }
                else if slot == 1
                {
                    which = 0
                }
                else
                {
                    which = 1
                }
            }

            // A candidate inside the current macroblock is always available; one outside the
            // picture, or in a macroblock that carries no vector, is not.
            if nx == mbX and ny == mbY
            {
                let state = ref .macroblocks[cast(u64, mbY) * cast(u64, .layer.mbWidth) + cast(u64, mbX)]
                candidates[slot] = state.motion.vectors[fourVectors ? which : 0]
                valid[slot]      = true
                continue
            }

            valid[slot] = false
            if nx < 0 or ny < 0 or nx >= cast(s32, .layer.mbWidth) or ny >= cast(s32, .layer.mbHeight)
            {
                continue
            }

            let neighbourIndex = cast(u64, ny) * cast(u64, .layer.mbWidth) + cast(u64, nx)
            if neighbourIndex < .packetStart
            {
                continue
            }

            let state = ref .macroblocks[neighbourIndex]
            candidates[slot] = state.motion.vectors[which]
            valid[slot]      = true
        }

        // Clause 7.6.5: one missing candidate reads as zero, two take the third, three are zero.
        var count = 0_u32
        for slot in 3_u64 where valid[slot]
        {
            count += 1
        }

        if not count
        {
            return {}
        }

        if count == 1
        {
            for slot in 3_u64 where valid[slot]
            {
                return candidates[slot]
            }
        }

        for slot in 3_u64 where not valid[slot]
        {
            candidates[slot] = {}
        }

        var result: #returntype
        result.x = Math.median(candidates[0].x, candidates[1].x, candidates[2].x)
        result.y = Math.median(candidates[0].y, candidates[1].y, candidates[2].y)
        return result
    }

    // Copies eight adjacent skipped P macroblocks in one group of scanline spans.
    private mtd copyUncodedRun(index, x, y: u64)
    {
        let lumaAt = .current.lumaOrigin() + y * 16 * .current.strideLuma + x * 16
        for row in 16_u64
        {
            let at = lumaAt + row * .current.strideLuma
            Slice.copy(.current.luma.toSlice()[at until at + 8 * 16], .anchorNew.luma.toSlice()[at until at + 8 * 16])
        }

        let chromaAt = .current.chromaOrigin() + y * 8 * .current.strideChroma + x * 8
        for row in 8_u64
        {
            let at = chromaAt + row * .current.strideChroma
            Slice.copy(.current.chromaB.toSlice()[at until at + 8 * 8], .anchorNew.chromaB.toSlice()[at until at + 8 * 8])
            Slice.copy(.current.chromaR.toSlice()[at until at + 8 * 8], .anchorNew.chromaR.toSlice()[at until at + 8 * 8])
        }

        for at in index until index + 8
        {
            .macroblocks[at] = {}
            .clearBlockState(at)
        }
    }

    private mtd copyMacroblock(anchor: *const Frame, mbX, mbY: s32)
    {
        // All three frames use the same strides and padding.
        let x      = cast(u64, mbX)
        let y      = cast(u64, mbY)
        let lumaAt = .current.lumaOrigin() + y * 16 * .current.strideLuma + x * 16
        for row in 16_u64
        {
            let at = lumaAt + row * .current.strideLuma
            Slice.storeAt(.current.luma.toSlice(), at, Slice.loadAt!{Math.Simd.U8x16}(anchor.luma.toSlice(), at))
        }

        let chromaAt = .current.chromaOrigin() + y * 8 * .current.strideChroma + x * 8
        for row in 8_u64
        {
            let at = chromaAt + row * .current.strideChroma
            Slice.storeAt(.current.chromaB.toSlice(), at, Slice.loadAt!{u64}(anchor.chromaB.toSlice(), at))
            Slice.storeAt(.current.chromaR.toSlice(), at, Slice.loadAt!{u64}(anchor.chromaR.toSlice(), at))
        }
    }

    // Decodes one block and writes its samples, clause 6.3.7.3. A partitioned plane hands over
    // the direct currents it has already read.
    #[Swag.Inline]
    mtd decodeBlock(reader: *BitReader, header: *const PlaneHeader, mbX, mbY: s32, block: u64, dc: maybe *const ([6] s16)) fail
    {
        let coded = (.mode.pattern & (32 >> block)) != 0
        if .mode.intra
        {
            try .decodeIntraBlock(reader, header, mbX, mbY, block, coded, dc)
        }
        else
        {
            try .decodeInterBlock(reader, header, mbX, mbY, block, coded, dc != null)
        }
    }

    // Reads the coefficients of one block with the codes its plane uses.
    #[Swag.Inline]
    private mtd const readLevels(reader: *BitReader, inter: bool, scan: [..] const u8, first: u64, levels: [..] s16, step, bias: s32, partitioned: bool) fail
    {
        if partitioned and .layer.reversibleCodes
        {
            try readReversibleCoefficients(reader, inter, scan, first, levels, step, bias)
        }
        else
        {
            try readCoefficients(reader, inter, scan, first, levels, step, bias)
        }
    }

    // Decodes one block that predicts from its neighbours rather than from another picture,
    // clause 7.4.3.
    private mtd decodeIntraBlock(reader: *BitReader, header: *const PlaneHeader, mbX, mbY: s32, block: u64, coded: bool, partitionedDc: maybe *const ([6] s16)) fail
    {
        let mbIndex = cast(u64, mbY) * cast(u64, .layer.mbWidth) + cast(u64, mbX)
        let isLuma  = block < 4
        let state   = ref .blocks[mbIndex * 6 + block]
        let quant   = cast(u8, .quant)

        let acPred     = .mode.acPred
        let separateDc = .mode.separateDc
        var dcDelta    = 0_s32
        var fromAbove  = false
        var scaler     = 1_u32
        var left:   *const BlockState
        var above:  *const BlockState
        var corner: *const BlockState

        // The three neighbours of figure 7-6, then the direction of clause 7.4.3.1.
        let first = mbIndex * 6
        let own   = .blocks.toSlice()[first until first + 6]
        switch block
        {
        case 0:
            left   = .neighbour(mbX - 1, mbY, 1)
            corner = .neighbour(mbX - 1, mbY - 1, 3)
            above  = .neighbour(mbX, mbY - 1, 2)

        case 1:
            left   = ref own[0]
            corner = .neighbour(mbX, mbY - 1, 2)
            above  = .neighbour(mbX, mbY - 1, 3)

        case 2:
            left   = .neighbour(mbX - 1, mbY, 3)
            corner = .neighbour(mbX - 1, mbY, 1)
            above  = ref own[0]

        case 3:
            left   = ref own[2]
            corner = ref own[0]
            above  = ref own[1]

        default:
            left   = .neighbour(mbX - 1, mbY, block)
            corner = .neighbour(mbX - 1, mbY - 1, block)
            above  = .neighbour(mbX, mbY - 1, block)
        }

        fromAbove = Math.abs(left.dc - corner.dc) < Math.abs(corner.dc - above.dc)
        scaler    = dcScaler(isLuma, .quant)

        // The direct current has its own code while the quantiser stays under the threshold
        // the plane states, clause 6.3.5.
        if partitionedDc
        {
            dcDelta = (deref partitionedDc)[block]
        }
        else if separateDc
        {
            dcDelta = try readDcDelta(reader, isLuma)
        }

        let predictor = fromAbove ? above.dc : left.dc
        if not coded and not acPred
        {
            let level = Math.clamp(dcDelta + divideRound(predictor, cast(s32, scaler)), CoefficientFloor, CoefficientCeil)
            let dc    = level * cast(s32, scaler)
            deref state = BlockState{dc: dc, quant: quant, intra: true}

            let coefficient = .layer.quantType ? Math.clamp(dc, CoefficientFloor, CoefficientCeil) : dc
            let samples     = Math.Simd.splat(dcSample(coefficient))
            let destination = .blockDestination(mbX, mbY, block)
            for row in 8_u64
            {
                storeLow8(destination.pixels, row * destination.stride, samples)
            }

            return
        }

        // The levels go in the sixteen-bit pairs the transform takes.
        var levels: [64] s16
        levels[0] = cast(s16, dcDelta)

        if coded
        {
            let scan: [..] const u8 = header.alternateScan ? ScanAlternateVerticalPaired
                                      : (not acPred ? ScanZigzagPaired
                                         : (fromAbove ? ScanAlternateHorizontalPaired : ScanAlternateVerticalPaired))
            try .readLevels(reader, false, scan, separateDc ? 1_u64 : 0_u64, levels, 1, 0, partitionedDc != null)
        }

        // Intra texture codes already fit the coefficient range. Bound the sums from DC
        // prediction and, when enabled, from the first row or column, clause 7.4.3.
        let dc = Math.clamp(cast(s32, levels[0]) + divideRound(predictor, cast(s32, scaler)), CoefficientFloor, CoefficientCeil)
        if acPred
        {
            for index in 7_u64
            {
                let at         = fromAbove ? pairedPosition(index + 1, 0) : pairedPosition(0, index + 1)
                let stated     = fromAbove ? above.row[index] : left.col[index]
                let prediction = rescaleLevel(cast(s32, stated), cast(s32, fromAbove ? above.quant : left.quant), cast(s32, .quant))
                levels[at] = cast(s16, Math.clamp(cast(s32, levels[at]) + prediction, CoefficientFloor, CoefficientCeil))
            }
        }

        // What this block leaves for the ones that predict from it.
        state.intra = true
        state.quant = quant
        state.dc    = dc * cast(s32, scaler)
        for index in 7_u64
        {
            state.row[index] = levels[pairedPosition(index + 1, 0)]
            state.col[index] = levels[pairedPosition(0, index + 1)]
        }

        var samples: [64] s16
        if .layer.quantType
        {
            levels[0] = cast(s16, Math.clamp(state.dc, CoefficientFloor, CoefficientCeil))
            dequantiseWeightedPaired(ref levels, ref .layer.intraPairs, .quant, true)
        }
        else
        {
            levels[0] = cast(s16, Math.clamp(state.dc, cast(s32, Swag.S16.Min), cast(s32, Swag.S16.Max)))
            dequantisePaired(ref levels, .quant)
        }

        inverseTransformPaired(ref levels, ref samples)

        .writeBlock(mbX, mbY, block, ref samples, true)
    }

    // Decodes the residual of one predicted block, when it codes one, and adds it to what motion
    // left.
    //
    // Nothing predicts from the levels of such a block, so the H.263 quantiser scales them as
    // they are read and a sparse block pays for the coefficients it holds, not for sixty-four.
    // They are also placed in the sixteen-bit pairs the transform takes.
    private mtd decodeInterBlock(reader: *BitReader, header: *const PlaneHeader, mbX, mbY: s32, block: u64, coded, partitioned: bool) fail
    {
        let mbIndex = cast(u64, mbY) * cast(u64, .layer.mbWidth) + cast(u64, mbX)
        .blocks[mbIndex * 6 + block].intra = false
        if not coded
        {
            return
        }

        let scan: [..] const u8 = header.alternateScan ? ScanAlternateVerticalPaired : ScanZigzagPaired

        // The H.263 method scales each level as it is read; the MPEG one needs the whole block.
        var samples: [64] s16
        var levels:  [64] s16
        if .layer.quantType
        {
            try .readLevels(reader, true, scan, 0, levels, 1, 0, partitioned)
            dequantiseWeightedPaired(ref levels, ref .layer.interPairs, .quant, false)
        }
        else
        {
            let quant = cast(s32, .quant)
            try .readLevels(reader, true, scan, 0, levels, quant * 2, quant - (quant & 1 ? 0 : 1), partitioned)
        }

        inverseTransformPaired(ref levels, ref samples)

        .writeBlock(mbX, mbY, block, ref samples, false)
    }

    #[Swag.Inline]
    private mtd blockDestination(mbX, mbY: s32, block: u64)->struct {pixels: [..] u8, stride: u64}
        where result from .current.luma or .current.chromaB or .current.chromaR
    {
        if block < 4
        {
            // A block of one field takes every other line of the whole macroblock.
            let stride = .current.strideLuma
            let lines  = .mode.fieldDct ? 1_u64 : 8_u64
            let x      = cast(u64, mbX) * 16 + (block & 1) * 8
            let y      = cast(u64, mbY) * 16 + (block >> 1) * lines
            let at     = .current.lumaOrigin() + y * stride + x
            return {.current.luma.toSlice()[at until], .mode.fieldDct ? stride * 2 : stride}
        }

        let x      = cast(u64, mbX) * 8
        let y      = cast(u64, mbY) * 8
        let stride = .current.strideChroma
        let plane  = block == 4 ? .current.chromaB.toSlice() : .current.chromaR.toSlice()
        let at     = .current.chromaOrigin() + y * stride + x
        return {plane[at until], stride}
    }

    // Writes one reconstructed block, either outright or on top of what motion left.
    mtd writeBlock(mbX, mbY: s32, block: u64, samples: *const ([64] s16), intra: bool)
    {
        let destination = .blockDestination(mbX, mbY, block)
        let stride      = destination.stride
        let rows        = (deref samples)[until]

        // Two rows fill one register once the unsigned pack has clamped them to the byte range.
        if intra
        {
            for pair in 4_u64
            {
                let first  = Slice.loadAt!{Math.Simd.S16x8}(rows, pair * 16)
                let second = Slice.loadAt!{Math.Simd.S16x8}(rows, pair * 16 + 8)
                storePixelPair(destination.pixels, pair * 2 * stride, stride, Math.Simd.packUnsigned(first, second))
            }

            return
        }

        for pair in 4_u64
        {
            let at     = pair * 2 * stride
            let first  = Slice.loadAt!{Math.Simd.S16x8}(rows, pair * 16) + cast #bit(Math.Simd.S16x8, Math.Simd.widenLow(loadPixels(destination.pixels, at)))
            let second = Slice.loadAt!{Math.Simd.S16x8}(rows, pair * 16 + 8) + cast #bit(Math.Simd.S16x8, Math.Simd.widenLow(loadPixels(destination.pixels, at + stride)))
            storePixelPair(destination.pixels, at, stride, Math.Simd.packUnsigned(first, second))
        }
    }
}

// The markers between the partitions of a packet, clause 6.3.5.3.
private const DcMarker         = 0b110_1011_0000_0000_0001_u32
private const DcMarkerBits     = 19_u32
private const MotionMarker     = 0b1_1111_0000_0000_0001_u32
private const MotionMarkerBits = 17_u32

// The type of a macroblock and the chrominance blocks it codes, which one code states.
struct MacroblockKind
{
    type:   u32
    chroma: u32
}

// Reads the type of a macroblock, Tables B.6 and B.7.
private func readMacroblockKind(reader: *BitReader, header: *const PlaneHeader)->MacroblockKind fail
{
    let intraPlane = header.codingType == VopIntra
    let entry      = intraPlane ? reader.decodePrefixed(McbpcIPrefixes, McbpcITree) : reader.decodePrefixed(McbpcPPrefixes, McbpcPTree)
    if entry < 0
    {
        fail InvalidFormatError{"MPEG-4 macroblock states no coded block pattern"}
    }

    let at = cast(u64, entry)
    return intraPlane ? MacroblockKind{McbpcIType[at], McbpcICbpc[at]} : MacroblockKind{McbpcPType[at], McbpcPCbpc[at]}
}

// Reads whether a macroblock predicts its coefficients and which luminance blocks it codes.
private func readBlockPattern(reader: *BitReader, kind: MacroblockKind, intra: bool)->BlockMode fail
{
    var result: #returntype
    result.intra  = intra
    result.acPred = intra and reader.bit() != 0
    let entry = reader.decodePrefixed(CbpyPrefixes, CbpyTree)
    if entry < 0
    {
        fail InvalidFormatError{"MPEG-4 macroblock states no luminance block pattern"}
    }

    let luma = cast(u32, intra ? CbpyIntra[cast(u64, entry)] : CbpyInter[cast(u64, entry)])
    result.pattern = (luma << 2) | kind.chroma
    return result
}

// Reads a value of `size` bits whose sign its first bit states, zero standing for a negative.
func readSignedBits(reader: *BitReader, size: u32)->s32
{
    let value = cast(s32, reader.read(size))
    return value >> (size - 1) ? value : value - (1_s32 << size) + 1
}

// Reads the direct-current difference of one block, clause 7.4.1.1.
#[Swag.Inline]
private func readDcDelta(reader: *BitReader, isLuma: bool)->s32 fail
{
    let entry = isLuma ? reader.decodePrefixed(DcLumaPrefixes, DcLumaTree) : reader.decodePrefixed(DcChromaPrefixes, DcChromaTree)
    if entry < 0
    {
        fail InvalidFormatError{"MPEG-4 intra block states no direct-current width"}
    }

    let size = cast(u32, isLuma ? DcLumaSize[cast(u64, entry)] : DcChromaSize[cast(u64, entry)])
    if not size
    {
        return 0
    }

    let value = readSignedBits(reader, size)
    if size > 8
    {
        try reader.marker()
    }

    return value
}

// Reads the direct-current differences a partition states for one intra macroblock.
private func readDcDeltas(reader: *BitReader, entry: *PartitionedMacroblock) fail
{
    if entry.mode.separateDc
    {
        for block in 6_u64
        {
            entry.dc[block] = cast(s16, try readDcDelta(reader, block < 4))
        }
    }
}

// Reads which reference field each of two field vectors points into.
private func readFieldSelects(reader: *BitReader)->[2] u8
{
    let first = cast(u8, reader.bit())
    return [first, cast(u8, reader.bit())]
}

// Reads the motion of one direction of a bidirectional macroblock.
//
// It is predicted from the last macroblock that used the direction, not from a median, clause
// 7.6.6. Each field keeps a predictor of its own, in lines of the frame, and a vector for the
// whole frame sets both.
private func readRunningMotion(reader: *BitReader, fcode: u32, byField: bool, selects: [2] u8, running: *[2] Vector)->Motion fail
{
    var vectors: [2] Vector
    for field in byField ? 2_u64 : 1_u64
    {
        var predicted = (deref running)[field]
        if byField
        {
            predicted.y /= 2
        }

        var delta: Vector
        if not readVectorDelta(reader, fcode, ref delta)
        {
            fail InvalidFormatError{"MPEG-4 bidirectional macroblock states no motion vector"}
        }

        vectors[field]         = addVectors(predicted, delta, fcode)
        (deref running)[field] = byField ? Vector{vectors[field].x, vectors[field].y * 2} : vectors[field]
    }

    if byField
    {
        return Motion.ofFields(vectors, selects)
    }

    (deref running)[1] = vectors[0]
    return Motion.uniform(vectors[0])
}

// A vector of an anchor scaled to where a bidirectional plane sits before it, clause 7.6.7.
private func scaleForward(vector: Vector, trb, trd: s64, delta: Vector)->Vector
{
    return {cast(s32, trb * vector.x / trd) + delta.x, cast(s32, trb * vector.y / trd) + delta.y}
}

private func scaleBackward(vector: Vector, trb, trd: s64, delta, forward: Vector)->Vector
{
    let x = delta.x ? forward.x - vector.x : cast(s32, (trb - trd) * vector.x / trd)
    let y = delta.y ? forward.y - vector.y : cast(s32, (trb - trd) * vector.y / trd)
    return {x, y}
}

// The division of clause 4.1 to the nearest integer, halves away from zero.
func divideNearest(value, by: s64)->s64 => (value >= 0 ? value + (by >> 1) : value - (by >> 1)) / by

// Whether the direct current of an intra block has its own code, Table 6-25. The quantiser is
// the one the previous macroblock used.
func usesDcCode(threshold, quant: u32)->bool
{
    switch threshold
    {
    case 0: return true
    case 1: return quant < 13
    case 2: return quant < 15
    case 3: return quant < 17
    case 4: return quant < 19
    case 5: return quant < 21
    case 6: return quant < 23
    }

    return false
}

// A level quantised with `from`, as the quantiser `into` would state it, clause 7.4.3.3. The two
// are nearly always the same quantiser, and the level then stands as it is.
#[Swag.Inline]
func rescaleLevel(level, from, into: s32)->s32
{
    return from == into ? level : divideRound(level * from, into)
}

// The division of clause 4.1: to the nearest integer, halves away from zero.
func divideRound(value, by: s32)->s32
{
    if value >= 0
    {
        return (value + by / 2) / by
    }

    return -((-value + by / 2) / by)
}
