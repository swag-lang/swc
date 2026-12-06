#global if #command == Swag.CompilerCommand.Test
#global private

struct SerializerPayload
{
    number: u32
    active: bool
}

// Round-trips both scalar and reflected fields through a named map.
#[Swag.Propagate]
func roundTripSerializedField!{T}(value: T)->T fail
{
    var fields:     Serialization.Value
    var serializer: Serialization.Serializer
    var stored = value

    serializer.startNamed(ref fields, true)
    serializer.beginSection()
    serializer.serialize("value", ref stored)
    serializer.endSection()
    serializer.end()

    var result: #returntype
    serializer.startNamed(ref fields, false)
    serializer.beginSection()
    serializer.serialize("value", ref result)
    serializer.endSection()
    serializer.end()
    return result
}

#test
{
    let number = expect roundTripSerializedField(42_u32)
    Swag.require(number == 42)

    let payload = expect roundTripSerializedField(SerializerPayload{number: 7, active: true})
    Swag.require(payload.number == 7)
    Swag.require(payload.active)
}

#test
{
    var fields:     Serialization.Value
    var serializer: Serialization.Serializer
    var first  = 17_s32
    var second = -9_s32

    expect serializer.startNamed(ref fields, true)
    expect serializer.beginSection(.Unordered)
    expect serializer.serialize("first", ref first)
    expect serializer.endSection()
    expect serializer.beginSection(.Unordered)
    expect serializer.serialize("second", ref second)
    expect serializer.endSection()
    expect serializer.end()

    first  = 0
    second = 0
    expect serializer.startNamed(ref fields, false)
    expect serializer.beginSection(.Unordered)
    expect serializer.serialize("first", ref first)
    expect serializer.endSection()
    expect serializer.beginSection(.Unordered)
    expect serializer.serialize("second", ref second)
    expect serializer.endSection()
    expect serializer.end()

    Swag.require(first == 17 and second == -9)
}
