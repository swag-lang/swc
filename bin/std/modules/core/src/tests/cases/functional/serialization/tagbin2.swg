#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core.Errors

#test
{
    let typeId = expect Guid128.parse("00010203-0405-0607-0809-0a0b0c0d0e0f")
    var root   = expect Serialization.Value.record(typeId, 1)
    expect root.addField(1, Serialization.Value.fromU64(300))
    expect root.addField(2, expect Serialization.Value.fromText("hi"))

    let expected = [
        0x53_u8, 0x57, 0x41, 0x47, 0x54, 0x42, 0x32, 0x00,
        0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07,
        0x08, 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F,
        0x01, 0x00, 0x00, 0x00, 0x0D, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x60, 0xEA, 0x16, 0x97,
        0x02, 0x01, 0x04, 0x04, 0x02, 0xAC, 0x02, 0x02,
        0x04, 0x07, 0x02, 0x68, 0x69]
    let encoded = expect Serialization.TagBin2.encode(&root)
    Swag.require(Slice.equals(encoded.toSlice(), expected))
    let decoded = expect Serialization.TagBin2.decode(encoded.toSlice())
    Swag.require(expect decoded.getTypeId() == typeId)
    Swag.require(expect decoded.getSchemaVersion() == 1)
    Swag.require(Slice.equals(expect Serialization.TagBin2.encode(&decoded).toSlice(), expected))
}

#test
{
    let typeId = expect Guid128.parse("4d9b85e3-f2ec-4b30-81a9-4d7f6ca7fefa")
    var nested = expect Serialization.Value.record(typeId, 4)
    expect nested.addField(8, Serialization.Value.fromU64(9))
    expect nested.addField(9, Serialization.Value.fromBytes([0_u8, 0x7F, 0x80, 0xFF]))
    let nestedExtensionId = expect Guid128.parse("11223344-5566-7788-99aa-bbccddeeff00")
    expect nested.addField(11, expect Serialization.Value.extension(nestedExtensionId, 2, [0xAA_u8, 0x55]))
    var nestedRows = Serialization.Value.array()
    expect nestedRows.append(nested)

    var map = Serialization.Value.map()
    expect map.addEntry(Serialization.Value.fromU64(9), nested)
    expect map.addEntry(Serialization.Value.fromU64(1), Serialization.Value.fromS64(-9223372036854775808))
    var root = expect Serialization.Value.record(typeId, 5)
    expect root.addField(7, map)
    let extensionId = expect Guid128.parse("ffeeddcc-bbaa-9988-7766-554433221100")
    expect root.addField(10, expect Serialization.Value.extension(extensionId, 3, [0_u8, 0xFE, 0xFF]))
    expect root.addField(99, expect Serialization.Value.opaque(0xD0, "future"))
    expect root.addField(13, Serialization.Value.fromU64(0xFFFF_FFFF_FFFF_FFFF_u64))
    expect root.addField(14, Serialization.Value.fromS64(0x7FFF_FFFF_FFFF_FFFF))
    expect root.addField(15, Serialization.Value.fromF32(-0.0))
    expect root.addField(16, Serialization.Value.fromBytes([0_u8, 0x7F, 0x80, 0xFF]))
    expect root.addField(19, Serialization.Value.fromF32(cast #bit (f32, 0x7FC0BEEF_u32)))
    var values = Serialization.Value.array()
    expect values.append(Serialization.Value.fromS64(-7))
    for index in 23
    {
        expect values.append(Serialization.Value.fromS64(cast(s64, index * 7 - 160)))
    }
    expect root.addField(17, values)
    expect root.addField(18, nestedRows)
    let bytes = expect Serialization.TagBin2.encode(&root)
    Swag.require(bytes.count > 48)
    var decoded = expect Serialization.TagBin2.decode(bytes.toSlice())
    Swag.require(decoded.count() == 10)
    let originalFloat = unwrap decoded.findField(15)
    var originalFloatWire: Array!{u8}
    originalFloatWire.add(originalFloat.preservedWireBytes())
    let originalNan = unwrap decoded.findField(19)
    var originalNanWire: Array!{u8}
    originalNanWire.add(originalNan.preservedWireBytes())
    expect decoded.setField(12, Serialization.Value.fromF32(-0.0))
    let edited       = expect Serialization.TagBin2.encode(&decoded)
    let decodedAgain = expect Serialization.TagBin2.decode(edited.toSlice())
    let stable       = expect Serialization.TagBin2.encode(&decodedAgain)
    Swag.require(Slice.equals(stable.toSlice(), edited.toSlice()))
    Swag.require(decodedAgain.hasField(7) and decodedAgain.hasField(10) and decodedAgain.hasField(99))
    Swag.require(expect (unwrap decodedAgain.findField(13)).asU64() == 0xFFFF_FFFF_FFFF_FFFF_u64)
    Swag.require(expect (unwrap decodedAgain.findField(14)).asS64() == 0x7FFF_FFFF_FFFF_FFFF)
    Swag.require(Slice.equals(expect (unwrap decodedAgain.findField(16)).asBytes().toSlice(), [0_u8, 0x7F, 0x80, 0xFF]))
    let valuesAgain = unwrap decodedAgain.findField(17)
    Swag.require(valuesAgain.valueKind() == .Array and valuesAgain.count() == 24)
    Swag.require(expect (try valuesAgain.item(0)).asS64() == -7)
    let rowsAgain = unwrap decodedAgain.findField(18)
    Swag.require(rowsAgain.valueKind() == .Array and rowsAgain.count() == 1)
    let rowAgain = expect rowsAgain.item(0)
    Swag.require(rowAgain.valueKind() == .Record and rowAgain.count() == 3)
    Swag.require(Slice.equals(expect (unwrap rowAgain.findField(9)).asBytes().toSlice(), [0_u8, 0x7F, 0x80, 0xFF]))
    Swag.require(Slice.equals((unwrap decodedAgain.findField(15)).preservedWireBytes(), originalFloatWire.toSlice()))
    Swag.require(Slice.equals((unwrap decodedAgain.findField(19)).preservedWireBytes(), originalNanWire.toSlice()))
    let opaque         = unwrap decodedAgain.findField(99)
    Swag.require(expect opaque.getOpaqueKind() == 0xD0)
    Swag.require(Slice.equals(expect opaque.opaquePayload().toSlice(), "future"))
    let decodedMap  = unwrap decodedAgain.findField(7)
    Swag.require(decodedMap.valueKind() == .Map and decodedMap.count() == 2)
    let nestedAgain = expect decodedMap.entry(1)
    Swag.require(expect nestedAgain.key.asU64() == 9)
    Swag.require(nestedAgain.value.valueKind() == .Record and nestedAgain.value.count() == 3)
    Swag.require(Slice.equals(expect (unwrap nestedAgain.value.findField(9)).asBytes().toSlice(), [0_u8, 0x7F, 0x80, 0xFF]))
    let extensionAgain    = unwrap nestedAgain.value.findField(11)
    Swag.require(expect extensionAgain.getSchemaVersion() == 2)
    Swag.require(Slice.equals(expect extensionAgain.extensionPayload().toSlice(), [0xAA_u8, 0x55]))
    Swag.require(nested.count() == 3 and root.count() == 10)
}

#test
{
    let typeId = expect Guid128.parse("00010203-0405-0607-0809-0a0b0c0d0e0f")
    var root   = expect Serialization.Value.record(typeId, 0)
    expect root.addField(1, Serialization.Value.fromBool(true))
    var bytes = expect Serialization.TagBin2.encode(&root)
    bytes[48] = 0x81
    bytes[49] = 0x00

    // The modified payload must fail checksum validation before noncanonical payload parsing.
    var error: Swag.Error
    discard catch Serialization.TagBin2.decode(bytes.toSlice()) as error
    Swag.require(error.value() is Errors.SerializationError)

    bytes       = expect Serialization.TagBin2.encode(&root)
    bytes.count -= 1
    var truncated: Swag.Error
    discard catch Serialization.TagBin2.decode(bytes.toSlice()) as truncated
    Swag.require(truncated.value() is Errors.SerializationError)
}

#test
{
    let typeId = expect Guid128.parse("00010203-0405-0607-0809-0a0b0c0d0e0f")
    var root   = expect Serialization.Value.record(typeId, 1)
    expect root.addField(1, Serialization.Value.fromU64(300))
    var bytes = expect Serialization.TagBin2.encode(&root)

    // Turn the canonical two-byte varint 0xAC 0x02 into overlong 0xAC 0x82 0x00.
    bytes.insertAt(54, 0_u8)
    bytes[50] = 5
    bytes[52] = 3
    bytes[54] = 0x82
    bytes[55] = 0
    var header = ByteStream.openWrite(&bytes)
    header.setPosition(36)
    header.writeLittleEndian(8_u64)
    header.writeLittleEndian(Hash.crc32c(bytes.toSlice()[48 until bytes.count]))

    var error: Swag.Error
    discard catch Serialization.TagBin2.decode(bytes.toSlice()) as error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    let rootTypeId = expect Guid128.parse("e75d4d11-2a54-4b6f-8e10-f1a8b7ce0d31")
    let rowTypeId = expect Guid128.parse("095eef32-48a1-4d7e-9dc1-ae8f644fc209")
    var scores = Serialization.Value.array()
    for index in 24
    {
        expect scores.append(Serialization.Value.fromS64(cast(s64, index * 7 - 160)))
    }
    var payload: Array!{u8}
    for 48
    {
        payload.add(0)
    }
    var row = expect Serialization.Value.record(rowTypeId, 1)
    expect row.addField(1, Serialization.Value.fromS64(0))
    expect row.addField(2, expect Serialization.Value.fromText("capture-00000"))
    expect row.addField(3, Serialization.Value.fromBool(false))
    expect row.addField(4, scores)
    expect row.addField(5, Serialization.Value.fromBytes(payload.toSlice()))
    var rows = Serialization.Value.array()
    expect rows.append(row)
    var root = expect Serialization.Value.record(rootTypeId, 1)
    expect root.addField(1, rows)

    let encoded = expect Serialization.TagBin2.encode(&root)
    let decoded = expect Serialization.TagBin2.decode(encoded.toSlice())
    let stable = expect Serialization.TagBin2.encode(&decoded)
    Swag.require(Slice.equals(stable.toSlice(), encoded.toSlice()))
    let decodedRows = unwrap decoded.findField(1)
    let decodedRow = expect decodedRows.item(0)
    Swag.require((expect (unwrap decodedRow.findField(5)).asBytes()).count == 48)
    Swag.require((unwrap decodedRow.findField(4)).count() == 24)
}

#test
{
    let rootId   = expect Guid128.parse("00010203-0405-0607-0809-0a0b0c0d0e0f")
    let nestedId = expect Guid128.parse("11223344-5566-7788-99aa-bbccddeeff00")
    var nested   = expect Serialization.Value.record(nestedId, 1)
    var root     = expect Serialization.Value.record(rootId, 1)
    expect root.addField(1, nested)
    var bytes = expect Serialization.TagBin2.encode(&root)
    for index in 53 until 69
    {
        bytes[index] = 0
    }

    var header = ByteStream.openWrite(&bytes)
    header.setPosition(44)
    header.writeLittleEndian(Hash.crc32c(bytes.toSlice()[48 until bytes.count]))
    var error: Swag.Error
    discard catch Serialization.TagBin2.decode(bytes.toSlice()) as error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    let rootId      = expect Guid128.parse("00010203-0405-0607-0809-0a0b0c0d0e0f")
    let extensionId = expect Guid128.parse("11223344-5566-7788-99aa-bbccddeeff00")
    var root        = expect Serialization.Value.record(rootId, 1)
    expect root.addField(1, expect Serialization.Value.extension(extensionId, 1, []))
    var bytes = expect Serialization.TagBin2.encode(&root)
    for index in 53 until 69
    {
        bytes[index] = 0
    }

    var header = ByteStream.openWrite(&bytes)
    header.setPosition(44)
    header.writeLittleEndian(Hash.crc32c(bytes.toSlice()[48 until bytes.count]))
    var error: Swag.Error
    discard catch Serialization.TagBin2.decode(bytes.toSlice()) as error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    let typeId = expect Guid128.parse("00010203-0405-0607-0809-0a0b0c0d0e0f")
    let root   = expect Serialization.Value.record(typeId, 1)
    var bytes  = expect Serialization.TagBin2.encode(&root)
    for index in 16 until 32
    {
        bytes[index] = 0
    }

    var error: Swag.Error
    discard catch Serialization.TagBin2.decode(bytes.toSlice()) as error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    let typeId = expect Guid128.parse("00010203-0405-0607-0809-0a0b0c0d0e0f")
    let root   = expect Serialization.Value.record(typeId, 1)
    var bytes  = expect Serialization.TagBin2.encode(&root)
    bytes.insertAt(49, 0_u8)
    bytes.insertAt(50, 0_u8)
    bytes[48] = 0xC1
    bytes[49] = 0x84
    bytes[50] = 0x3D
    var header = ByteStream.openWrite(&bytes)
    header.setPosition(36)
    header.writeLittleEndian(3_u64)
    header.writeLittleEndian(Hash.crc32c(bytes.toSlice()[48 until bytes.count]))
    var error: Swag.Error
    discard catch Serialization.TagBin2.decode(bytes.toSlice()) as error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    let typeId = expect Guid128.parse("00010203-0405-0607-0809-0a0b0c0d0e0f")
    var map    = Serialization.Value.map()
    expect map.addEntry(Serialization.Value.fromU64(9), Serialization.Value.nullValue())
    expect map.addEntry(Serialization.Value.fromU64(1), Serialization.Value.nullValue())
    var root = expect Serialization.Value.record(typeId, 1)
    expect root.addField(1, map)
    var bytes = expect Serialization.TagBin2.encode(&root)

    // Both integer keys have three-byte nodes. Swap their payload bytes to reverse key order.
    let firstKey = bytes[56]
    bytes[56] = bytes[61]
    bytes[61] = firstKey
    var header = ByteStream.openWrite(&bytes)
    header.setPosition(44)
    header.writeLittleEndian(Hash.crc32c(bytes.toSlice()[48 until bytes.count]))
    var error: Swag.Error
    discard catch Serialization.TagBin2.decode(bytes.toSlice()) as error
    Swag.require(error.value() is Errors.SerializationError)
}
