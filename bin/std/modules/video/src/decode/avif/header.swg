#global namespace Avif
#global internal

using Core, Core.Errors

const DecodeMaxDimension = 1024_u32

struct SequenceInfo
{
    width:       u32
    height:      u32
    level:       u8
    superRes:    bool
}

struct DecodePacket
{
    sequence: SequenceInfo
    tile:     const [..] u8
}

struct ObuReader
{
    bytes:    const [..] u8
    position: u64
}

struct Obu
{
    kind:    u8
    payload: const [..] u8
}

impl ObuReader
{
    mtd readByte()->u8 fail
    {
        if .position >= .bytes.count
        {
            fail InvalidFormatError{"truncated AV1 OBU header"}
        }
        let result = .bytes[.position]
        .position += 1
        return result
    }

    mtd readObu()->Obu fail
    {
        let header = try .readByte()
        if header & 0x81
        {
            fail InvalidFormatError{"invalid AV1 OBU header"}
        }
        if (header & 6) != 2
        {
            fail UnsupportedFormatError{"AVIF monochrome decoding requires unlayered, sized OBUs"}
        }

        var length: u64
        for index in 8
        {
            let byte = try .readByte()
            length |= cast(u64, byte & 127) << (index * 7)
            if not (byte & 128)
            {
                if length > .bytes.count - .position
                {
                    fail InvalidFormatError{"truncated AV1 OBU payload"}
                }
                let end = .position + length
                let payload = .bytes[.position until end]
                .position = end
                return { (header >> 3) & 15, payload }
            }
        }
        fail InvalidFormatError{"invalid AV1 OBU length"}
    }
}

func readSequence(bytes: const [..] u8)->SequenceInfo fail
{
    var bits = BitReader{bytes: bytes}
    let profile = try bits.read(3)
    let still   = try bits.read(1)
    let reduced = try bits.read(1)
    if profile != 0 or not still or not reduced
    {
        fail UnsupportedFormatError{"AVIF decoding requires a reduced AV1 Main still picture"}
    }

    let level      = try bits.read(5)
    let widthBits  = (try bits.read(4)) + 1
    let heightBits = (try bits.read(4)) + 1
    let width      = (try bits.read(widthBits)) + 1
    let height     = (try bits.read(heightBits)) + 1
    if width > DecodeMaxDimension or height > DecodeMaxDimension or level > 13
    {
        fail UnsupportedFormatError{"AVIF monochrome picture exceeds the supported dimensions or level"}
    }

    if try bits.read(1)
    {
        fail UnsupportedFormatError{"AVIF monochrome decoding requires 64-pixel superblocks"}
    }
    // Filter intra is irrelevant for palette blocks.
    discard try bits.read(2)
    let superRes = try bits.read(1) != 0
    // Lossless frames bypass CDEF and loop restoration.
    discard try bits.read(2)
    let highDepth = try bits.read(1)
    let mono      = try bits.read(1)
    if highDepth or not mono
    {
        fail UnsupportedFormatError{"AVIF decoding supports only 8-bit monochrome samples"}
    }

    if try bits.read(1)
    {
        let primaries = try bits.read(8)
        let transfer  = try bits.read(8)
        let matrix    = try bits.read(8)
        if (primaries != 1 and primaries != 2) or (transfer != 13 and transfer != 2) or (matrix != 1 and matrix != 2)
        {
            fail UnsupportedFormatError{"AVIF monochrome decoding supports SDR sRGB or unspecified color"}
        }
    }
    if not (try bits.read(1)) or (try bits.read(1))
    {
        fail UnsupportedFormatError{"AVIF monochrome decoding requires full range and no film grain"}
    }
    try bits.readTrailingBits()
    return {width, height, cast(u8, level), superRes}
}

func readFrame(bytes: const [..] u8, sequence: SequenceInfo)->const [..] u8 fail
{
    var bits = BitReader{bytes: bytes}
    let frozen  = try bits.read(1)
    let palette = try bits.read(1)
    if not frozen or not palette
    {
        fail UnsupportedFormatError{"AVIF monochrome decoding requires palette prediction and frozen entropy models"}
    }
    discard try bits.read(1) // Integer motion is fixed by the still frame.
    if sequence.superRes and (try bits.read(1))
    {
        fail UnsupportedFormatError{"AVIF monochrome decoding does not support super-resolution"}
    }
    let scaled = try bits.read(1)
    let copy   = try bits.read(1)
    let uniform = try bits.read(1)
    if scaled or copy or not uniform
    {
        fail UnsupportedFormatError{"AVIF monochrome decoding requires the coded size and uniform tiles without intra block copy"}
    }
    if (sequence.width > 64 and (try bits.read(1))) or (sequence.height > 64 and (try bits.read(1)))
    {
        fail UnsupportedFormatError{"AVIF monochrome decoding supports one tile"}
    }
    if (try bits.read(8)) or (try bits.read(1)) or (try bits.read(1)) or (try bits.read(1))
    {
        fail UnsupportedFormatError{"AVIF monochrome decoding requires base quantizer zero without extensions"}
    }
    discard try bits.read(1) // The lossless frame fixes the transforms.
    try bits.readZeros((8 - (bits.position & 7)) & 7)
    return bytes[bits.position / 8 until bytes.count]
}

func readAv1(bytes: const [..] u8)->DecodePacket fail
{
    var input = ObuReader{bytes: bytes}
    var sequence = try input.readObu()
    if sequence.kind == 2 and not sequence.payload.count
    {
        sequence = try input.readObu()
    }
    if sequence.kind != 1
    {
        fail InvalidFormatError{"AVIF item does not start with one AV1 sequence header"}
    }
    let info  = try readSequence(sequence.payload)
    let frame = try input.readObu()
    if frame.kind != 6 or input.position != bytes.count
    {
        fail UnsupportedFormatError{"AVIF monochrome decoding requires one AV1 frame OBU"}
    }
    return {info, try readFrame(frame.payload, info)}
}
