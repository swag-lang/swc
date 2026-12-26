#global private

using Swag, Core.Errors

#test
{
    let nullValue    = Serialization.Value.nullValue()
    let boolValue    = Serialization.Value.fromBool(true)
    let signed       = Serialization.Value.fromS64(-9223372036854775808)
    let unsigned     = Serialization.Value.fromU64(0xFFFF_FFFF_FFFF_FFFF_u64)
    let single       = Serialization.Value.fromF32(1.5)
    let double       = Serialization.Value.fromF64(-2.25)
    let singleNan    = Serialization.Value.fromF32(cast #bit (f32, 0x7FC0BEEF_u32))
    let doubleNan    = Serialization.Value.fromF64(cast #bit (f64, 0x7FF800000000BEEF_u64))
    let negativeZero = Serialization.Value.fromF64(cast #bit (f64, 0x8000000000000000_u64))
    let text         = expect Serialization.Value.fromText("TagBin value")
    let bytes        = Serialization.Value.fromBytes([0_u8, 1, 0xFE, 0xFF])

    Swag.require(nullValue.valueKind() == .Null)
    Swag.require(boolValue.valueKind() == .Boolean and expect boolValue.asBool())
    Swag.require(expect signed.asS64() == -9223372036854775808)
    Swag.require(expect unsigned.asU64() == 0xFFFF_FFFF_FFFF_FFFF_u64)
    Swag.require(expect single.asF32() == 1.5)
    Swag.require(expect double.asF64() == -2.25)
    Swag.require(cast #bit (u32, expect singleNan.asF32()) == 0x7FC0BEEF_u32)
    Swag.require(cast #bit (u64, expect doubleNan.asF64()) == 0x7FF800000000BEEF_u64)
    Swag.require(cast #bit (u64, expect negativeZero.asF64()) == 0x8000000000000000_u64)
    Swag.require(expect text.asText() == "TagBin value")
    Swag.require(Slice.equals(expect bytes.asBytes().toSlice(), [0_u8, 1, 0xFE, 0xFF]))

    let invalidUtf8 = [0xC0_u8, 0xAF]
    requireError(try Serialization.Value.fromText(cast(string, invalidUtf8)), Errors.SerializationError)

    requireError(try text.asS64(), Errors.SerializationError)
}

#test
{
    let item  = Serialization.Value.fromU64(19)
    var array = Serialization.Value.array()
    expect array.append(item)
    Swag.require(array.valueKind() == .Array and array.count() == 1)
    Swag.require(expect array.item(0).asU64() == 19)

    expect array.setItem(0, Serialization.Value.fromU64(23))
    Swag.require(expect array.item(0).asU64() == 23)

    var independent = array
    expect independent.setItem(0, Serialization.Value.fromU64(29))
    Swag.require(expect array.item(0).asU64() == 23)
    Swag.require(expect independent.item(0).asU64() == 29)
    Swag.require(expect array.removeItem(0).asU64() == 23)
    Swag.require(array.count() == 0)

    var map = Serialization.Value.map()
    expect map.addEntry(expect Serialization.Value.fromText("mode"), Serialization.Value.fromBool(true))
    Swag.require(map.valueKind() == .Map and map.count() == 1)
    let pair = expect map.entry(0)
    Swag.require(expect pair.key.asText() == "mode")
    Swag.require(expect pair.value.asBool())

    expect map.setEntry(0, expect Serialization.Value.fromText("mode"), Serialization.Value.fromBool(false))
    let updated = expect map.entry(0)
    Swag.require(not expect updated.value.asBool())
    let removed = expect map.removeEntry(0)
    Swag.require(expect removed.key.asText() == "mode")
    Swag.require(map.count() == 0)
}

#test
{
    let typeId = expect Guid128.parse("4d9b85e3-f2ec-4b30-81a9-4d7f6ca7fefa")
    var record = expect Serialization.Value.record(typeId, 4)
    expect record.addField(2, expect Serialization.Value.fromText("known"))
    expect record.addField(90, expect Serialization.Value.opaque(0xD0, "future field bytes"))

    Swag.require(record.valueKind() == .Record)
    Swag.require(expect record.getTypeId() == typeId)
    Swag.require(expect record.getSchemaVersion() == 4)
    Swag.require(record.count() == 2 and record.hasField(90))
    Swag.require(not record.hasField(3))

    let first = expect record.field(0)
    Swag.require(first.id == 2 and expect first.value.asText() == "known")
    let unknown = unwrap record.findField(90)
    Swag.require(expect unknown.getOpaqueKind() == 0xD0)
    Swag.require(Slice.equals(expect unknown.opaquePayload().toSlice(), "future field bytes"))

    expect record.setField(2, expect Serialization.Value.fromText("updated"))
    Swag.require(expect (unwrap record.findField(2)).asText() == "updated")
    Swag.require(expect record.removeField(2))
    Swag.require(not record.hasField(2))
    Swag.require(not expect record.removeField(3))

    requireError(try record.addField(90, Serialization.Value.nullValue()), Errors.SerializationError)
}

#test
{
    let typeId    = expect Guid128.parse("ffeeddcc-bbaa-9988-7766-554433221100")
    let extension = expect Serialization.Value.extension(typeId, 7, [1_u8, 2, 3])
    Swag.require(extension.valueKind() == .Extension)
    Swag.require(expect extension.getTypeId() == typeId)
    Swag.require(expect extension.getSchemaVersion() == 7)
    Swag.require(Slice.equals(expect extension.extensionPayload().toSlice(), [1_u8, 2, 3]))

    requireError(try Serialization.Value.opaque(12, "invalid"), Errors.SerializationError)

    requireError(try Serialization.Value.record({}, 1), Errors.SerializationError)
}

// A value placed in itself: the item or the field gets a copy of the value as it was.
#test
{
    var list = Serialization.Value.array()
    expect list.append(expect Serialization.Value.fromText("the item before"))
    expect list.setItem(0, list)
    let item = expect list.item(0)
    Swag.require(item.valueKind() == .Array and item.count() == 1)
    Swag.require(expect (expect item.item(0)).asText() == "the item before")

    var record = expect Serialization.Value.record(expect Guid128.parse("00112233-4455-6677-8899-aabbccddeeff"), 1)
    expect record.setField(2, expect Serialization.Value.fromText("the field before"))
    expect record.setField(2, record)
    let field = unwrap record.findField(2)
    Swag.require(field.valueKind() == .Record)
    Swag.require(expect (unwrap field.findField(2)).asText() == "the field before")
}
