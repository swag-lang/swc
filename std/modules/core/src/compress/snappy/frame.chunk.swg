#global #[Swag.StrictSafety]
#global namespace Compress.SnappyFrame
#global internal

using Core.Errors

const StreamId: [?] u8 = [0xFF, 6, 0, 0, 's', 'N', 'a', 'P', 'p', 'Y']
const ChunkBytes       = 64_u64 * 1024

struct Chunk
{
    start:    u64
    end:      u64
    size:     u64
    position: u64
    preamble: u64
    checksum: u32
    stored:   bool
}

func readChunk(buffer: [..] const u8, offset: *u64)->Chunk fail
{
    while deref offset < buffer.count
    {
        if buffer.count - deref offset < 4
        {
            fail InvalidFormatError{"truncated Snappy chunk header"}
        }

        let header = Math.readLittleEndian!{u32}(buffer, deref offset)
        let kind   = header & 255
        let size   = cast(u64, header >> 8)
        let start  = deref offset + 4
        if size > buffer.count - start
        {
            fail InvalidFormatError{"truncated Snappy chunk"}
        }

        let end = start + size
        deref offset = end

        if kind >= 0x80
        {
            if kind == 0xFF and not Slice.equals(buffer[start until end], StreamId[4 to])
            {
                fail InvalidFormatError{"invalid Snappy stream identifier"}
            }

            continue
        }

        if kind > 1
        {
            fail UnsupportedFormatError{"reserved unskippable Snappy chunk"}
        }

        if size < 4
        {
            fail InvalidFormatError{"truncated Snappy chunk checksum"}
        }

        let body     = start + 4
        var decoded  = end - body
        var preamble = 0_u64
        if not kind
        {
            let raw = try Snappy.readHeader(buffer[body until end], Swag.U32.Max)
            decoded  = raw.size
            preamble = raw.end
        }

        if decoded > ChunkBytes
        {
            fail InvalidFormatError{"Snappy chunk exceeds 64 KiB"}
        }

        return {start: body, end: end, size: decoded, preamble: preamble,
                checksum: Math.readLittleEndian!{u32}(buffer, start), stored: kind == 1}
    }

    return {}
}

func decodeChunk(output: [..] u8, buffer: [..] const u8, chunk: Chunk) fail
{
    try decodeChunkInto(output[chunk.position until chunk.position + chunk.size], buffer, chunk)
}

func decodeChunkInto(plain: [..] u8, buffer: [..] const u8, chunk: Chunk) fail
{
    let packed = buffer[chunk.start until chunk.end]
    if chunk.stored
    {
        if chunk.size
        {
            Slice.copy(plain, packed)
        }
    }
    else
    {
        try Snappy.decode(plain, packed, chunk.preamble)
    }

    if checksum(plain) != chunk.checksum
    {
        fail InvalidFormatError{"Snappy chunk checksum mismatch"}
    }
}

#[Swag.Inline]
func checksum(bytes: [..] const u8)->u32
{
    return Swag.ror(Hash.crc32c(bytes), 15) + #wrap 0xA282EAD8_u32
}
