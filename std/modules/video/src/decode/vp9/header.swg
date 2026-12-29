//! Format: VP9 uncompressed frame header parser.
//! Supported: Intra picture headers, inter headers through references and coded/render sizes, and show-existing headers.
//! Role: This file parses the bounded uncompressed VP9 frame header prefix before picture reconstruction.
//
#global #[Swag.StrictSafety]
#global namespace Vp9
#global internal

using Core, Core.Errors

enum FrameKind
{
    Key
    Inter
    ShowExisting
    IntraOnly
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
    bytes:    [..] const u8
    position: u64
}

impl BitReader
{
    mtd read(count: u32)->u32 fail
    {
        Swag.assert(count <= 32)
        if count > .bytes.count * 8 - .position
        {
            fail InvalidFormatError{"truncated VP9 frame header"}
        }

        let start = .position
        let end   = start + count
        .position = end
        if not count
        {
            return 0
        }

        // An unaligned 32-bit field touches at most five bytes.
        let first = start / 8
        let last  = (end - 1) / 8
        var word  = cast(u64, .bytes[first])
        for byte in first + 1 until last + 1
        {
            word = (word << 8) | .bytes[byte]
        }

        let mask = (1_u64 << count) - 1
        return cast(u32, (word >> ((8 - (end & 7)) & 7)) & mask)
    }
}

func parseFrameHeader(bytes: [..] const u8)->ParsedFrameHeader fail
{
    var bits = BitReader{bytes: bytes}
    return try readFrameHeader(ref bits)
}

func readFrameHeader(bits: *BitReader)->ParsedFrameHeader fail
{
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

        try readColorConfig(bits, ref header)
        try readFrameSize(bits, ref header)
        try readRenderSize(bits, ref header)
        return header
    }

    let intraOnly = not header.showFrame and try bits.read(1) != 0
    if not header.errorResilient
    {
        header.resetFrameContext = cast(u8, try bits.read(2))
    }

    if intraOnly
    {
        header.kind = .IntraOnly
        if try bits.read(24) != 0x498342
        {
            fail InvalidFormatError{"VP9 intra-only picture has an invalid sync code"}
        }

        if profile == 0
        {
            // Profile zero omits the color fields and implies limited-range BT.601 4:2:0.
            header.hasColorConfig = true
            header.bitDepth       = 8
            header.colorSpace     = 1
            header.subsamplingX   = true
            header.subsamplingY   = true
        }
        else
        {
            try readColorConfig(bits, ref header)
        }

        header.refreshFrameFlags = cast(u8, try bits.read(8))
        try readFrameSize(bits, ref header)
        try readRenderSize(bits, ref header)
        return header
    }

    header.kind              = .Inter
    header.refreshFrameFlags = cast(u8, try bits.read(8))
    header.lastReference     = cast(u8, try bits.read(3))
    header.lastSignBias      = try bits.read(1) != 0
    header.goldenReference   = cast(u8, try bits.read(3))
    header.goldenSignBias    = try bits.read(1) != 0
    header.altReference      = cast(u8, try bits.read(3))
    header.altSignBias       = try bits.read(1) != 0

    // The first set flag ends the size selection and is followed by render size syntax.
    for reference in [header.lastReference, header.goldenReference, header.altReference]
    {
        if try bits.read(1)
        {
            header.sizeFromReference  = true
            header.sizeReferenceIndex = reference
            break
        }
    }

    if not header.sizeFromReference
    {
        try readFrameSize(bits, ref header)
    }

    try readRenderSize(bits, ref header)
    return header
}

#[Swag.Inline]
private func readColorConfig(bits: *BitReader, header: *ParsedFrameHeader) fail
{
    header.bitDepth = 8
    if header.profile >= 2
    {
        header.bitDepth = try bits.read(1) == 0 ? 10_u8 : 12_u8
    }

    header.colorSpace     = cast(u8, try bits.read(3))
    header.hasColorConfig = true

    if header.colorSpace == 7
    {
        if header.profile != 1 and header.profile != 3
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
        if header.profile == 1 or header.profile == 3
        {
            header.subsamplingX = try bits.read(1) != 0
            header.subsamplingY = try bits.read(1) != 0
            if header.subsamplingX and header.subsamplingY
            {
                fail InvalidFormatError{"VP9 profile excludes 4:2:0 samples"}
            }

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
}

#[Swag.Inline]
private func readFrameSize(bits: *BitReader, header: *ParsedFrameHeader) fail
{
    header.width  = try bits.read(16) + 1
    header.height = try bits.read(16) + 1
}

#[Swag.Inline]
private func readRenderSize(bits: *BitReader, header: *ParsedFrameHeader) fail
{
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
}

func parseKeyFrameHeader(bytes: [..] const u8)->FrameHeader fail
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
