//! Format: Limited Error Raster Compression (LERC) decoder component.
//! Role: This file restores the lossless floating-point coding of version 6.
//
#global #[Swag.StrictSafety]
#global namespace Lerc

using Core, Core.Errors

private const PredictNothing = 0
private const PredictRow     = 1
private const PredictBoth    = 2

// Expands the coded bytes of one plane.
private func readPlane(source: [..] const u8, output: [..] u8) fail
{
    let count = output.count
    const Huffman   = 0
    const Repeated  = 1
    const Stored    = 2
    const PackedRun = 3
    var reader = Reader{source, 0}
    switch try reader.read!{u8}()
    {
    case Huffman:
        const PackingVersion = 5
        var codes: Codebook
        try codes.read(ref reader, PackingVersion)
        try codes.decode(ref reader, output)

    case Repeated:
        Slice.fill(output, try reader.read!{u8}())

    case Stored:
        Slice.copy(output, try reader.take(count))

    case PackedRun:
        var at: u64
        while at < count
        {
            const LastLiteral = 127_u64
            let control = cast(u64, try reader.read!{u8}())
            let literal = control <= LastLiteral
            let length  = literal ? control + 1 : control - LastLiteral + 1
            if length > count - at
            {
                fail InvalidFormatError{"LERC packed bytes exceed their plane"}
            }

            if literal
            {
                Slice.copy(output[at until at + length], try reader.take(length))
            }
            else
            {
                Slice.fill(output[at until at + length], try reader.read!{u8}())
            }

            at += length
        }

    default:
        fail InvalidFormatError{"LERC byte plane has an unknown coding"}
    }
}

// Adds the exponent and the mantissa separately.
#[Swag.Inline]
private func addParts!{T}(left, right, mantissa: T)->T
{
    return ((left + #wrap right) & mantissa) | ((left & ~mantissa) + #wrap (right & ~mantissa))
}

private func restorePrediction!{T, Word}(values: [..] T, width, height: u64, predictor: u32, mantissa: Word)
{
    if predictor == PredictBoth
    {
        for i in width until width * height
        {
            values[i] = cast #bit(T, addParts(cast #bit(Word, values[i]), cast #bit(Word, values[i - width]), mantissa))
        }
    }

    if predictor != PredictNothing
    {
        for y in height
        {
            let row      = values[y * width until (y + 1) * width]
            var previous = cast #bit(Word, row[0])
            for x in 1 until width
            {
                previous = addParts(cast #bit(Word, row[x]), previous, mantissa)
                row[x]   = cast #bit(T, previous)
            }
        }
    }
}

// Reads the byte planes of `width` by `height` values and assembles them in `output`.
func readFloats!{T}(reader: *Reader, output: [..] T, width, height: u64) fail
{
    const Bytes = #sizeof(T)
    let count     = width * height
    let predictor = cast(u32, try reader.read!{u8}())
    if predictor > PredictBoth
    {
        fail InvalidFormatError{"LERC floating-point predictor is unknown"}
    }

    var plane: Array!{u8}
    plane.resizeUninitialized(count)
    let bytes = plane.toSlice()
    let words = Slice.asMutableBytes(output)
    var seen  = 0_u32
    for Bytes
    {
        const MaxLevel = 5
        let index = cast(u64, try reader.read!{u8}())
        let level = cast(u64, try reader.read!{u8}())
        let size  = try reader.read!{u32}()
        if index >= Bytes or level > MaxLevel or (seen & (1_u32 << cast(u32, index)))
        {
            fail InvalidFormatError{"LERC byte plane is invalid"}
        }

        seen |= 1_u32 << cast(u32, index)
        try readPlane(try reader.take(size), bytes)

        // Each level of differences starts one byte later than the previous one.
        var start = level
        while start
        {
            for i in start until count
            {
                bytes[i] += #wrap bytes[i - 1]
            }

            start -= 1
        }

        for i in count
        {
            words[i * Bytes + index] = bytes[i]
        }
    }

    #static if Bytes == 4
    {
        // The exponent precedes the sign in the coded words.
        const Mantissa = 0x7F_FFFF_u32
        const Sign     = 0x80_0000_u32
        restorePrediction(output, width, height, predictor, Mantissa)
        for ref slot in output
        {
            let value = cast #bit(u32, deref slot)
            deref slot = cast #bit(T, (value & Mantissa) | ((value >> 24) << 23) | ((value & Sign) << 8))
        }
    }
    else
    {
        const Mantissa = 0xF_FFFF_FFFF_FFFF_u64
        restorePrediction(output, width, height, predictor, Mantissa)
    }
}
