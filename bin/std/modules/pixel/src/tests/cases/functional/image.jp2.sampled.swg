#global if #command == Swag.CompilerCommand.Test

using Core

// A lossless ramp on a 2×2 component grid with reference-grid origin (1, 1).
#test
{
    const Source = "/0//UQApAAAAAAAJAAAABwAAAAEAAAABAAAACQAAAAcAAAAAAAAAAAABBwIC/1IADAAAAAEAAQQEAAH/XAAHQEBISFD/ZAAlAAFDcmVhdGVkIGJ5IE9wZW5KUEVHIHZlcnNpb24gMi41LjP/kAAKAAAAAAAhAAH/k8+0DAj8r8B8IUHzhAAGvwmn31//2Q=="
    let encoded = expect Base64.decode(Source)
    let samples = expect Jp2.decodeSubsampledComponents(encoded.toSlice(), 8, 6, 1)
    Swag.require(samples.count == 8 * 6)
    for y in 6_u64
    {
        let sy = Math.max(1_u64, (y + 1) / 2) - 1
        for x in 8_u64
        {
            let sx = Math.max(1_u64, (x + 1) / 2) - 1
            Swag.require(samples[(5 - y) * 8 + x] == 16 + 7 * sx + 19 * sy)
        }
    }

    var error: Swag.Error
    discard catch Jp2.decodeSubsampledComponents(encoded.toSlice(), 7, 6, 1) into error
    Swag.require(error.value() is Errors.InvalidFormatError)
    discard catch Jp2.decodeSubsampledComponents(encoded.toSlice(), 8, 6, 2) into error
    Swag.require(error.value() is Errors.UnsupportedFormatError)
}
