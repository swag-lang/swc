#global #[Swag.StrictSafety]
//! Format: VC-1 (SMPTE ST 421) decoder component.
//! Supported: The initialization metadata of the simple and main profiles, and the sequence and entry-point headers of the advanced one.
//! Not supported: Other chroma formats than 4:2:0, which the standard does not define.
//! Role: This file owns what holds for a run of pictures: their size, their timing, and the tools they use.
//
#global namespace Vc1
#global internal

using Core, Core.Errors, Pixel

using Mpeg2

// Suffixes of the start codes, table 256.
const CodeEndOfSequence = 0x0A_u8
const CodeSlice         = 0x0B_u8
const CodeField         = 0x0C_u8
const CodeFrame         = 0x0D_u8
const CodeEntryPoint    = 0x0E_u8
const CodeSequence      = 0x0F_u8

// Bytes of the user after a field, a frame, an entry point and a sequence header.
const CodeFieldUser      = 0x1C_u8
const CodeFrameUser      = 0x1D_u8
const CodeEntryPointUser = 0x1E_u8
const CodeSequenceUser   = 0x1F_u8

// Bytes of the structure that carries the metadata of the simple and main profiles, annex J.
const MetadataSize = 4_u64

enum Profile: u8
{
    Simple
    Main
    Advanced
}

// How a sequence chooses the reconstruction of its coefficients, table 259.
enum QuantizerChoice: u8
{
    Implicit
    ByPicture
    NonUniform
    Uniform
}

private const QuantizerChoices = [QuantizerChoice.Implicit, .ByPicture, .NonUniform, .Uniform]

// What the headers above the pictures state.
struct Sequence
{
    profile:       Profile
    width:         u32     // Coded size.
    height:        u32
    maxWidth:      u32
    maxHeight:     u32
    displayWidth:  u32     // Size to show it at, or zero.
    displayHeight: u32
    aspectWidth:   u32
    aspectHeight:  u32
    rate:          FrameRate
    primaryCode:   u8     // Codes of ISO/IEC 23091-2, or zero.
    transferCode:  u8
    matrixCode:    u8

    // Tools.
    loopFilter:         bool
    resizes:            bool     // Pictures can be coded at a smaller size.
    fastChroma:         bool     // Chroma vectors are rounded to half samples.
    extendedMotion:     bool
    extendedDeltas:     bool
    pictureQuantizers:  u32     // DQUANT.
    variableTransform:  bool
    overlap:            bool
    syncMarkers:        bool
    rangeReduction:     bool
    bidirectional:      bool
    quantizer:          QuantizerChoice
    hintsInterpolation: bool

    // Fields of the advanced picture headers.
    postProcessing: bool
    pulldown:       bool
    interlaced:     bool
    countsFrames:   bool
    segmented:      bool     // The fields of a frame were captured at the same time.
    panScan:        bool
    refDistance:    bool
    hrdBuckets:     u32
    hasHrd:         bool
    lumaRange:      u32     // Multiplier of the samples in eighths after decoding, or zero.
    chromaRange:    u32
    isClosed:       bool     // No picture after the entry point refers to one before it.
    isBroken:       bool
    hasEntry:       bool
}

impl Sequence
{
    mtd const macroblockColumns()->u64 => (.width + 15) / 16
    mtd const macroblockRows()->u64    => (.height + 15) / 16

    mtd const color()->FrameColor =>
    {range: .Limited,
     primaries: colorCode(.primaryCode),
     transfer: colorCode(.transferCode),
     matrix: colorCode(.matrixCode)}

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

    // Reads the metadata of a simple or main profile stream, table 263, which its container holds.
    mtd readMetadata(bytes: [..] const u8, width, height: s32) fail
    {
        if bytes.count < MetadataSize
        {
            fail InvalidFormatError{"WMV9 track has no decoder configuration"}
        }

        deref me = {}
        let bits = Math.make32(bytes[0], bytes[1], bytes[2], bytes[3])
        func flag(bits, position: u32)->bool => (bits >> position) & 1 != 0
        switch bits >> 28
        {
        case 0:  .profile = .Simple
        case 4:  .profile = .Main
        default: fail UnsupportedFormatError{"WMV9 track has a reserved profile"}
        }

        .loopFilter         = flag(bits, 19)
        .resizes            = flag(bits, 17)
        .fastChroma         = flag(bits, 15)
        .extendedMotion     = flag(bits, 14)
        .pictureQuantizers  = (bits >> 12) & 3
        .variableTransform  = flag(bits, 11)
        .overlap            = flag(bits, 9)
        .syncMarkers        = flag(bits, 8)
        .rangeReduction     = flag(bits, 7)
        .bidirectional      = (bits >> 4) & 7 != 0
        .quantizer          = QuantizerChoices[(bits >> 2) & 3]
        .hintsInterpolation = flag(bits, 1)
        .hasEntry           = true
        if .pictureQuantizers == 3
        {
            fail InvalidFormatError{"WMV9 track has a reserved quantizer mode"}
        }

        // The bit after the resolution one was clear in files written before the standard, whose
        // pictures follow another syntax.
        if not flag(bits, 16)
        {
            fail UnsupportedFormatError{"WMV9 track was written by a beta encoder"}
        }

        try checkSize(width, height)
        .width     = cast(u32, width)
        .height    = cast(u32, height)
        .maxWidth  = .width
        .maxHeight = .height
    }

    // Reads a sequence header of the advanced profile, table 3, after its start code.
    mtd readHeader(bits: *Mpeg2.BitReader) fail
    {
        const ProfileAdvanced = 3_u32
        const Chroma420       = 1_u32
        const AspectWidths    = [1_u32, 1, 12, 10, 16, 40, 24, 20, 32, 80, 18, 15, 64, 160, 1]
        const AspectHeights   = [1_u32, 1, 11, 11, 11, 33, 11, 11, 11, 33, 11, 11, 33, 99, 1]
        const RateNumerators  = [0_u32, 24, 25, 30, 50, 60, 48, 72]
        deref me = {}
        .profile = .Advanced
        if bits.read(2) != ProfileAdvanced
        {
            fail UnsupportedFormatError{"VC-1 sequence has a reserved profile"}
        }

        bits.bitPos += 3
        if bits.read(2) != Chroma420
        {
            fail UnsupportedFormatError{"VC-1 sequence has a reserved chroma format"}
        }

        // Three and five bits estimate the rates for the filters of a player.
        bits.bitPos         += 8
        .postProcessing     = bits.flag()
        .maxWidth           = bits.read(12) * 2 + 2
        .maxHeight          = bits.read(12) * 2 + 2
        .pulldown           = bits.flag()
        .interlaced         = bits.flag()
        .countsFrames       = bits.flag()
        .hintsInterpolation = bits.flag()
        bits.bitPos         += 1
        .segmented          = bits.flag()
        .bidirectional      = true
        .width              = .maxWidth
        .height             = .maxHeight

        // Display extension.
        if bits.flag()
        {
            .displayWidth  = bits.read(14) + 1
            .displayHeight = bits.read(14) + 1
            if bits.flag()
            {
                let ratio = bits.read(4)
                if ratio < AspectWidths.count
                {
                    .aspectWidth  = AspectWidths[ratio]
                    .aspectHeight = AspectHeights[ratio]
                }
                else
                {
                    .aspectWidth  = bits.read(8) + 1
                    .aspectHeight = bits.read(8) + 1
                }
            }

            if bits.flag()
            {
                if bits.flag()
                {
                    .rate = FrameRate{bits.read(16) + 1, 32}
                }
                else
                {
                    let numerator   = bits.read(8)
                    let denominator = bits.read(4)
                    if numerator and
                       numerator < RateNumerators.count and
                       (denominator == 1 or denominator == 2)
                    {
                        .rate = FrameRate{RateNumerators[numerator] * 1000, 999 + denominator}
                    }
                }
            }

            if bits.flag()
            {
                .primaryCode  = cast(u8, bits.read(8))
                .transferCode = cast(u8, bits.read(8))
                .matrixCode   = cast(u8, bits.read(8))
            }
        }

        .hasHrd = bits.flag()
        if .hasHrd
        {
            .hrdBuckets = bits.read(5)
            bits.bitPos += 8 + cast(u64, .hrdBuckets) * 32
        }

        if bits.overran()
        {
            fail InvalidFormatError{"VC-1 sequence header is truncated"}
        }

        try checkSize(cast(s32, .maxWidth), cast(s32, .maxHeight))
    }

    // Reads an entry-point header, table 14, after its start code.
    mtd readEntryPoint(bits: *Mpeg2.BitReader) fail
    {
        .isBroken          = bits.flag()
        .isClosed          = bits.flag()
        .panScan           = bits.flag()
        .refDistance       = bits.flag()
        .loopFilter        = bits.flag()
        .fastChroma        = bits.flag()
        .extendedMotion    = bits.flag()
        .pictureQuantizers = bits.read(2)
        .variableTransform = bits.flag()
        .overlap           = bits.flag()
        .quantizer         = QuantizerChoices[bits.read(2)]
        if .hasHrd
        {
            bits.bitPos += cast(u64, .hrdBuckets) * 8
        }

        .width  = .maxWidth
        .height = .maxHeight
        if bits.flag()
        {
            .width  = bits.read(12) * 2 + 2
            .height = bits.read(12) * 2 + 2
        }

        .extendedDeltas = .extendedMotion and bits.flag()
        .lumaRange      = bits.flag() ? bits.read(3) + 9 : 0
        .chromaRange    = bits.flag() ? bits.read(3) + 9 : 0
        if bits.overran()
        {
            fail InvalidFormatError{"VC-1 entry point is truncated"}
        }

        if .pictureQuantizers == 3 or .width > .maxWidth or .height > .maxHeight
        {
            fail InvalidFormatError{"VC-1 entry point has invalid parameters"}
        }

        .hasEntry = true
    }
}

private func checkSize(width, height: s32) fail
{
    const MaxSize = 8192
    if width <= 0 or height <= 0
    {
        fail InvalidFormatError{"VC-1 sequence has no picture size"}
    }

    if width > MaxSize or height > MaxSize
    {
        fail UnsupportedFormatError{"VC-1 pictures exceed 8192 samples"}
    }

    try DecodeOptions{}.checkImage(width, height, .RGB8)
}
