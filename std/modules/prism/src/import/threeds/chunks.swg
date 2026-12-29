#global #[Swag.StrictSafety]
#global namespace ThreeDs

using Core, Core.Math, Prism.Usd

// Bytes of the identifier and the length that start a chunk.
private const HeaderBytes = 6_u64

// Reads the fields of a chunk in order, then the chunks after them.
struct ChunkReader
{
    bytes:  [..] const u8 = []
    offset: u64
}

// A chunk of the file.
struct Chunk
{
    id:   u16
    body: ChunkReader
}

impl ChunkReader
{
    mtd const left()->u64 => .bytes.count - .offset

    private mtd take(count: u64)->[..] const u8 fail
    {
        if count > .left()
        {
            fail invalidError("3DS chunk ends inside of its data")
        }

        defer .offset += count
        return .bytes[.offset until .offset + count]
    }

    mtd readU8()->u8 fail => (try .take(1))[0]

    mtd readU16()->u16 fail
    {
        let data = try .take(2)
        return cast(u16, data[0]) | cast(u16, data[1]) << 8
    }

    mtd readU32()->u32 fail
    {
        let low = try .readU16()
        return cast(u32, low) | cast(u32, try .readU16()) << 16
    }

    // Reads a number, zero for one that is not finite.
    mtd readF32()->f32 fail
    {
        let value = cast #bit(f32, try .readU32())
        return Math.isFinite(value) ? value : 0
    }

    // Reads three numbers. The files have Z up, as every value here keeps it.
    mtd readVector()->Vector3 fail
    {
        let x = try .readF32()
        let y = try .readF32()
        return {x, y, try .readF32()}
    }

    // Reads a text that a zero ends. Old files use the code page of Windows.
    mtd readText()->String fail
    {
        var end = .offset
        while end < .bytes.count and .bytes[end]
        {
            end += 1
        }

        if end == .bytes.count
        {
            fail invalidError("3DS text has no end")
        }

        let data = .bytes[.offset until end]
        .offset = end + 1
        return Utf8.isValid(data) ? String.from(cast(string, data)) : Text.decode(data, .Windows1252)
    }

    // Returns how many elements of `size` bytes follow, which a 16-bit number states.
    mtd readCount(size: u64)->u64 fail
    {
        let result = cast(u64, try .readU16())
        if result * size > .left()
        {
            fail invalidError("3DS chunk has room for % of its % elements", .left() / size, result)
        }

        return result
    }

    // Reads the next chunk, or returns false after the last one. The few bytes that some files have
    // after it are ignored.
    mtd next(chunk: *Chunk)->bool fail
        where chunk.body.bytes keeps me
        where chunk.body keeps .bytes
    {
        if .left() < HeaderBytes
        {
            return false
        }

        chunk.id = try .readU16()
        let size = cast(u64, try .readU32())
        if size < HeaderBytes or size - HeaderBytes > .left()
        {
            fail invalidError("3DS chunk 0x%{X04} has the invalid length %", chunk.id, size)
        }

        chunk.body = {bytes: try .take(size - HeaderBytes)}
        return true
    }
}
