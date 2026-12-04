//! Format: VP9 uncompressed frame header parser.
//! Supported: Key picture headers, inter headers through references and coded/render sizes, and show-existing headers.
//! Not supported: VP9 picture decoding, intra-only inter headers, and compressed header syntax.
//! Role: This file parses the bounded uncompressed VP9 frame header prefix before picture reconstruction.
//
#global namespace Vp9
#global internal

using Core, Core.Errors

enum FrameKind
{
    Key
    Inter
    ShowExisting
}

struct FrameHeader
{
    width:        u32
    height:       u32
    profile:      u8
    bitDepth:     u8
    colorSpace:   u8
    fullRange:    bool
    subsamplingX: bool
    subsamplingY: bool
    showFrame:    bool
}

// Header syntax known without resolving reference state or decoding compressed data.
struct ParsedFrameHeader
{
    kind:               FrameKind
    profile:            u8
    showFrame:          bool
    errorResilient:     bool
    showExistingIndex:  u8
    refreshFrameFlags:  u8
    resetFrameContext:  u8
    lastReference:      u8
    lastSignBias:       bool
    goldenReference:    u8
    goldenSignBias:     bool
    altReference:       u8
    altSignBias:        bool
    sizeFromReference:  bool
    sizeReferenceIndex: u8
    width:              u32
    height:             u32
    renderSizeExplicit: bool
    renderWidth:        u32
    renderHeight:       u32
    hasColorConfig:     bool
    bitDepth:           u8
    colorSpace:         u8
    fullRange:          bool
    subsamplingX:       bool
    subsamplingY:       bool
}

struct BitReader
{
    bytes:    const [..] u8
    position: u64
}

impl BitReader
{
    mtd read(count: u32)->u32 fail
    {
        if count > .bytes.count * 8 - .position
        {
            fail InvalidFormatError{"truncated VP9 frame header"}
        }

        var result: u32
        for count
        {
            let byte = cast(u32, .bytes[.position / 8])
            result    = (result << 1) | ((byte >> (7 - (.position & 7))) & 1)
            .position += 1
        }

        return result
    }
}

func parseFrameHeader(bytes: const [..] u8)->ParsedFrameHeader fail
{
    var bits = BitReader{bytes: bytes}
    if try bits.read(2) != 2
    {
        fail InvalidFormatError{"invalid VP9 frame marker"}
    }

    let profileLow  = try bits.read(1)
    let profileHigh = try bits.read(1)
    let profile     = cast(u8, profileLow | (profileHigh << 1))
    if profile == 3 and try bits.read(1)
    {
        fail InvalidFormatError{"invalid VP9 profile marker"}
    }

    var header: ParsedFrameHeader
    header.profile = profile
    if try bits.read(1) != 0
    {
        header.kind              = .ShowExisting
        header.showFrame         = true
        header.showExistingIndex = cast(u8, try bits.read(3))
        return header
    }

    let isKey = try bits.read(1) == 0
    header.showFrame      = try bits.read(1) != 0
    header.errorResilient = try bits.read(1) != 0

    if isKey
    {
        header.kind = .Key
        header.refreshFrameFlags = 0xFF

        if try bits.read(24) != 0x498342
        {
            fail InvalidFormatError{"invalid VP9 key picture sync code"}
        }

        header.bitDepth = 8
        if profile >= 2
        {
            header.bitDepth = try bits.read(1) == 0 ? 10_u8 : 12_u8
        }

        header.colorSpace     = cast(u8, try bits.read(3))
        header.hasColorConfig = true

        if header.colorSpace == 7
        {
            if profile != 1 and profile != 3
            {
                fail InvalidFormatError{"VP9 RGB color is invalid for this profile"}
            }

            header.fullRange = true
            if try bits.read(1) != 0
            {
                fail InvalidFormatError{"invalid VP9 RGB color marker"}
            }
        }
        else
        {
            header.fullRange = try bits.read(1) != 0
            if profile == 1 or profile == 3
            {
                header.subsamplingX = try bits.read(1) != 0
                header.subsamplingY = try bits.read(1) != 0
                if try bits.read(1) != 0
                {
                    fail InvalidFormatError{"invalid VP9 color configuration marker"}
                }
            }
            else
            {
                header.subsamplingX = true
                header.subsamplingY = true
            }
        }

        header.width  = try bits.read(16) + 1
        header.height = try bits.read(16) + 1
        if try bits.read(1) != 0
        {
            header.renderSizeExplicit = true
            header.renderWidth        = try bits.read(16) + 1
            header.renderHeight       = try bits.read(16) + 1
        }
        else
        {
            header.renderWidth  = header.width
            header.renderHeight = header.height
        }

        return header
    }

    header.kind = .Inter
    if not header.showFrame and try bits.read(1) != 0
    {
        fail UnsupportedFormatError{"VP9 intra-only pictures are not supported"}
    }

    if not header.errorResilient
    {
        header.resetFrameContext = cast(u8, try bits.read(2))
    }

    header.refreshFrameFlags = cast(u8, try bits.read(8))
    header.lastReference     = cast(u8, try bits.read(3))
    header.lastSignBias      = try bits.read(1) != 0
    header.goldenReference   = cast(u8, try bits.read(3))
    header.goldenSignBias    = try bits.read(1) != 0
    header.altReference      = cast(u8, try bits.read(3))
    header.altSignBias       = try bits.read(1) != 0

    let useLastSize   = try bits.read(1) != 0
    let useGoldenSize = try bits.read(1) != 0
    let useAltSize    = try bits.read(1) != 0
    if useLastSize or useGoldenSize or useAltSize
    {
        header.sizeFromReference  = true
        header.sizeReferenceIndex = useLastSize ? header.lastReference :
                                    (useGoldenSize ? header.goldenReference : header.altReference)
    }
    else
    {
        header.width  = try bits.read(16) + 1
        header.height = try bits.read(16) + 1
    }

    if try bits.read(1) != 0
    {
        header.renderSizeExplicit = true
        header.renderWidth        = try bits.read(16) + 1
        header.renderHeight       = try bits.read(16) + 1
    }
    else if not header.sizeFromReference
    {
        header.renderWidth  = header.width
        header.renderHeight = header.height
    }

    return header
}

func parseKeyFrameHeader(bytes: const [..] u8)->FrameHeader fail
{
    let parsed = try parseFrameHeader(bytes)
    if parsed.kind != .Key
    {
        fail UnsupportedFormatError{"VP9 frame is not a key picture"}
    }

    return FrameHeader{parsed.width, parsed.height, parsed.profile, parsed.bitDepth,
                       parsed.colorSpace, parsed.fullRange, parsed.subsamplingX,
                       parsed.subsamplingY, parsed.showFrame}
}
