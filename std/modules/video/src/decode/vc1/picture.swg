#global #[Swag.StrictSafety]
//! Format: VC-1 (SMPTE ST 421) decoder component.
//! Supported: The picture and field headers of every profile, picture type and coding mode.
//! Not supported: This file does not decode macroblocks.
//! Role: This file owns what one picture states before its macroblocks.
//
#global namespace Vc1
#global internal

using Core, Core.Errors

using Mpeg2

enum PictureCoding: u8
{
    Progressive
    Frame     // Both fields in one picture, whose macroblocks choose between frame and field coding.
    Field     // Two pictures, one a field.
}

enum PictureType: u8
{
    Intra
    Predicted
    Bidirectional
    BidirectionalIntra     // An intra picture no other one refers to.
}

enum MotionMode: u8
{
    Bilinear     // One vector in half samples, with bilinear interpolation.
    One          // One vector in quarter samples.
    Half         // One vector in half samples.
    Mixed        // One or four vectors in quarter samples.
}

// Edges of the picture whose macroblocks use the second quantizer.
const EdgeLeft   = 1_u8
const EdgeTop    = 2_u8
const EdgeRight  = 4_u8
const EdgeBottom = 8_u8

// Transform of a block. The two middle ones halve its height or its width.
const Transform8x8 = 0_u8
const Transform8x4 = 1_u8
const Transform4x8 = 2_u8
const Transform4x4 = 3_u8

// A change of the levels of a reference field, section 8.3.8.
struct IntensityChange
{
    isUsed: bool
    scale:  s32
    shift:  s32
}

struct PictureHeader
{
    // Header of the frame.
    coding:      PictureCoding
    kinds:       [2] PictureType     // Of the two fields, or of the picture twice.
    isSkipped:   bool     // The picture repeats its reference.
    topFirst:    bool = true
    isReduced:   bool     // The samples are coded over half their range.
    rounding:    s32
    resolution:  u32     // Bit 0 halves the width and bit 1 the height, table 38. It holds up to the next intra picture.
    refDistance: s32
    numerator:   s32     // BFRACTION.
    denominator: s32

    // Header of the picture, or of one of the fields.
    kind:           PictureType
    isSecond:       bool     // The second field of the frame.
    isBottom:       bool     // A bottom field.
    quantIndex:     u32
    quantizer:      s32
    halfStep:       s32
    isUniform:      bool
    range:          u32      // MVRANGE.
    wideX:          bool     // DMVRANGE.
    wideY:          bool
    mode:           MotionMode
    changes:        [2] IntensityChange     // For the top and the bottom field, or for the frame twice.
    twoFields:      bool     // Vectors refer to the two last reference fields.
    farField:       bool     // The only reference field is the second to last one.
    fourVectors:    bool     // Macroblocks of an interlaced frame can have four vectors.
    motionTable:    u32
    patternTable:   u32
    modeTable:      u32
    twoTable:       u32
    fourTable:      u32
    transform:      u8
    fixedTransform: bool     // `transform` holds for the whole picture.
    lumaSet:        u32
    chromaSet:      u32
    dcTable:        u32

    // Quantizer of each macroblock, section 7.1.1.31.
    altQuantizer:  s32
    altEdges:      u8
    eachQuantizer: bool     // Macroblocks state their quantizer.
    twoQuantizers: bool     // They state it with one bit.

    // Overlap smoothing.
    overlaps:     bool     // Every macroblock takes part.
    overlapFlags: bool     // `overlapPlane` tells the macroblocks that do.

    // Flags of the macroblocks.
    fourPlane:       BitPlane
    skipPlane:       BitPlane
    directPlane:     BitPlane
    predictionPlane: BitPlane     // ACPRED.
    overlapPlane:    BitPlane
    fieldPlane:      BitPlane     // FIELDTX.
    forwardPlane:    BitPlane
}

impl PictureHeader
{
    mtd const isIntra()->bool         => .kind == .Intra or .kind == .BidirectionalIntra
    mtd const isBidirectional()->bool => .kind == .Bidirectional

    // Reports whether the vectors of a field count halves of a sample.
    mtd const isHalf()->bool => .mode == .Bilinear or .mode == .Half

    // Reports whether intra blocks are smoothed before they become samples.
    mtd const isSmoothed()->bool => .overlaps or .overlapFlags

    // Reports whether other pictures refer to this one.
    mtd const isReference()->bool => .kinds[0] == .Intra or .kinds[0] == .Predicted

    // Reads the header of a picture of the simple or main profile, tables 16, 17, 19 and 21.
    mtd readMain(bits: *Mpeg2.BitReader, sequence: *const Sequence, tables: *const CodeTables) fail
        where ends .skipPlane.flags
        where ends .predictionPlane.flags
        where ends .overlapPlane.flags
        where ends .forwardPlane.flags
        where ends .fieldPlane.flags
        where ends .fourPlane.flags
        where ends .directPlane.flags
    {
        try .readMainKind(bits, sequence)
        if .isIntra()
        {
            // An estimate of the buffer of the encoder.
            bits.bitPos += 7
        }

        try .readQuantizer(bits, sequence)
        .range = sequence.extendedMotion ? readUnary(bits, 3) : 0
        if not sequence.resizes
        {
            .resolution = 0
        }
        else if .kind != .Bidirectional and .kind != .BidirectionalIntra
        {
            .resolution = bits.read(2)
        }

        try .readTools(bits, sequence, tables)
    }

    // Reads the start of that header, which tells what the picture refers to.
    mtd readMainKind(bits: *Mpeg2.BitReader, sequence: *const Sequence) fail
    {
        .coding    = .Progressive
        .isSkipped = false
        .topFirst  = true
        if sequence.hintsInterpolation
        {
            bits.bitPos += 1
        }

        bits.bitPos += 2
        .isReduced  = sequence.rangeReduction and bits.flag()
        .kind       = .Intra
        if bits.flag()
        {
            .kind = .Predicted
        }
        else if sequence.bidirectional and not bits.flag()
        {
            .kind = try .readFraction(bits, canBeIntra: true) ? .Bidirectional : .BidirectionalIntra
        }

        .kinds[0] = .kind
        .kinds[1] = .kind
    }

    // Reads the start of a picture header of the advanced profile, which tells what it refers to.
    mtd readAdvancedKind(bits: *Mpeg2.BitReader, sequence: *const Sequence)
    {
        const Codings = [PictureCoding.Progressive, .Frame, .Field]
        const Kinds   = [PictureType.Predicted, .Bidirectional, .Intra, .BidirectionalIntra]
        .coding     = sequence.interlaced ? Codings[readUnary(bits, 2)] : .Progressive
        .isSkipped  = false
        .isReduced  = false
        .resolution = 0
        if .coding == .Field
        {
            // Table 105.
            let kinds   = bits.read(3)
            let isSpare = kinds & 4 != 0
            let intra   = isSpare ? PictureType.BidirectionalIntra : .Intra
            let other   = isSpare ? PictureType.Bidirectional : .Predicted
            .kinds[0] = (kinds & 2 != 0) != isSpare ? other : intra
            .kinds[1] = (kinds & 1 != 0) != isSpare ? other : intra
        }
        else
        {
            let code = readUnary(bits, 4)
            .isSkipped = code == 4
            .kinds[0]  = .isSkipped ? PictureType.Predicted : Kinds[code]
            .kinds[1]  = .kinds[0]
        }

        .kind = .kinds[0]
    }

    // Reads the header of a picture of the advanced profile, tables 18, 20, 22, 23 and 82 to 85, up to
    // the header of the first field.
    mtd readAdvanced(bits: *Mpeg2.BitReader, sequence: *const Sequence, tables: *const CodeTables) fail
        where ends .skipPlane.flags
        where ends .predictionPlane.flags
        where ends .overlapPlane.flags
        where ends .forwardPlane.flags
        where ends .fieldPlane.flags
        where ends .fourPlane.flags
        where ends .directPlane.flags
    {
        .readAdvancedKind(bits, sequence)
        if sequence.countsFrames and not .isSkipped
        {
            bits.bitPos += 8
        }

        let isInterlaced = sequence.interlaced and not sequence.segmented
        var windows      = isInterlaced ? 2_u64 : 1_u64
        .topFirst = true
        if sequence.pulldown
        {
            if isInterlaced
            {
                .topFirst = bits.flag()
                windows   += bits.read(1)
            }
            else
            {
                windows += bits.read(2)
            }
        }

        if sequence.panScan and bits.flag()
        {
            bits.bitPos += windows * 64
        }

        if .isSkipped
        {
            return
        }

        .rounding = cast(s32, bits.read(1))
        if sequence.interlaced
        {
            bits.bitPos += 1
        }

        if .coding != .Field
        {
            if .coding == .Progressive
            {
                if sequence.hintsInterpolation
                {
                    bits.bitPos += 1
                }

                if .kind == .Bidirectional
                {
                    discard try .readFraction(bits, canBeIntra: false)
                }
            }

            try .readPicture(bits, sequence, tables)
            return
        }

        .refDistance = 0
        if .isReference()
        {
            if sequence.refDistance
            {
                .refDistance = cast(s32, bits.read(2))
                if .refDistance == 3
                {
                    while bits.flag()
                    {
                        .refDistance += 1
                    }
                }

                if .refDistance > 16
                {
                    fail InvalidFormatError{"VC-1 picture states a reference that is too far away"}
                }
            }
        }
        else
        {
            discard try .readFraction(bits, canBeIntra: false)
        }

        try .readField(bits, sequence, tables, isSecond: false)
    }

    // Reads the header of one field, tables 87 to 89.
    mtd readField(bits: *Mpeg2.BitReader, sequence: *const Sequence, tables: *const CodeTables, isSecond: bool) fail
        where ends .skipPlane.flags
        where ends .predictionPlane.flags
        where ends .overlapPlane.flags
        where ends .forwardPlane.flags
        where ends .fieldPlane.flags
        where ends .fourPlane.flags
        where ends .directPlane.flags
    {
        .isSecond = isSecond
        .isBottom = isSecond == .topFirst
        .kind     = .kinds[isSecond ? 1 : 0]
        try .readPicture(bits, sequence, tables)
    }

    // Reads the fields that every advanced picture ends its header with.
    private mtd readPicture(bits: *Mpeg2.BitReader, sequence: *const Sequence, tables: *const CodeTables) fail
    {
        try .readQuantizer(bits, sequence)
        if sequence.postProcessing
        {
            bits.bitPos += 2
        }

        if .kind == .Bidirectional and .coding == .Frame
        {
            discard try .readFraction(bits, canBeIntra: false)
        }

        .twoFields = .kind == .Bidirectional
        .farField  = false
        if .kind == .Predicted and .coding == .Field
        {
            .twoFields = bits.flag()
            .farField  = not .twoFields and bits.flag()
        }

        .range = 0
        .wideX = false
        .wideY = false
        if not .isIntra()
        {
            .range = sequence.extendedMotion ? readUnary(bits, 3) : 0
            if .coding != .Progressive and sequence.extendedDeltas
            {
                // Table 97.
                let wide = readUnary(bits, 3)
                .wideX = wide == 1 or wide == 3
                .wideY = wide >= 2
            }
        }

        try .readTools(bits, sequence, tables)
    }

    // Reads the motion, the transforms and the coding sets.
    private mtd readTools(bits: *Mpeg2.BitReader, sequence: *const Sequence, tables: *const CodeTables) fail
    {
        let width  = halvedCount(sequence.macroblockColumns(), .resolution & 1)
        let rows   = halvedCount(sequence.macroblockRows(), .resolution >> 1)
        let height = .coding == .Field ? (rows + 1) / 2 : rows
        .changes      = [{}, {}]
        .mode         = .One
        .overlapFlags = false
        .overlaps     = sequence.overlap and .quantizer >= LowQuantizer and .kind != .Bidirectional
        if .isIntra()
        {
            try .readIntraPlanes(bits, sequence, tables, width, height)
        }
        else if .coding == .Frame
        {
            .fourVectors = .kind == .Bidirectional or bits.flag()
            let isChanged = bits.flag()
            if isChanged and .kind == .Predicted
            {
                .changes[0] = readChange(bits)
                .changes[1] = .changes[0]
            }

            if .kind == .Bidirectional
            {
                try .directPlane.read(bits, ref tables.tile, width, height)
            }

            try .skipPlane.read(bits, ref tables.tile, width, height)
            .modeTable    = bits.read(2)
            .motionTable  = bits.read(2)
            .patternTable = bits.read(3)
            .twoTable     = bits.read(2)
            .fourTable    = .fourVectors ? bits.read(2) : 0
        }
        else if .coding == .Field
        {
            .readMode(bits, true)
            if .kind == .Bidirectional
            {
                try .forwardPlane.read(bits, ref tables.tile, width, height)
            }

            .modeTable    = bits.read(3)
            .motionTable  = bits.read(.twoFields ? 3 : 2)
            .patternTable = bits.read(3)
            .fourTable    = .mode == .Mixed ? bits.read(2) : 0
        }
        else
        {
            if .kind == .Bidirectional
            {
                .mode = bits.flag() ? .One : .Bilinear
                try .directPlane.read(bits, ref tables.tile, width, height)
            }
            else
            {
                .readMode(bits, false)
                if .mode == .Mixed
                {
                    try .fourPlane.read(bits, ref tables.tile, width, height)
                }
                else
                {
                    .fourPlane.clear(width * height)
                }
            }

            try .skipPlane.read(bits, ref tables.tile, width, height)
            .motionTable  = bits.read(2)
            .patternTable = bits.read(2)
        }

        .altEdges      = 0
        .altQuantizer  = .quantizer
        .eachQuantizer = false
        if not .isIntra()
        {
            try .readQuantizerChoice(bits, sequence)
            .transform      = Transform8x8
            .fixedTransform = true
            if sequence.variableTransform
            {
                .fixedTransform = bits.flag()
                if .fixedTransform
                {
                    .transform = cast(u8, bits.read(2))
                }
            }
        }

        .readCodingSets(bits)
        if .isIntra() and sequence.profile == .Advanced
        {
            try .readQuantizerChoice(bits, sequence)
        }

        if bits.overran()
        {
            fail InvalidFormatError{"VC-1 picture header is truncated"}
        }
    }

    private mtd readIntraPlanes(bits: *Mpeg2.BitReader, sequence: *const Sequence, tables: *const CodeTables, width, height: u64) fail
    {
        if sequence.profile != .Advanced
        {
            .predictionPlane.isRaw = true
            return
        }

        if .coding == .Frame
        {
            try .fieldPlane.read(bits, ref tables.tile, width, height)
        }

        try .predictionPlane.read(bits, ref tables.tile, width, height)
        if sequence.overlap and .quantizer < LowQuantizer
        {
            let choice = readUnary(bits, 2)
            .overlaps = choice == 1
            if choice == 2
            {
                .overlapFlags = true
                try .overlapPlane.read(bits, ref tables.tile, width, height)
            }
        }
    }

    // Tables 46 to 50, 107 and 108.
    private mtd readMode(bits: *Mpeg2.BitReader, isField: bool)
    {
        const LowRate  = [MotionMode.Bilinear, .One, .Half, .Mixed]
        const HighRate = [MotionMode.One, .Mixed, .Half, .Bilinear]
        const LastLow  = 12
        let modes = .quantizer > LastLow ? LowRate : HighRate
        let count = readZeros(bits, 3)
        if .kind != .Predicted
        {
            .mode = modes[count]
            return
        }

        if count < 3 or not bits.flag()
        {
            .mode = modes[count]
            return
        }

        .mode = modes[readZeros(bits, 3)]
        if not isField
        {
            .changes[0] = readChange(bits)
            .changes[1] = .changes[0]
            return
        }

        // Table 109.
        let isBoth = bits.flag()
        let first  = isBoth or not bits.flag() ? 0_u64 : 1_u64
        .changes[first] = readChange(bits)
        if isBoth
        {
            .changes[1] = readChange(bits)
        }
    }

    private func readChange(bits: *Mpeg2.BitReader)->IntensityChange
    {
        // Section 8.3.8.
        let scale = cast(s32, bits.read(6))
        let shift = cast(s32, bits.read(6))
        let low   = shift > 31 ? shift - 64 : shift
        return scale ? {true, scale + 32, low * 64} : {true, -64, 255 * 64 - low * 2 * 64}
    }

    // Reads BFRACTION, table 40. The result is false when it marks an intra picture.
    private mtd readFraction(bits: *Mpeg2.BitReader, canBeIntra: bool)->bool fail
    {
        const Numerators   = [1_s32, 1, 2, 1, 3, 1, 2, 3, 4, 1, 5, 1, 2, 3, 4, 5, 6, 1, 3, 5, 7]
        const Denominators = [2_s32, 3, 3, 4, 4, 5, 5, 5, 5, 6, 6, 7, 7, 7, 7, 7, 7, 8, 8, 8, 8]
        var code = bits.read(3)
        if code == 7
        {
            code += bits.read(4)
        }

        if code < Numerators.count
        {
            .numerator   = Numerators[code]
            .denominator = Denominators[code]
            return true
        }

        if not canBeIntra or code != 22
        {
            fail InvalidFormatError{"VC-1 picture has a reserved place between its references"}
        }

        return false
    }

    // Reads PQINDEX and what follows it, table 36.
    private mtd readQuantizer(bits: *Mpeg2.BitReader, sequence: *const Sequence) fail
    {
        const LowIndexes = 8_u32
        .quantIndex = bits.read(5)
        if not .quantIndex
        {
            fail InvalidFormatError{"VC-1 picture has a reserved quantizer"}
        }

        .halfStep  = .quantIndex <= LowIndexes ? cast(s32, bits.read(1)) : 0
        .quantizer = cast(s32, .quantIndex)
        switch sequence.quantizer
        {
        case .Implicit:
            .isUniform = .quantIndex <= LowIndexes
            if not .isUniform
            {
                .quantizer = .quantIndex < 29 ? .quantizer - 3 : .quantizer * 2 - 31
            }

        case .ByPicture:
            .isUniform = bits.flag()

        case .NonUniform:
            .isUniform = false

        case .Uniform:
            .isUniform = true
        }
    }

    // Reads VOPDQUANT, table 24.
    private mtd readQuantizerChoice(bits: *Mpeg2.BitReader, sequence: *const Sequence) fail
    {
        const AllEdges    = EdgeLeft | EdgeTop | EdgeRight | EdgeBottom
        const SingleEdges = [EdgeLeft, EdgeTop, EdgeRight, EdgeBottom]
        const DoubleEdges = [EdgeLeft | EdgeTop, EdgeTop | EdgeRight, EdgeRight | EdgeBottom, EdgeBottom | EdgeLeft]
        if not sequence.pictureQuantizers
        {
            return
        }

        if sequence.pictureQuantizers == 1
        {
            if not bits.flag()
            {
                return
            }

            // Table 43.
            switch bits.read(2)
            {
            case 0:
                .altEdges = AllEdges

            case 1:
                .altEdges = DoubleEdges[bits.read(2)]

            case 2:
                .altEdges = SingleEdges[bits.read(2)]

            default:
                .eachQuantizer = true
                .twoQuantizers = bits.flag()
                if not .twoQuantizers
                {
                    return
                }
            }
        }
        else
        {
            .altEdges = AllEdges
        }

        let difference = bits.read(3)
        .altQuantizer = difference == 7 ? cast(s32, bits.read(5)) : .quantizer + cast(s32, difference) + 1
        if not .altQuantizer or .altQuantizer > MaxQuantizer
        {
            fail InvalidFormatError{"VC-1 picture has an invalid second quantizer"}
        }
    }

    // Reads TRANSACFRM, TRANSACFRM2 and TRANSDCTAB, tables 71, 72 and 76 to 79.
    private mtd readCodingSets(bits: *Mpeg2.BitReader)
    {
        const LowIndexes = 8_u32
        let sets = [.quantIndex <= LowIndexes ? SetHighRate : SetLowMotion, SetHighMotion, SetMidRate]
        .chromaSet = sets[readUnary(bits, 2)] + InterSets
        .lumaSet   = .isIntra() ? sets[readUnary(bits, 2)] : .chromaSet - InterSets
        .dcTable   = bits.read(1)
    }
}

const MaxQuantizer = 31

// Pictures with a quantizer from this one on are smoothed when their sequence allows it.
private const LowQuantizer = 9

// Reads up to `limit` set bits, the last of which needs no clear bit after it.
func readUnary(bits: *Mpeg2.BitReader, limit: u32)->u32
{
    var count = 0_u32
    while count < limit and bits.flag()
    {
        count += 1
    }

    return count
}

// Reads up to `limit` clear bits, the last of which needs no set bit after it.
func readZeros(bits: *Mpeg2.BitReader, limit: u32)->u32
{
    var count = 0_u32
    while count < limit and not bits.flag()
    {
        count += 1
    }

    return count
}
