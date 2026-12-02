//! Format: Multiple-image Network Graphics.
//! Supported: A single embedded PNG covering the canvas, without compositing controls.
//! Role: Validates the MNG envelope and hands the PNG datastream to the native PNG decoder.
//

#global namespace Mng
#global private

using Core, Core.Errors

const Magic: [8] u8 = [0x8A, 'M', 'N', 'G', 13, 10, 26, 10]
const MainHeader = 0x4D48_4452_u32
const MainEnd    = 0x4D45_4E44_u32
const ImageHeader = 0x4948_4452_u32
const ImageEnd    = 0x4945_4E44_u32

internal struct Decoder {}

struct Chunk
{
    kind: u32
    body: const [..] u8
    end:  u64
}

func read32(data: const [*] u8)->u32
{
    return Math.bigEndianToNative(cast(const [*] u32, data)[0])
}

func readChunk(input: const [..] u8, offset: u64)->Chunk fail
{
    if input.count - offset < 12
    {
        fail InvalidFormatError{"MNG chunk header is truncated"}
    }

    let start  = input.buffer + offset
    let length = cast(u64, read32(start))
    if length > input.count - offset - 12
    {
        fail InvalidFormatError{"MNG chunk data is truncated"}
    }

    return {read32(start + 4), input[offset + 8 until offset + 8 + length], offset + length + 12}
}

func checkEnvelopeCrc(input: const [..] u8, offset: u64, chunk: const *Chunk) fail
{
    let checksumAt = chunk.end - 4
    if Hash.Crc32.compute(input[offset + 4 until checksumAt]) != read32(input.buffer + checksumAt)
    {
        fail InvalidFormatError{"MNG envelope checksum is invalid"}
    }
}

impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"MNG - Multiple-image Network Graphics", ".mng"}

    mtd impl decode(bytes: const [..] u8, options: DecodeOptions)->Image fail
    {
        if bytes.count < 8 or not Slice.equals(bytes[0 until 8], Magic)
        {
            fail InvalidFormatError{"MNG signature is invalid"}
        }

        let main = try readChunk(bytes, 8)
        if main.kind != MainHeader or main.body.count != 28
        {
            fail InvalidFormatError{"MNG needs a 28-byte main header"}
        }

        try checkEnvelopeCrc(bytes, 8, &main)
        let width  = read32(main.body.buffer)
        let height = read32(main.body.buffer + 4)
        if not width or not height
        {
            fail InvalidFormatError{"MNG canvas dimensions must be positive"}
        }

        let first = try readChunk(bytes, main.end)
        if first.kind != ImageHeader
        {
            fail UnsupportedFormatError{"MNG needs a full-canvas PNG immediately after the main header"}
        }

        if first.body.count != 13
        {
            fail InvalidFormatError{"MNG embedded PNG header has an invalid size"}
        }

        if read32(first.body.buffer) != width or read32(first.body.buffer + 4) != height
        {
            fail UnsupportedFormatError{"MNG embedded PNG does not cover its canvas"}
        }

        // PNG validates its own chunks and checksums from IHDR to IEND.
        var chunk = first
        while chunk.kind != ImageEnd
        {
            chunk = try readChunk(bytes, chunk.end)
            if chunk.kind == MainEnd
            {
                fail InvalidFormatError{"MNG embedded PNG has no end chunk"}
            }
        }

        let end = try readChunk(bytes, chunk.end)
        if end.kind != MainEnd
        {
            fail UnsupportedFormatError{"MNG contains additional images or composition controls"}
        }

        if end.body.count or end.end != bytes.count
        {
            fail InvalidFormatError{"MNG end chunk has extra data"}
        }

        try checkEnvelopeCrc(bytes, chunk.end, &end)
        return try Png.decodeDatastream(bytes[main.end until chunk.end], options)
    }
}
