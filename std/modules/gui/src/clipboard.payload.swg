#global namespace Clipboard

using Core, Core.Serialization

// A typed clipboard envelope borrows its bytes until they are copied or serialized.
struct TypedPayload
{
    crc:  u32
    data: maybe [..] const u8
}

impl TypedPayload
{
    mtd const encode()->Array!{u8}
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

private func valueSchema()->Guid128 => expect Guid128.parse("f0c84b76-7036-483b-add8-af60cf5cec97")

// Keep owned byte arrays outside the TagBin document so large images can travel with their
// annotations. References hold an offset, length and checksum into the appended byte arrays.
// The final little-endian word gives the length of the TagBin document.
func encodeValue(data: *const void, type: typeinfo)->Array!{u8} fail
{
    var arrays: Array!{#type [..] const u8}
    var offset = 0_u64
    let encode = func|arrays = ref arrays, offset = ref offset|(data: *const void, type: typeinfo, value: *Value)->bool fail
    {
        if type != Array!{u8}
        {
            return false
        }

        let bytes = cast(*const Array!{u8}, data).toSlice()
        if not bytes.count
        {
            return false
        }

        deref value = Value.array()
        try value.append(Value.fromU64(deref offset))
        try value.append(Value.fromU64(bytes.count))
        try value.append(Value.fromU64(Hash.Crc32.compute(bytes)))
        arrays.add(bytes)
        deref offset += bytes.count
        return true
    }

    var payload = try TagBin.encodeNamed(data, type, valueSchema(), encode)
    let size    = payload.count
    for array in arrays
    {
        payload.add(array)
    }

    var trailer = ByteStream.openWrite(ref payload)
    trailer.setPosition(payload.count)
    trailer.writeLittleEndian(size)
    return payload
}

func decodeValue(payload: [..] const u8, data: *void, type: typeinfo) fail
{
    if payload.count < TagBin.HeaderSize + #sizeof(u64)
    {
        fail Errors.InvalidFormatError{}
    }

    let end     = payload.count - #sizeof(u64)
    var trailer = ByteStream.openRead(payload[end to])
    let size    = try trailer.readLittleEndian!{u64}()
    if size > end
    {
        fail Errors.InvalidFormatError{}
    }

    let storage   = payload[size until end]
    var remaining = storage.count
    let decode    = func|storage, remaining = ref remaining|(data: *void, type: typeinfo, value: *const Value)->bool fail
    {
        if type != Array!{u8} or value.valueKind() != .Array
        {
            return false
        }

        if value.count() != 3
        {
            fail Errors.InvalidFormatError{}
        }

        let offset = try value.item(0).asU64()
        let size   = try value.item(1).asU64()
        if offset > storage.count or size > storage.count - offset or size > deref remaining
        {
            fail Errors.InvalidFormatError{}
        }

        let bytes = storage[offset until offset + size]
        if Hash.Crc32.compute(bytes) != try value.item(2).asU64()
        {
            fail Errors.InvalidFormatError{}
        }

        let array = cast(*Array!{u8}, data)
        array.clear()
        array.add(bytes)
        deref remaining -= size
        return true
    }

    try TagBin.decodeNamed(payload[until size], data, type, valueSchema(), decode)
    if remaining
    {
        fail Errors.InvalidFormatError{}
    }
}
