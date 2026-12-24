//! Tag-based JPEG XR file parsing, as specified by ITU-T T.832 Annex A.
#global namespace Jxr

using Swag, Core, Core.Errors

internal const PixelGuidPrefix:       [15]u8 = [0x24, 0xC3, 0xDD, 0x6F, 0x03, 0x4E, 0xFE, 0x4B, 0xB1, 0x85, 0x3D, 0x77, 0x76, 0x8D, 0xC9]
internal const RgbaGuid:              [16]u8 = [0x2D, 0xAD, 0xC7, 0xF5, 0x8D, 0x6A, 0xDD, 0x43, 0xA7, 0xA8, 0xA2, 0x99, 0x35, 0x26, 0x1A, 0xE9]
internal const RgbFloatGuid:          [16]u8 = [0x8F, 0xD7, 0xFE, 0xE3, 0xDB, 0xE8, 0xCF, 0x4A, 0x84, 0xC1, 0xE9, 0x7F, 0x61, 0x36, 0xB3, 0x27]
internal const PremultipliedRgbaGuid: [16]u8 = [0x50, 0xA6, 0xC4, 0x3C, 0x27, 0xA5, 0x37, 0x4D, 0xA9, 0x16, 0x31, 0x42, 0xC7, 0xEB, 0xED, 0xBA]

internal enum ComponentDepth: u8
{
    Bilevel
    Byte
    Word
    SignedWord
    Half
    SignedDword = 6
    Float
    Packed555
    Packed101010
    Packed565
    BilevelInverted = 15
    Rgbe
}

internal enum ContainerColor
{
    Natural
    Independent
    Ink
}

internal struct Container
{
    data:            [..] const u8 = []
    alpha:           [..] const u8 = []
    icc:             [..] const u8 = []
    xmp:             [..] const u8 = []
    width:           u32           = 0
    height:          u32           = 0
    orientation:     u8
    depth:           ComponentDepth
    channels:        u8            = 0
    color:           ContainerColor
    encodedChannels: u8
    hasAlpha:        bool
    premultiplied:   bool
}

#[Swag.Inline]
private func little16(data: [*] const u8)->u32 => cast(u32, data[0]) | (cast(u32, data[1]) << 8)

#[Swag.Inline]
private func little32(data: [*] const u8)->u32 => little16(data) | (little16(data + 2) << 16)

private func imageData(bytes: [..] const u8, offset, length: u64)->[..] const u8 fail
{
    if offset > bytes.count or length > bytes.count - offset
    {
        fail InvalidFormatError{"JPEG XR file record exceeds its input"}
    }

    return bytes[offset until offset + length]
}

private func tagValue(entry: [*] const u8)->u32 fail
{
    if little32(entry + 4) != 1
    {
        fail InvalidFormatError{"JPEG XR scalar tag has an invalid element count"}
    }

    switch little16(entry + 2)
    {
    case 1: return entry[8]
    case 3: return little16(entry + 8)
    case 4: return little32(entry + 8)
    }

    fail InvalidFormatError{"JPEG XR scalar tag has an invalid element type"}
}

private func identifyPixelFormat(result: *Container, guid: [..] const u8) fail
{
    const Rgb32: [16]u8 = [0x95, 0x6B, 0x8C, 0xD9, 0xFE, 0x3E, 0xD6, 0x47, 0xBB, 0x25, 0xEB, 0x17, 0x48, 0xAB, 0x0C, 0xF1]
    if Memory.compare(guid.buffer, PixelGuidPrefix.buffer, PixelGuidPrefix.count) != 0
    {
        let premultiplied = Memory.compare(guid.buffer, PremultipliedRgbaGuid.buffer, PremultipliedRgbaGuid.count) == 0
        if premultiplied or Memory.compare(guid.buffer, RgbaGuid.buffer, RgbaGuid.count) == 0
        {
            result.depth         = .Byte
            result.channels      = 3
            result.hasAlpha      = true
            result.premultiplied = premultiplied
            return
        }

        if Memory.compare(guid.buffer, Rgb32.buffer, Rgb32.count) == 0
        {
            result.depth    = .Byte
            result.channels = 3
            return
        }

        if Memory.compare(guid.buffer, RgbFloatGuid.buffer, RgbFloatGuid.count) == 0
        {
            result.depth    = .Float
            result.channels = 3
            return
        }

        fail UnsupportedFormatError{"unsupported JPEG XR pixel format"}
    }

    switch guid[15]
    {
    case 0x05:
        result.channels = 1
        result.depth    = .Bilevel

    case 0x08:
        result.channels = 1
        result.depth    = .Byte

    case 0x09, 0x0A, 0x14:
        result.channels = 3
        result.depth    = guid[15] == 0x09 ? .Packed555 : guid[15] == 0x0A ? .Packed565 : .Packed101010

    case 0x12, 0x13, 0x1D, 0x40:
        result.channels = guid[15] == 0x13 ? 1 : 3
        result.depth    = .SignedWord
        result.hasAlpha = guid[15] == 0x1D

    case 0x18, 0x1E, 0x3F, 0x41:
        result.channels = guid[15] == 0x3F ? 1 : 3
        result.depth    = .SignedDword
        result.hasAlpha = guid[15] == 0x1E

    case 0x0B:
        result.channels = 1
        result.depth    = .Word

    case 0x0C, 0x0D, 0x0E:
        result.channels = 3
        result.depth    = .Byte

    case 0x0F, 0x10:
        result.channels      = 3
        result.depth         = .Byte
        result.hasAlpha      = true
        result.premultiplied = guid[15] == 0x10

    case 0x15:
        result.channels = 3
        result.depth    = .Word

    case 0x16, 0x17:
        result.channels      = 3
        result.depth         = .Word
        result.hasAlpha      = true
        result.premultiplied = guid[15] == 0x17

    case 0x11:
        result.channels = 1
        result.depth    = .Float

    case 0x19, 0x1A, 0x1B:
        result.channels      = 3
        result.depth         = .Float
        result.hasAlpha      = guid[15] != 0x1B
        result.premultiplied = guid[15] == 0x1A

    case 0x3A, 0x3B, 0x42:
        result.channels = 3
        result.depth    = .Half
        result.hasAlpha = guid[15] == 0x3A

    case 0x3D:
        result.channels = 3
        result.depth    = .Rgbe

    case 0x3E:
        result.channels = 1
        result.depth    = .Half

    case 0x20 until 0x2C, 0x2E until 0x3A:
        let format = guid[15]
        let alpha  = format >= 0x2E
        let family = alpha ? format - 0x2E : format - 0x20
        result.channels        = 3
        result.encodedChannels = family % 6 + 3
        result.color           = .Independent
        result.depth           = family < 6 ? .Byte : .Word
        result.hasAlpha        = alpha

    case 0x1C, 0x1F, 0x2C, 0x2D, 0x54, 0x55, 0x56, 0x43:
        result.channels = 3
        result.color    = .Ink
        result.depth    = guid[15] == 0x1C or guid[15] == 0x2C or guid[15] == 0x54 or guid[15] == 0x56 ? .Byte : .Word
        result.hasAlpha = guid[15] == 0x2C or guid[15] == 0x2D or guid[15] == 0x56 or guid[15] == 0x43

    default:
        fail UnsupportedFormatError{"unsupported JPEG XR pixel format"}
    }
}

internal func readContainer(bytes: [..] const u8)->Container fail
{
    if bytes.count < 8 or bytes[0] != 'I' or bytes[1] != 'I' or bytes[2] != 0xBC
    {
        fail InvalidFormatError{"invalid JPEG XR container signature"}
    }

    if bytes[3] > 1
    {
        fail UnsupportedFormatError{"unsupported JPEG XR container version"}
    }

    let ifd = cast(u64, little32(bytes.buffer + 4))
    if ifd < 8 or (ifd & 1) or ifd > bytes.count - 2
    {
        fail InvalidFormatError{"invalid JPEG XR image directory offset"}
    }

    let entries = cast(u64, little16(bytes.buffer + ifd))
    let records = try imageData(bytes, ifd + 2, entries * 12 + 4)
    var result: Container
    Swag.init(ref result)
    var imageOffset, imageLength, alphaOffset, alphaLength: u64
    var hasImageLength, hasAlphaLength: bool
    for index in entries
    {
        let entry = records.buffer + index * 12
        switch little16(entry)
        {
        case 0xBC01:
            if little16(entry + 2) != 1 or little32(entry + 4) != 16 or result.channels
            {
                fail InvalidFormatError{"invalid JPEG XR pixel format record"}
            }

            let guid = try imageData(bytes, little32(entry + 8), 16)
            try identifyPixelFormat(ref result, guid)

        case 0xBC02:
            let orientation = try tagValue(entry)
            result.orientation = orientation <= 7 ? cast(u8, orientation) : 0

        case 0xBC80:
            result.width = try tagValue(entry)

        case 0xBC81:
            result.height = try tagValue(entry)

        case 0xBCC0:
            imageOffset = try tagValue(entry)

        case 0xBCC1:
            hasImageLength = true
            imageLength    = try tagValue(entry)

        case 0xBCC2:
            alphaOffset = try tagValue(entry)

        case 0xBCC3:
            hasAlphaLength = true
            alphaLength    = try tagValue(entry)

        case 0x02BC:
            if little16(entry + 2) == 1
            {
                let size = little32(entry + 4)
                result.xmp = size <= 4 ? Swag.makeSlice(entry + 8, size) : try imageData(bytes, little32(entry + 8), size)
            }

        case 0x8773:
            if little16(entry + 2) == 7
            {
                let size = little32(entry + 4)
                result.icc = size <= 4 ? Swag.makeSlice(entry + 8, size) : try imageData(bytes, little32(entry + 8), size)
            }
        }
    }

    if not result.channels or
       not result.width or
       not result.height or
       not imageOffset or
       not hasImageLength or
       imageOffset > bytes.count
    {
        fail InvalidFormatError{"incomplete JPEG XR image directory"}
    }

    result.data = try imageData(bytes, imageOffset, imageLength ? imageLength : bytes.count - imageOffset)
    if alphaOffset
    {
        if not result.hasAlpha or
           not hasAlphaLength or
           alphaOffset > bytes.count or
           alphaOffset < imageOffset + result.data.count
        {
            fail InvalidFormatError{"invalid JPEG XR separate alpha stream"}
        }

        // The Microsoft writer stores the final file position in this field.
        if alphaLength > bytes.count - alphaOffset and
           alphaLength <= bytes.count and
           alphaLength >= alphaOffset
        {
            alphaLength -= alphaOffset
        }

        result.alpha = try imageData(bytes, alphaOffset, alphaLength)
    }

    return result
}
