//! Format: VP9 key picture header parser.
//! Supported: Key picture headers, profile, bit depth, color configuration, and coded size.
//! Not supported: VP9 picture decoding, inter picture headers, and show-existing-frame headers.
//! Role: This file parses the uncompressed VP9 frame header before picture reconstruction.
//
#global namespace Vp9
#global internal

using Core, Core.Errors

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
            result = (result << 1) | ((byte >> (7 - (.position & 7))) & 1)
            .position += 1
        }

        return result
    }
}

func parseKeyFrameHeader(bytes: const [..] u8)->FrameHeader fail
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

    if try bits.read(1)
    {
        fail UnsupportedFormatError{"VP9 show-existing-frame headers are not supported"}
    }

    if try bits.read(1) != 0
    {
        fail UnsupportedFormatError{"VP9 inter pictures are not supported"}
    }

    let showFrame = try bits.read(1) != 0
    if not showFrame
    {
        discard try bits.read(1)
    }

    discard try bits.read(1)

    if try bits.read(24) != 0x498342
    {
        fail InvalidFormatError{"invalid VP9 key picture sync code"}
    }

    var bitDepth = 8_u8
    if profile >= 2
    {
        bitDepth = try bits.read(1) == 0 ? 10_u8 : 12_u8
    }
    let colorSpace = cast(u8, try bits.read(3))

    var fullRange    = true
    var subsamplingX = false
    var subsamplingY = false
    if colorSpace == 7
    {
        if profile != 1 and profile != 3
        {
            fail InvalidFormatError{"VP9 RGB color is invalid for this profile"}
        }

        if try bits.read(1) != 0
        {
            fail InvalidFormatError{"invalid VP9 RGB color marker"}
        }
    }
    else
    {
        fullRange = try bits.read(1) != 0
        if profile == 1 or profile == 3
        {
            subsamplingX = try bits.read(1) != 0
            subsamplingY = try bits.read(1) != 0
            if try bits.read(1) != 0
            {
                fail InvalidFormatError{"invalid VP9 color configuration marker"}
            }
        }
        else
        {
            subsamplingX = true
            subsamplingY = true
        }
    }

    let width  = try bits.read(16) + 1
    let height = try bits.read(16) + 1
    if try bits.read(1)
    {
        discard try bits.read(16)
        discard try bits.read(16)
    }

    return FrameHeader{width, height, profile, bitDepth, colorSpace, fullRange,
                       subsamplingX, subsamplingY, showFrame}
}
