#global namespace Clipboard

using Core

// A typed clipboard envelope borrows its bytes until they are copied or serialized.
struct TypedPayload
{
    crc:  u32
    data: maybe [..] const u8
}

impl TypedPayload
{
    mtd encode()->Array!{u8}
    {
        var result: #returntype
        var stream = ByteStream.openWrite(ref result)
        stream.writeLittleEndian(.crc)
        stream.writeLittleEndian(.data.count)
        if .data
        {
            stream.writeBytes(.data)
        }

        return result
    }

    func decode(bytes: [..] const u8)->TypedPayload fail
    {
        var stream = ByteStream.openRead(bytes)
        var result: #returntype
        result.crc = try stream.readLittleEndian!{u32}()
        let count     = try stream.readLittleEndian!{u64}()
        let remaining = stream.remainingBytes()
        if count > remaining.count
        {
            fail Errors.InvalidFormatError{"clipboard payload is truncated"}
        }

        result.data = remaining[until count]
        return result
    }

    #[Swag.NoInline]
    mtd const matches(type: maybe typeinfo)->bool => not type or .crc == type.crc
}
