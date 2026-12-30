//! Format: MPEG-1 and MPEG-2 video (ISO/IEC 11172-2 and 13818-2) decoder component.
//! Supported: Slices of intra, predicted and bidirectional pictures, skipped macroblocks, concealment vectors, and field transforms.
//! Not supported: Data partitioning and the scalable macroblock syntax.
//! Role: This file owns the slice and macroblock layers and their prediction state.
//
#global namespace Mpeg2
#global internal

using Core, Core.Errors

// Pictures taller than this carry the high bits of their slice positions apart, clause 6.2.4.
const MaxPlainSliceHeight = 2800_u32

// Decodes slices of one picture. Each one is self-contained: it reads the reference frames and
// writes its own macroblocks, so several decoders can share a picture.
struct SliceDecoder
{
    reader:         BitReader
    picture:        *const PictureHeader
    weights:        *const Weights
    scan:           [..] const u8
    frame:          *Frame
    references:     [2, 2] maybe *const Frame     // By direction, then by the parity of the lines read.
    covered:        [*] u8     // One byte a macroblock, set once it is decoded.
    dcPredictors:   [3] s32
    predictors:     [2, 2] Vector     // By vector, then by direction, clause 7.6.3.3.
    vectors:        [2, 2] Vector     // By direction, then by vector.
    fieldSelects:   [2, 2] u32
    dualDifference: Vector
    mode:           MotionMode
    quantiserScale: s32
    previousFlags:  u32     // What the macroblock before a skipped one predicted from.
    mbX:            s32
    mbY:            s32     // In macroblocks of this picture, so of one field in a field picture.
    mbWidth:        s32
    mbHeight:       s32
    codedWidth:     s32
    codedHeight:    s32     // Of the frame, whatever the structure of the picture.
    isMpeg1:        bool
    isFrame:        bool
    is422:          bool
    block:          [64] s16     // Coefficients in the pairs the transform takes, zero between blocks.
    samples:        [64] s16
}

impl SliceDecoder
{
    // Decodes one slice and returns how many macroblocks it covers, clause 6.2.4.
    //
    // `row` is the macroblock row its start code names. An MPEG-2 slice stays in it; an MPEG-1
    // slice can run on to the end of the picture.
    mtd decode(reader: BitReader, row: u32, sequenceHeight: u32)->u32 fail
        where .reader.data keeps reader
    {
        .reader = reader
        if not .isMpeg1 and sequenceHeight > MaxPlainSliceHeight
        {
            // The row the caller found already includes these bits.
            .reader.bitPos += 3
        }

        try .readQuantiser()
        while .reader.flag()
        {
            .reader.bitPos += 8
            if .reader.overran()
            {
                fail InvalidFormatError{"MPEG-2 slice header is truncated"}
            }
        }

        let first   = cast(s32, row) * .mbWidth
        let end     = .isMpeg1 ? .mbWidth * .mbHeight : first + .mbWidth
        var address = first - 1
        var count   = 0_u32
        .resetDc()
        .resetVectors()
        for
        {
            let increment = try .readIncrement()
            if increment >= end - address
            {
                fail InvalidFormatError{"MPEG-2 slice leaves its macroblock row"}
            }

            // The first increment positions the slice; the others count skipped macroblocks.
            if count
            {
                for skipped in 1_s32 until increment
                {
                    try .moveTo(address + skipped)
                    try .skipMacroblock()
                    count += 1
                }
            }

            address += increment
            try .moveTo(address)
            try .decodeMacroblock()
            count += 1
            if .reader.overran()
            {
                fail InvalidFormatError{"MPEG-2 slice is truncated"}
            }

            // A start code follows the slice, or the padding of the payload.
            if not .reader.peek(23)
            {
                return count
            }
        }
    }

    private mtd moveTo(address: s32) fail
    {
        let covered = .covered + address
        if covered[0]
        {
            fail InvalidFormatError{"MPEG-2 slices cover a macroblock twice"}
        }

        covered[0] = 1
        .mbX       = address % .mbWidth
        .mbY       = address / .mbWidth
    }

    private mtd resetDc()
    {
        for index in 3_u64
        {
            .dcPredictors[index] = 128_s32 << .picture.dcPrecision
        }
    }

    private mtd resetVectors() { Memory.clear(ref .predictors, #sizeof(#type [2, 2] Vector)) }

    private mtd readQuantiser() fail
    {
        let code = .reader.read(5)
        if not code
        {
            fail InvalidFormatError{"MPEG-2 slice states a zero quantiser"}
        }

        .quantiserScale = .picture.nonLinearScale ? cast(s32, NonLinearQuantiserScale[code]) : cast(s32, code) * 2
    }

    private mtd readIncrement()->s32 fail
    {
        var total = 0_s32
        for
        {
            var value: s32
            if not .reader.code(AddressIncrements, AddressIncrementBits, ref value) or
               (value == AddressIncrementStuffing and not .isMpeg1) or
               .reader.overran()
            {
                fail InvalidFormatError{"MPEG-2 slice states an unknown macroblock address"}
            }

            if value == AddressIncrementEscape
            {
                // The caller compares the total with the picture size, which bounds the escapes.
                total += 33
                if total > .mbWidth * .mbHeight
                {
                    fail InvalidFormatError{"MPEG-2 slice leaves its macroblock row"}
                }
            }
            else if value != AddressIncrementStuffing
            {
                return total + value
            }
        }
    }

    // Predicts a macroblock the slice passes over, clause 7.6.6.
    private mtd skipMacroblock() fail
    {
        .resetDc()
        .mode = .isFrame ? .Frame : .Field
        let parity = .picture.structure == StructureBottom ? 1_u32 : 0_u32
        switch .picture.kind
        {
        case PicturePredicted:
            .resetVectors()
            .vectors[0, 0]      = {}
            .fieldSelects[0, 0] = parity
            try .predict(MbForward)

        case PictureBidirectional:

            // It repeats the directions and the vectors of the one before.
            if .previousFlags & MbIntra
            {
                fail InvalidFormatError{"MPEG-2 slice skips a macroblock after an intra one"}
            }

            for direction in 2_u64
            {
                .vectors[direction, 0]      = .predictors[0, direction]
                .fieldSelects[direction, 0] = parity
            }

            try .predict(.previousFlags)

        default:
            fail InvalidFormatError{"MPEG-2 intra picture skips a macroblock"}
        }
    }

    private mtd decodeMacroblock() fail
    {
        var coded: s32
        if not .reader.code(macroblockTypes(.picture.kind), MacroblockTypeBits, ref coded)
        {
            fail InvalidFormatError{"MPEG-2 macroblock states an unknown type"}
        }

        let flags     = cast(u32, coded)
        let isIntra   = (flags & MbIntra) != 0
        let hasMotion = (flags & (MbForward | MbBackward)) != 0
        .mode = .isFrame ? .Frame : .Field
        if hasMotion
        {
            try .readMotionMode()
        }

        var usesFieldTransform: bool
        if .isFrame and not .picture.framePredFrameDct and flags & (MbIntra | MbPattern)
        {
            usesFieldTransform = .reader.flag()
        }

        if flags & MbQuant
        {
            try .readQuantiser()
        }

        if isIntra
        {
            if .picture.concealmentVectors
            {
                // The vectors only help a decoder that lost the macroblock. They still predict
                // those of the next one.
                try .readVectors(0)
                if not .reader.flag()
                {
                    fail InvalidFormatError{"MPEG-2 concealment vector has no marker bit"}
                }
            }
            else
            {
                .resetVectors()
            }
        }
        else
        {
            .resetDc()
            try .predictMacroblock(flags)
        }

        // The chroma blocks of 4:2:2 past the first two have their bits after the shared ones.
        let blocks = .is422 ? 8_u32 : 6_u32
        var pattern: u32
        if isIntra
        {
            pattern = (1 << blocks) - 1
        }
        else if flags & MbPattern
        {
            pattern = try .readPattern()
        }

        .previousFlags = flags & (MbIntra | MbForward | MbBackward)
        for index in blocks
        {
            if pattern & (1 << (blocks - 1 - index))
            {
                try .reconstructBlock(index, isIntra, usesFieldTransform)
            }
        }
    }

    private mtd readMotionMode() fail
    {
        if .isFrame and .picture.framePredFrameDct
        {
            return
        }

        switch .reader.read(2)
        {
        case 1:  .mode = .Field
        case 2:  .mode = .isFrame ? .Frame : .Split
        case 3:  .mode = .DualPrime
        default: fail InvalidFormatError{"MPEG-2 macroblock states a reserved motion type"}
        }

        // Clause 7.6.1 reserves it for predicted pictures whose references are the last fields.
        if .mode == .DualPrime and .picture.kind != PicturePredicted
        {
            fail InvalidFormatError{"MPEG-2 bidirectional picture uses dual-prime prediction"}
        }
    }

    private mtd predictMacroblock(flags: u32) fail
    {
        for direction in 2_u64
        {
            if flags & (direction ? MbBackward : MbForward)
            {
                try .readVectors(direction)
            }
        }

        if flags & (MbForward | MbBackward)
        {
            try .predict(flags)
            return
        }

        // A predicted macroblock without a vector repeats the reference in place, clause 7.6.3.5.
        .resetVectors()
        .vectors[0, 0]      = {}
        .fieldSelects[0, 0] = .picture.structure == StructureBottom ? 1_u32 : 0_u32
        try .predict(MbForward)
    }

    private mtd readPattern()->u32 fail
    {
        var coded: s32
        if not .reader.code(BlockPatterns, BlockPatternBits, ref coded)
        {
            fail InvalidFormatError{"MPEG-2 macroblock states an unknown block pattern"}
        }

        let pattern = .is422 ? (cast(u32, coded) << 2) | .reader.read(2) : cast(u32, coded)
        if not pattern
        {
            fail InvalidFormatError{"MPEG-2 macroblock codes an empty block pattern"}
        }

        return pattern
    }

    private mtd reconstructBlock(index: u32, isIntra, usesFieldTransform: bool) fail
    {
        // Four luma blocks, then blue and red chroma in turn, one pair for each half of a 4:2:2
        // macroblock.
        let component  = index < 4 ? 0_u64 : cast(u64, 1 + (index & 1))
        let across     = component ? 0_u64 : cast(u64, index & 1)
        let down       = component ? cast(u64, (index - 4) >> 1) : cast(u64, index >> 1)
        let lineStride = .frame.strides[component]

        // A field picture owns every second line of the frame.
        let step    = .isFrame ? 1_u64 : 2_u64
        let parity  = .picture.structure == StructureBottom ? 1_u64 : 0_u64
        let mbRows  = component and not .is422 ? 8_u64 : 16_u64
        let mbSize  = component ? 8_u64 : 16_u64
        var line    = parity + cast(u64, .mbY) * mbRows * step
        var stride  = lineStride * step
        let isSplit = usesFieldTransform and mbRows == 16
        if isSplit
        {
            // Each block holds the lines of one field.
            line   += down
            stride *= 2
        }
        else
        {
            line += down * 8 * step
        }

        let start  = line * lineStride + cast(u64, .mbX) * mbSize + across * 8
        let target = .frame.planes[component].toSlice()[start until .frame.planes[component].count]
        if isIntra
        {
            try .readBlock!{true}(component)
            .writeBlock!{true}(target, stride)
        }
        else
        {
            try .readBlock!{false}(component)
            .writeBlock!{false}(target, stride)
        }
    }
}
