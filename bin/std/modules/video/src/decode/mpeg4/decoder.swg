//! Format: MPEG-4 Part 2 (Simple and Advanced Simple Profile) decoder component.
//! Supported: Rectangular 8-bit 4:2:0 video object layers: I, P and B video object planes, half-sample motion, four motion vectors a macroblock, unrestricted vectors, intra AC/DC prediction, and both the H.263 and MPEG quantisers.
//! Not supported: Quarter-sample motion, global motion compensation, interlacing, data partitioning, reversible codes, sprites, and arbitrary object shapes.
//! Role: This file owns decoder state, the macroblock layer, intra prediction, and picture reconstruction.
//
#global namespace Mpeg4
#global internal

using Core, Core.Errors, Pixel

// What a neighbour that is missing, or not intra, contributes to a prediction, clause 7.4.3.1.
const DefaultNeighbourDc = 1024_s32

// What a block outside the picture or the video packet predicts with: the default direct
// current and no coefficients, which predict nothing whatever its quantiser.
private var OutsideBlock = BlockState{dc: DefaultNeighbourDc}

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
    vectors: [4] Vector
    intra:   bool
    coded:   bool
}

// Decodes one MPEG-4 Part 2 elementary stream, one plane at a time.
#[Swag.NoCopy]
struct Decoder
{
    layer:          Layer
    anchorOld:      Frame     // The older of the two planes a bidirectional one sits between.
    anchorNew:      Frame     // The last intra or predicted plane, which a predicted one refers to.
    current:        Frame
    blocks:         Array!{BlockState}     // Six per macroblock, in decoding order.
    macroblocks:    Array!{MacroblockState}
    coLocated:      Array!{MacroblockState}     // The macroblocks of `anchorNew`, for the direct mode.
    quant:          u32
    packetStart:    u64     // The first macroblock of the packet being read.
    anchors:        u32     // How many anchors have been decoded, saturating at two.
    timeBase:       s64     // The stream clock, clause 6.3.5, in time-increment units.
    lastTimeBase:   s64
    anchorTime:     s64        // Stream time of the newer anchor.
    anchorSpan:     s64        // Stream time between the two anchors.
    planeSpan:      s64        // Stream time from the older anchor to this plane.
    forward:        Vector     // The running vector predictors of a bidirectional plane.
    backward:       Vector
    sampleAt:       u64     // Where in the access unit the next plane is looked for.
    planesInSample: u32
    leadingB:       u64      // Pictures that need an anchor before the current decode point.
    pictureTime:    s64      // Stream time of the picture just produced.
    paddingOwed:    u32      // Padding planes a sample that carried two pictures still owes.
    showsCurrent:   bool     // The last plane decoded is in `current` rather than in an anchor.
}

impl Decoder
{
    // Reads the setup headers a container carries beside the stream.
    mtd configure(config: [..] const u8) fail
    {
        discard try .readStartCodes(config, null)
        if not .layer.configured
        {
            fail InvalidFormatError{"MPEG-4 decoder configuration holds no video object layer"}
        }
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

            at = nextStartCode(bytes, body)
        }

        return -1
    }

    // Starts reading one access unit.
    mtd beginSample()
    {
        .sampleAt       = 0
        .planesInSample = 0
    }

    // Reads planes of the access unit until one produces a picture, and says whether one did.
    //
    // A sample can carry more than one plane, so a caller asks again, handing the same bytes back
    // each time, until the answer is no.
    mtd nextPicture(bytes: [..] const u8)->bool fail
    {
        while true
        {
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

            if header.codingType == VopSprite
            {
                fail UnsupportedFormatError{"video decoder does not read MPEG-4 sprite planes"}
            }

            if header.codingType == VopPredicted and not .anchors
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
        .sampleAt       = 0
        .planesInSample = 0
        .paddingOwed    = 0
        .leadingB       = 0
    }

    // The state of one block of one macroblock, or the default when it is outside the picture
    // or the video packet.
    mtd const neighbour(mbX, mbY: s32, block: u64)->*const BlockState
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
        .quant       = active.quant
        .packetStart = 0
        .forward     = {}
        .backward    = {}

        let columns = cast(u64, .layer.mbWidth)
        let total   = columns * cast(u64, .layer.mbHeight)
        var index   = 0_u64
        while index < total
        {
            // A predicted macroblock with a leading one spends that bit alone. A run of
            // eight ones therefore cannot contain a video packet boundary.
            if active.codingType == VopPredicted and
               (reader.bitPos & 7) == 0 and
               reader.bitPos + 8 <= reader.bitEnd and
               reader.data![reader.bitPos >> 3] == 0xFF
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
                    .forward     = {}
                    .backward    = {}
                    if index >= total
                    {
                        break
                    }
                }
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

        return cast(u32, (reader.data![at >> 3] >> (7 - cast(u32, (at & 7))))) & 1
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

        var coded = true
        if header.codingType == VopPredicted and reader.bit() != 0
        {
            coded = false
        }

        if not coded
        {
            // A macroblock the plane did not code repeats what the reference holds, unmoved.
            .copyMacroblock(ref .anchorNew, mbX, mbY)
            .clearBlockState(mbIndex)
            return
        }

        var mbType = TypeStuffing
        var cbpc   = 0_u32
        for 64_u32
        {
            let tree:   [..] const s16 = header.codingType == VopIntra ? McbpcITree : McbpcPTree
            let types:  [..] const u8  = header.codingType == VopIntra ? McbpcIType : McbpcPType
            let chroma: [..] const u8  = header.codingType == VopIntra ? McbpcICbpc : McbpcPCbpc
            let entry = reader.decodePrefixed(header.codingType == VopIntra ? McbpcIPrefixes : McbpcPPrefixes, tree)
            if entry < 0
            {
                fail InvalidFormatError{"MPEG-4 macroblock states no coded block pattern"}
            }

            mbType = cast(u32, types[cast(u64, entry)])
            cbpc   = cast(u32, chroma[cast(u64, entry)])
            if mbType != TypeStuffing
            {
                break
            }
        }

        if mbType == TypeStuffing
        {
            fail InvalidFormatError{"MPEG-4 plane stuffs where a macroblock belongs"}
        }

        let intra  = mbType == TypeIntra or mbType == TypeIntraQ
        var acPred = false
        if intra
        {
            acPred = reader.bit() != 0
        }

        let cbpyEntry = reader.decodePrefixed(CbpyPrefixes, CbpyTree)
        if cbpyEntry < 0
        {
            fail InvalidFormatError{"MPEG-4 macroblock states no luminance block pattern"}
        }

        let cbpy = cast(u32, (intra ? CbpyIntra[cast(u64, cbpyEntry)] : CbpyInter[cast(u64, cbpyEntry)]))

        if mbType == TypeInterQ or mbType == TypeIntraQ
        {
            let delta = cast(s32, DquantDelta[cast(u64, reader.read(2))])
            .quant = cast(u32, Math.clamp(cast(s32, .quant) + delta, 1_s32, 31_s32))
        }

        state.intra = intra
        state.coded = true

        if not intra
        {
            let count = mbType == TypeInter4V ? 4_u64 : 1_u64
            for index in count
            {
                var vector: Vector
                let predicted = .predictVector(mbX, mbY, index, mbType == TypeInter4V)
                if not readVectorDelta(reader, header.fcodeForward, ref vector)
                {
                    fail InvalidFormatError{"MPEG-4 macroblock states no motion vector"}
                }

                state.vectors[index].x = wrapVector(predicted.x + vector.x, header.fcodeForward)
                state.vectors[index].y = wrapVector(predicted.y + vector.y, header.fcodeForward)
            }

            if count == 1
            {
                for index in 1 until 4_u64
                {
                    state.vectors[index] = state.vectors[0]
                }
            }

            .predictMacroblock(mbX, mbY, state, header.rounding)
        }

        // The six blocks, luminance first, in the order the pattern names them.
        let pattern = (cbpy << 2) | cbpc
        for block in 6_u64
        {
            let coded6 = (pattern & (32 >> block)) != 0
            try .decodeBlock(reader, header, mbX, mbY, block, intra, acPred, coded6)
        }

        if reader.overran()
        {
            fail InvalidFormatError{"MPEG-4 plane is truncated"}
        }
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
            .forward  = {}
            .backward = {}
        }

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

        var kind    = TypeDirect
        var pattern = 0_u32
        var delta:      Vector
        var mvForward:  Vector
        var mvBackward: Vector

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
                pattern = reader.read(6)
            }

            // The quantiser moves only when the macroblock carries something to quantise.
            if kind != TypeDirect and pattern and reader.bit() != 0
            {
                let step = reader.bit() != 0 ? 2_s32 : -2_s32
                .quant = cast(u32, Math.clamp(cast(s32, .quant) + step, 1_s32, 31_s32))
            }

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
                // A bidirectional plane predicts each direction from the macroblock before it,
                // not from a median, clause 7.6.6.
                if kind == TypeForward or kind == TypeInterpolated
                {
                    var step: Vector
                    if not readVectorDelta(reader, header.fcodeForward, ref step)
                    {
                        fail InvalidFormatError{"MPEG-4 macroblock states no forward vector"}
                    }

                    .forward.x = wrapVector(.forward.x + step.x, header.fcodeForward)
                    .forward.y = wrapVector(.forward.y + step.y, header.fcodeForward)
                    mvForward  = .forward
                }

                if kind == TypeBackward or kind == TypeInterpolated
                {
                    var step: Vector
                    if not readVectorDelta(reader, header.fcodeBackward, ref step)
                    {
                        fail InvalidFormatError{"MPEG-4 macroblock states no backward vector"}
                    }

                    .backward.x = wrapVector(.backward.x + step.x, header.fcodeBackward)
                    .backward.y = wrapVector(.backward.y + step.y, header.fcodeBackward)
                    mvBackward  = .backward
                }
            }
        }

        if kind == TypeDirect
        {
            .predictDirect(mbX, mbY, delta, header.rounding)
        }
        else
        {
            .predictBidirectional(mbX, mbY, kind, mvForward, mvBackward, header.rounding)
        }

        // A bidirectional macroblock is never intra, so its blocks carry a residual or nothing.
        for block in 6_u64 where (pattern & (32 >> block)) != 0
        {
            try .decodeBlock(reader, header, mbX, mbY, block, false, false, true)
        }

        if reader.overran()
        {
            fail InvalidFormatError{"MPEG-4 plane is truncated"}
        }
    }

    // Predicts one macroblock from one anchor or from both.
    mtd predictBidirectional(mbX, mbY: s32, kind: u32, mvForward, mvBackward: Vector, rounding: u32)
    {
        var vectors: [4] Vector
        if kind != TypeBackward
        {
            for index in 4_u64
            {
                vectors[index] = mvForward
            }

            .predictFrom(ref .anchorOld, mbX, mbY, vectors, rounding, false)
        }

        if kind != TypeForward
        {
            for index in 4_u64
            {
                vectors[index] = mvBackward
            }

            .predictFrom(ref .anchorNew, mbX, mbY, vectors, rounding, kind == TypeInterpolated)
        }
    }

    // Predicts one macroblock the way the plane that follows it moved, clause 7.6.7.
    mtd predictDirect(mbX, mbY: s32, delta: Vector, rounding: u32)
    {
        let mbIndex = cast(u64, mbY) * cast(u64, .layer.mbWidth) + cast(u64, mbX)
        let source  = ref .coLocated[mbIndex]
        let trd     = .anchorSpan
        let trb     = .planeSpan
        if trd <= 0
        {
            return
        }

        // The scaling divides, and the four blocks of a co-located macroblock that coded one
        // vector share its result.
        var forward:  [4] Vector
        var backward: [4] Vector
        var lastMv:   Vector
        for block in 4_u64
        {
            var mv: Vector
            if not source.intra
            {
                mv = source.vectors[block]
            }

            if block and mv.x == lastMv.x and mv.y == lastMv.y
            {
                forward[block]  = forward[block - 1]
                backward[block] = backward[block - 1]
                continue
            }

            lastMv = mv
            forward[block].x  = cast(s32, ((trb * cast(s64, mv.x)) / trd)) + delta.x
            forward[block].y  = cast(s32, ((trb * cast(s64, mv.y)) / trd)) + delta.y
            backward[block].x = not delta.x ? cast(s32, (((trb - trd) * cast(s64, mv.x)) / trd)) : forward[block].x - mv.x
            backward[block].y = not delta.y ? cast(s32, (((trb - trd) * cast(s64, mv.y)) / trd)) : forward[block].y - mv.y
        }

        .predictFrom(ref .anchorOld, mbX, mbY, forward, rounding, false)
        .predictFrom(ref .anchorNew, mbX, mbY, backward, rounding, true)
    }

    // Fills one macroblock from one anchor, either outright or averaged into what is there.
    mtd predictFrom(anchor: *Frame, mbX, mbY: s32, vectors: [4] Vector, rounding: u32, average: bool)
    {
        let lumaAt   = anchor.lumaOrigin()
        let chromaAt = anchor.chromaOrigin()
        let x        = mbX * 16
        let y        = mbY * 16

        if sameVectors(vectors)
        {
            let target = .current.lumaOrigin() + cast(u64, y) * .current.strideLuma + cast(u64, x)
            if average
            {
                compensate!{16, true}(.current.luma.storage() + target, .current.strideLuma, anchor.luma.storage(), lumaAt, anchor.strideLuma, x, y, vectors[0], rounding, anchor.width, anchor.height)
            }
            else
            {
                compensate!{16, false}(.current.luma.storage() + target, .current.strideLuma, anchor.luma.storage(), lumaAt, anchor.strideLuma, x, y, vectors[0], rounding, anchor.width, anchor.height)
            }
        }
        else
        {
            for block in 4_u64
            {
                let bx     = x + cast(s32, (block & 1)) * 8
                let by     = y + cast(s32, (block >> 1)) * 8
                let target = .current.lumaOrigin() + cast(u64, by) * .current.strideLuma + cast(u64, bx)
                if average
                {
                    compensate!{8, true}(.current.luma.storage() + target, .current.strideLuma, anchor.luma.storage(), lumaAt, anchor.strideLuma, bx, by, vectors[block], rounding, anchor.width, anchor.height)
                }
                else
                {
                    compensate!{8, false}(.current.luma.storage() + target, .current.strideLuma, anchor.luma.storage(), lumaAt, anchor.strideLuma, bx, by, vectors[block], rounding, anchor.width, anchor.height)
                }
            }
        }

        let chroma = chromaVector(vectors)
        let cx     = mbX * 8
        let cy     = mbY * 8
        let target = .current.chromaOrigin() + cast(u64, cy) * .current.strideChroma + cast(u64, cx)
        for plane in 2_u32
        {
            let from = plane == 0 ? anchor.chromaB.storage() : anchor.chromaR.storage()
            let into = plane == 0 ? .current.chromaB.storage() : .current.chromaR.storage()
            if average
            {
                compensate!{8, true}(into + target, .current.strideChroma, from, chromaAt, anchor.strideChroma, cx, cy, chroma, rounding, anchor.width / 2, anchor.height / 2)
            }
            else
            {
                compensate!{8, false}(into + target, .current.strideChroma, from, chromaAt, anchor.strideChroma, cx, cy, chroma, rounding, anchor.width / 2, anchor.height / 2)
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
                candidates[slot] = state.vectors[fourVectors ? which : 0]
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
            candidates[slot] = state.vectors[which]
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
        result.x = median(candidates[0].x, candidates[1].x, candidates[2].x)
        result.y = median(candidates[0].y, candidates[1].y, candidates[2].y)
        return result
    }

    // Copies eight adjacent skipped P macroblocks in one group of scanline spans.
    private mtd copyUncodedRun(index, x, y: u64)
    {
        let lumaAt = .current.lumaOrigin() + y * 16 * .current.strideLuma + x * 16
        for row in 16_u64
        {
            let at = lumaAt + row * .current.strideLuma
            Memory.copy(.current.luma.storage() + at, .anchorNew.luma.storage() + at, 8 * 16)
        }

        let chromaAt = .current.chromaOrigin() + y * 8 * .current.strideChroma + x * 8
        for row in 8_u64
        {
            let at = chromaAt + row * .current.strideChroma
            Memory.copy(.current.chromaB.storage() + at, .anchorNew.chromaB.storage() + at, 8 * 8)
            Memory.copy(.current.chromaR.storage() + at, .anchorNew.chromaR.storage() + at, 8 * 8)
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
            Math.Simd.store(.current.luma.storage() + at, Math.Simd.load(anchor.luma.storage() + at))
        }

        let chromaAt = .current.chromaOrigin() + y * 8 * .current.strideChroma + x * 8
        for row in 8_u64
        {
            let at = chromaAt + row * .current.strideChroma
            cast([*] u64, .current.chromaB.storage() + at)[0] = cast([*] const u64, anchor.chromaB.storage() + at)[0]
            cast([*] u64, .current.chromaR.storage() + at)[0] = cast([*] const u64, anchor.chromaR.storage() + at)[0]
        }
    }

    // Fills one macroblock of the current picture from the reference it points at.
    mtd predictMacroblock(mbX, mbY: s32, state: *const MacroblockState, rounding: u32)
    {
        if not .anchors
        {
            return
        }

        let lumaAt   = .anchorNew.lumaOrigin()
        let chromaAt = .anchorNew.chromaOrigin()
        let x        = mbX * 16
        let y        = mbY * 16

        if sameVectors(state.vectors)
        {
            let target = .current.lumaOrigin() + cast(u64, y) * .current.strideLuma + cast(u64, x)
            compensate!{16, false}(.current.luma.storage() + target, .current.strideLuma, .anchorNew.luma.storage(), lumaAt, .anchorNew.strideLuma, x, y, state.vectors[0], rounding, .anchorNew.width, .anchorNew.height)
        }
        else
        {
            for block in 4_u64
            {
                let bx     = x + cast(s32, (block & 1)) * 8
                let by     = y + cast(s32, (block >> 1)) * 8
                let target = .current.lumaOrigin() + cast(u64, by) * .current.strideLuma + cast(u64, bx)
                compensate!{8, false}(.current.luma.storage() + target, .current.strideLuma, .anchorNew.luma.storage(), lumaAt, .anchorNew.strideLuma, bx, by, state.vectors[block], rounding, .anchorNew.width, .anchorNew.height)
            }
        }

        var vectors: [4] Vector = state.vectors
        let chroma = chromaVector(vectors)
        let cx     = mbX * 8
        let cy     = mbY * 8
        let target = .current.chromaOrigin() + cast(u64, cy) * .current.strideChroma + cast(u64, cx)
        compensate!{8, false}(.current.chromaB.storage() + target, .current.strideChroma, .anchorNew.chromaB.storage(), chromaAt, .anchorNew.strideChroma, cx, cy, chroma, rounding, .anchorNew.width / 2, .anchorNew.height / 2)
        compensate!{8, false}(.current.chromaR.storage() + target, .current.strideChroma, .anchorNew.chromaR.storage(), chromaAt, .anchorNew.strideChroma, cx, cy, chroma, rounding, .anchorNew.width / 2, .anchorNew.height / 2)
    }

    // Decodes one block and writes its samples, clause 6.3.7.3.
    #[Swag.Inline]
    mtd decodeBlock(reader: *BitReader, header: *const PlaneHeader, mbX, mbY: s32, block: u64, intra, acPred, coded: bool) fail
    {
        if intra
        {
            try .decodeIntraBlock(reader, header, mbX, mbY, block, acPred, coded)
        }
        else
        {
            try .decodeInterBlock(reader, mbX, mbY, block, coded)
        }
    }

    // Decodes one block that predicts from its neighbours rather than from another picture,
    // clause 7.4.3.
    private mtd decodeIntraBlock(reader: *BitReader, header: *const PlaneHeader, mbX, mbY: s32, block: u64, acPred, coded: bool) fail
    {
        let mbIndex = cast(u64, mbY) * cast(u64, .layer.mbWidth) + cast(u64, mbX)
        let isLuma  = block < 4
        let state   = ref .blocks[mbIndex * 6 + block]
        let quant   = cast(u8, .quant)

        let separateDc = usesDcCode(header.intraDcThreshold, .quant)
        var dcDelta    = 0_s32
        var fromAbove  = false
        var scaler     = 1_u32
        var left:   *const BlockState
        var above:  *const BlockState
        var corner: *const BlockState

        // The three neighbours of figure 7-6, then the direction of clause 7.4.3.1.
        let own = cast([*] const BlockState, ref .blocks[mbIndex * 6])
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
        if separateDc
        {
            let tree:  [..] const s16 = isLuma ? DcLumaTree : DcChromaTree
            let sizes: [..] const u8  = isLuma ? DcLumaSize : DcChromaSize
            let entry = reader.decodePrefixed(isLuma ? DcLumaPrefixes : DcChromaPrefixes, tree)
            if entry < 0
            {
                fail InvalidFormatError{"MPEG-4 intra block states no direct-current width"}
            }

            let size = cast(u32, sizes[cast(u64, entry)])
            if size
            {
                var value = cast(s32, reader.read(size))
                if (value & (1_s32 << (size - 1))) == 0
                {
                    value -= (1_s32 << size) - 1
                }

                if size > 8
                {
                    try reader.marker()
                }

                dcDelta = value
            }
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
                Math.Simd.storeLow8(destination.pixels + row * destination.stride, samples)
            }

            return
        }

        // The levels go in the sixteen-bit pairs the transform takes.
        var levels: [64] s16
        levels[0] = cast(s16, dcDelta)

        if coded
        {
            let scan: [..] const u8 = not acPred ? ScanZigzagPaired
                                      : (fromAbove ? ScanAlternateHorizontalPaired : ScanAlternateVerticalPaired)
            try readCoefficients(reader, false, scan.buffer, separateDc ? 1_u64 : 0_u64, levels.buffer, 1, 0)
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
    private mtd decodeInterBlock(reader: *BitReader, mbX, mbY: s32, block: u64, coded: bool) fail
    {
        let mbIndex = cast(u64, mbY) * cast(u64, .layer.mbWidth) + cast(u64, mbX)
        .blocks[mbIndex * 6 + block].intra = false
        if not coded
        {
            return
        }

        // The H.263 method scales each level as it is read; the MPEG one needs the whole block.
        var samples: [64] s16
        var levels:  [64] s16
        if .layer.quantType
        {
            try readCoefficients(reader, true, ScanZigzagPaired.buffer, 0, levels.buffer, 1, 0)
            dequantiseWeightedPaired(ref levels, ref .layer.interPairs, .quant, false)
        }
        else
        {
            let quant = cast(s32, .quant)
            try readCoefficients(reader, true, ScanZigzagPaired.buffer, 0, levels.buffer, quant * 2, quant - (quant & 1 ? 0 : 1))
        }

        inverseTransformPaired(ref levels, ref samples)

        .writeBlock(mbX, mbY, block, ref samples, false)
    }

    #[Swag.Inline]
    private mtd blockDestination(mbX, mbY: s32, block: u64)->{pixels: [*] u8, stride: u64}
    {
        if block < 4
        {
            let x      = cast(u64, mbX) * 16 + (block & 1) * 8
            let y      = cast(u64, mbY) * 16 + (block >> 1) * 8
            let stride = .current.strideLuma
            let at     = .current.lumaOrigin() + y * stride + x
            return {.current.luma.storage() + at, stride}
        }

        let x      = cast(u64, mbX) * 8
        let y      = cast(u64, mbY) * 8
        let stride = .current.strideChroma
        let plane  = block == 4 ? .current.chromaB.storage() : .current.chromaR.storage()
        let at     = .current.chromaOrigin() + y * stride + x
        return {plane + at, stride}
    }

    // Writes one reconstructed block, either outright or on top of what motion left.
    mtd writeBlock(mbX, mbY: s32, block: u64, samples: *const ([64] s16), intra: bool)
    {
        let destination = .blockDestination(mbX, mbY, block)
        let stride      = destination.stride
        let rows        = (deref samples).buffer

        // Two rows fill one register once the unsigned pack has clamped them to the byte range.
        if intra
        {
            for pair in 4_u64
            {
                let first  = Math.Simd.load(rows + pair * 16)
                let second = Math.Simd.load(rows + pair * 16 + 8)
                storePixelPair(destination.pixels + pair * 2 * stride, stride, Math.Simd.packUnsigned(first, second))
            }

            return
        }

        for pair in 4_u64
        {
            let line   = destination.pixels + pair * 2 * stride
            let first  = Math.Simd.load(rows + pair * 16) + cast #bit(Math.Simd.S16x8, Math.Simd.widenLow(loadPixels(line)))
            let second = Math.Simd.load(rows + pair * 16 + 8) + cast #bit(Math.Simd.S16x8, Math.Simd.widenLow(loadPixels(line + stride)))
            storePixelPair(line, stride, Math.Simd.packUnsigned(first, second))
        }
    }
}

// Whether the direct current of an intra block has its own code, Table 6-25.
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
