#global if #command == Swag.CompilerCommand.Test
#global private

struct SerializerPayload
{
    number: u32
    active: bool
}

// Instantiate both the scalar interface calls and the reflected-value fallback.
#[Swag.Propagate]
func roundTripSerializedField!{T}(value: T)->T fail
{
    var buffer:     ConcatBuffer
    var encoder:    Serialization.Encoder!{Serialization.Write.TagBin}
    var decoder:    Serialization.Decoder!{Serialization.Read.TagBin}
    var serializer: Serialization.Serializer
    var stored = value

    serializer.startWrite(ref encoder, ref buffer)
    serializer.beginSection()
    serializer.serialize("value", ref stored)
    serializer.endSection()
    serializer.end()

    var result: #returntype
    serializer.startRead(ref decoder, unwrap buffer.toSlice())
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
    var buffer:     ConcatBuffer
    var encoder:    Serialization.Encoder!{Serialization.Write.TagBin}
    var decoder:    Serialization.Decoder!{Serialization.Read.TagBin}
    var serializer: Serialization.Serializer
    var first  = 17_s32
    var second = -9_s32

    expect serializer.startWrite(ref encoder, ref buffer)
    expect serializer.beginSection(.Ordered)
    expect serializer.serialize("first", ref first)
    expect serializer.endSection()
    expect serializer.beginSection(.Ordered)
    expect serializer.serialize("second", ref second)
    expect serializer.endSection()
    expect serializer.end()

    first  = 0
    second = 0
    expect serializer.startRead(ref decoder, unwrap buffer.toSlice())
    expect serializer.beginSection(.Ordered)
    expect serializer.serialize("first", ref first)
    expect serializer.endSection()
    expect serializer.beginSection(.Ordered)
    expect serializer.serialize("second", ref second)
    expect serializer.endSection()
    expect serializer.end()

    Swag.require(first == 17 and second == -9)
}
