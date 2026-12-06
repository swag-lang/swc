#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

// Native clipboard storage can be padded, truncated, or supplied by another process.
#test
{
    let type: typeinfo = s32
    let source         = [1_u8, 2, 3]
    let payload        = Clipboard.TypedPayload{crc: type.crc, data: source}
    var encoded        = payload.encode()
    let decoded        = expect Clipboard.TypedPayload.decode(encoded.toSlice())
    Swag.require(decoded.matches(s32) and not decoded.matches(u64))
    Swag.require(decoded.matches(null))
    Swag.require(decoded.data != null and decoded.data.count == 3 and decoded.data[2] == 3)

    // Every incomplete header and payload fails before any out-of-bounds read or slice.
    for size in encoded.count
    {
        var errorOutcome: Swag.Error
        discard catch Clipboard.TypedPayload.decode(encoded.toSlice()[0 until size]) into errorOutcome
        let error = errorOutcome.value()
        Swag.require(error != null)
    }

    for i in 8
    {
        encoded[4 + i] = 255
    }

    var oversizedOutcome: Swag.Error
    discard catch Clipboard.TypedPayload.decode(encoded.toSlice()) into oversizedOutcome
    let oversized = oversizedOutcome.value()
    Swag.require(oversized != null)

    let empty      = Clipboard.TypedPayload{crc: type.crc}
    var emptyBytes = empty.encode()
    emptyBytes.add(0xA5)
    let withPadding = expect Clipboard.TypedPayload.decode(emptyBytes.toSlice())
    Swag.require(withPadding.matches(s32) and withPadding.data.count == 0)
}
