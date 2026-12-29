//! Format: MPEG-1 and MPEG-2 video (ISO/IEC 11172-2 and 13818-2) decoder component.
//! Supported: Sequence, picture and quantiser matrix headers of MPEG-1, and of the Simple, Main, High and 4:2:2 profiles of MPEG-2.
//! Not supported: 4:4:4 sampling, D pictures, and the scalable extensions.
//! Role: This file owns the headers above the slice layer and the geometry and timing they state.
//
#global #[Swag.StrictSafety]
#global namespace Mpeg2
#global internal

using Core, Core.Errors, Pixel

// Picture coding types, Table 6-12.
const PictureIntra         = 1_u32
const PicturePredicted     = 2_u32
const PictureBidirectional = 3_u32

// Picture structures, Table 6-14. A frame is both fields.
const StructureTop    = 1_u32
const StructureBottom = 2_u32
const StructureFrame  = 3_u32

// Extension identifiers, Table 6-2.
const ExtensionSequence      = 1_u32
const ExtensionDisplay       = 2_u32
const ExtensionQuantMatrix   = 3_u32
const ExtensionScalable      = 5_u32
const ExtensionPictureCoding = 8_u32

// Chroma formats, Table 6-5.
const Chroma420 = 1_u32
const Chroma422 = 2_u32

// The picture dimensions this decoder allocates for. The High level stops at 1920 by 1152; the
// bound leaves room for the larger pictures other encoders write.
private const MaxDimension = 8192_u32

func codecName(isMpeg1: bool)->string => isMpeg1 ? "MPEG-1 Video" : "MPEG-2 Video"

// A weighting matrix, indexed by where a block in pairs keeps each coefficient.
alias WeightMatrix = [64] u16

// What the sequence header and its extensions state.
struct Sequence
{
    width:         u32     // Visible luma samples.
    height:        u32
    mbWidth:       u32     // Macroblocks across a coded frame.
    mbHeight:      u32
    isMpeg1:       bool = true
    isProgressive: bool = true
    chromaFormat:  u32  = Chroma420
    lowDelay:      bool
    aspectCode:    u32
    rateCode:      u32
    rateNumerator: u32  = 1     // The extension multiplies the coded rate by this ratio.
    rateDivisor:   u32  = 1
    displayWidth:  u32     // What the display extension states, zero when it is absent.
    displayHeight: u32
    primaryCode:   u32  = 2     // Codes of H.273, two for unspecified.
    transferCode:  u32  = 2
    matrixCode:    u32
}

// The four weighting matrices in force. They hold until a header replaces them.
struct Weights
{
    intra:       WeightMatrix
    inter:       WeightMatrix
    intraChroma: WeightMatrix
    interChroma: WeightMatrix
}

// What the picture header and its coding extension state.
struct PictureHeader
{
    kind:               u32
    temporalReference:  u32
    codes:              [2, 2] u32     // `f_code`, by direction then axis.
    fullPel:            [2] bool       // MPEG-1 vectors in whole samples, by direction.
    dcPrecision:        u32            // Bits past eight.
    structure:          u32  = StructureFrame
    topFieldFirst:      bool
    framePredFrameDct:  bool = true
    concealmentVectors: bool
    nonLinearScale:     bool
    intraVlcFormat:     bool
    alternateScan:      bool
    repeatFirstField:   bool
    progressiveFrame:   bool = true
    hasCodingExtension: bool
}

impl PictureHeader
{
    // How long the frame is shown, in halves of a frame period, clause 6.3.10.
    mtd const displayedFields(sequence: *const Sequence)->u32
    {
        if not .repeatFirstField
        {
            return 2
        }

        if sequence.isProgressive
        {
            return .topFieldFirst ? 6 : 4
        }

        return .progressiveFrame ? 3 : 2
    }
}

impl Sequence
{
    // Reads a sequence header, clause 6.2.2.1, up to the matrices, which `Weights` reads next.
    mtd readHeader(reader: *BitReader) fail
    {
        deref me      = {}
        .width        = reader.read(12)
        .height       = reader.read(12)
        .aspectCode   = reader.read(4)
        .rateCode     = reader.read(4)
        reader.bitPos += 18

        // The marker bit keeps the bit rate from imitating a start code.
        if not reader.flag()
        {
            fail InvalidFormatError{"MPEG-2 sequence header has no marker bit"}
        }

        reader.bitPos += 11
        if reader.overran()
        {
            fail InvalidFormatError{"MPEG-2 sequence header is truncated"}
        }

        try .settle()
    }

    // Reads the sequence extension, clause 6.2.2.3, which makes the stream MPEG-2.
    mtd readExtension(reader: *BitReader) fail
    {
        .isMpeg1       = false
        reader.bitPos  += 8
        .isProgressive = reader.flag()
        .chromaFormat  = reader.read(2)
        .width         |= reader.read(2) << 12
        .height        |= reader.read(2) << 12
        reader.bitPos  += 21
        .lowDelay      = reader.flag()
        .rateNumerator = reader.read(2) + 1
        .rateDivisor   = reader.read(5) + 1
        if reader.overran()
        {
            fail InvalidFormatError{"MPEG-2 sequence extension is truncated"}
        }

        if .chromaFormat != Chroma420 and .chromaFormat != Chroma422
        {
            fail UnsupportedFormatError{"MPEG-2 decoder supports 4:2:0 and 4:2:2 sampling only"}
        }

        try .settle()
    }

    // Reads the display extension, clause 6.2.2.4.
    mtd readDisplay(reader: *BitReader) fail
    {
        reader.bitPos += 3
        if reader.flag()
        {
            .primaryCode  = reader.read(8)
            .transferCode = reader.read(8)
            .matrixCode   = reader.read(8)
        }

        .displayWidth  = reader.read(14)
        reader.bitPos  += 1
        .displayHeight = reader.read(14)
        if reader.overran()
        {
            fail InvalidFormatError{"MPEG-2 sequence display extension is truncated"}
        }
    }

    // Derives the coded geometry and refuses what cannot be allocated, clause 6.3.3.
    private mtd settle() fail
    {
        if not .width or not .height
        {
            fail InvalidFormatError{"MPEG-2 sequence states an empty picture"}
        }

        if .width > MaxDimension or .height > MaxDimension
        {
            fail UnsupportedFormatError{"MPEG-2 picture dimensions exceed 8192 samples"}
        }

        // An interlaced sequence can code its fields apart, so each holds whole macroblocks.
        .mbWidth  = (.width + 15) / 16
        .mbHeight = .isProgressive ? (.height + 15) / 16 : (.height + 31) / 32 * 2
    }

    mtd const sameGeometry(other: *const Sequence)->bool => .width == other.width and
                                                            .height == other.height and
                                                            .mbHeight == other.mbHeight and
                                                            .chromaFormat == other.chromaFormat

    // The rate of whole frames, Table 6-4, or zero for a reserved code.
    mtd const frameRate()->FrameRate
    {
        if .rateCode >= FrameRates.count or not FrameRates[.rateCode].numerator
        {
            return {}
        }

        let rate = FrameRates[.rateCode]
        return catch FrameRate.create(rate.numerator * .rateNumerator, rate.denominator * .rateDivisor) orelse {}
    }

    // The shape of one sample. MPEG-1 states it outright; MPEG-2 states the shape of the display,
    // clause 6.3.3, which covers the display size when that lies within the coded picture. A container can state
    // the part of the picture that is shown, `shownWidth` by `shownHeight`.
    mtd const sampleAspect(shownWidth = 0_u32, shownHeight = 0_u32)->struct { width, height: u32 }
    {
        if .isMpeg1
        {
            if .aspectCode and .aspectCode < PelAspectRatios.count
            {
                return {10_000, PelAspectRatios[.aspectCode]}
            }

            return {1, 1}
        }

        var shown: struct { width, height: u32 }
        switch .aspectCode
        {
        case 2:  shown = {4, 3}
        case 3:  shown = {16, 9}
        case 4:  shown = {221, 100}
        default: return {1, 1}
        }

        let isInside = .displayWidth and .displayHeight and .displayWidth <= .width and .displayHeight <= .height
        let across   = shownWidth ? shownWidth : isInside ? .displayWidth : .width
        let down     = shownHeight ? shownHeight : isInside ? .displayHeight : .height
        return {shown.width * down, shown.height * across}
    }

    // The matrix that turns the planes into RGB, Table 6-9. A stream that states none follows
    // the practice of its size: BT.709 for high definition, BT.601 below.
    mtd const yuvMatrix()->YuvMatrix
    {
        switch .matrixCode
        {
        case 1:       return .Bt709
        case 4, 5, 6: return .Bt601
        case 9:       return .Bt2020
        default:      return .height >= 720 ? .Bt709 : .Bt601
        }
    }
}

impl Weights
{
    // Installs the matrices a sequence that states none uses, clause 6.3.11.
    mtd useDefaults()
    {
        for index in 64_u64
        {
            let at = Mpeg4.pairedPosition(index & 7, index >> 3)
            .intra[at] = DefaultIntraMatrix[index]
            .inter[at] = DefaultInterWeight
        }

        .intraChroma = .intra
        .interChroma = .inter
    }

    // Reads the matrices of a sequence header, which 4:2:0 and 4:2:2 chroma share.
    mtd readSequence(reader: *BitReader) fail
    {
        .useDefaults()
        if reader.flag()
        {
            try .readMatrix(reader, ref .intra)
            .intraChroma = .intra
        }

        if reader.flag()
        {
            try .readMatrix(reader, ref .inter)
            .interChroma = .inter
        }
    }

    // Reads the quant matrix extension, clause 6.2.3.2.
    mtd readExtension(reader: *BitReader) fail
    {
        try .readSequencePart(reader, ref .intra, ref .intraChroma)
        try .readSequencePart(reader, ref .inter, ref .interChroma)
        if reader.flag()
        {
            try .readMatrix(reader, ref .intraChroma)
        }

        if reader.flag()
        {
            try .readMatrix(reader, ref .interChroma)
        }
    }

    // Reads one luma matrix of the extension, which also replaces its chroma counterpart.
    private mtd readSequencePart(reader: *BitReader, luma, chroma: *WeightMatrix) fail
    {
        if reader.flag()
        {
            try .readMatrix(reader, luma)
            deref chroma = deref luma
        }
    }

    // Reads 64 weights, always in zigzag order whatever scan the coefficients use.
    private mtd readMatrix(reader: *BitReader, target: *WeightMatrix) fail
    {
        if reader.bitPos + 64 * 8 > reader.bitEnd
        {
            fail InvalidFormatError{"MPEG-2 weighting matrix is truncated"}
        }

        for index in 64_u64
        {
            let weight = reader.read(8)
            if not weight
            {
                fail InvalidFormatError{"MPEG-2 weighting matrix holds a zero"}
            }

            (deref target)[Mpeg4.ScanZigzagPaired[index]] = cast(u16, weight)
        }
    }
}

impl PictureHeader
{
    // Reads a picture header, clause 6.2.3. The motion ranges in it are those of MPEG-1; an
    // MPEG-2 stream states neutral ones here and its own in the coding extension.
    mtd readHeader(reader: *BitReader) fail
    {
        deref me           = {}
        .temporalReference = reader.read(10)
        .kind              = reader.read(3)
        reader.bitPos      += 16
        for direction in 2_u64
        {
            let isCoded = direction ? .kind == PictureBidirectional : .kind == PicturePredicted or .kind == PictureBidirectional
            if isCoded
            {
                .fullPel[direction]  = reader.flag()
                .codes[direction, 0] = reader.read(3)
                .codes[direction, 1] = .codes[direction, 0]
            }
        }

        if reader.overran()
        {
            fail InvalidFormatError{"MPEG-2 picture header is truncated"}
        }

        if .kind == 4
        {
            fail UnsupportedFormatError{"MPEG-1 D pictures are not supported"}
        }

        if .kind < PictureIntra or .kind > PictureBidirectional
        {
            fail InvalidFormatError{"MPEG-2 picture states an unknown coding type"}
        }
    }

    // Reads the picture coding extension, clause 6.2.3.1.
    mtd readExtension(reader: *BitReader) fail
    {
        for direction in 2_u64
        {
            .fullPel[direction] = false
            for axis in 2_u64
            {
                .codes[direction, axis] = reader.read(4)
            }
        }

        .dcPrecision        = reader.read(2)
        .structure          = reader.read(2)
        .topFieldFirst      = reader.flag()
        .framePredFrameDct  = reader.flag()
        .concealmentVectors = reader.flag()
        .nonLinearScale     = reader.flag()
        .intraVlcFormat     = reader.flag()
        .alternateScan      = reader.flag()
        .repeatFirstField   = reader.flag()
        reader.bitPos       += 1
        .progressiveFrame   = reader.flag()
        .hasCodingExtension = true
        if reader.overran()
        {
            fail InvalidFormatError{"MPEG-2 picture coding extension is truncated"}
        }

        if not .structure
        {
            fail InvalidFormatError{"MPEG-2 picture states a reserved structure"}
        }
    }

    // Whether the ranges of every vector the picture can carry are usable, Table 7-8.
    mtd const hasValidRanges()->bool
    {
        let directions = .kind == PictureBidirectional ? 2_u64 : (.kind == PicturePredicted or .concealmentVectors ? 1_u64 : 0_u64)
        for direction in directions
        {
            for axis in 2_u64
            {
                if .codes[direction, axis] < 1 or .codes[direction, axis] > 9
                {
                    return false
                }
            }
        }

        return true
    }
}

// The headers at the front of an access unit: everything before its picture.
//
// A track that states no configuration of its own carries its sequence headers there.
func setupHeaders(unit: [..] const u8)->[..] const u8
{
    var at = nextStartCode(unit, 0)
    while at < unit.count and unit[at + 3] != CodePicture
    {
        at = nextStartCode(unit, at + StartCodeSize)
    }

    return unit[until at]
}
