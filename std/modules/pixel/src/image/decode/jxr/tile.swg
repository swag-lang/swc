#global #[Swag.StrictSafety]

//! JPEG XR tile packet boundaries and quantizer inheritance.
#global namespace Jxr

using Swag, Core, Core.Errors

internal struct Quantization
{
    values:   [3] [16] [16] u8
    counts:   [3] u8
    inherits: [3] bool
}

internal func startTile(stream: *const StreamHeader, index: u64, input: *BitInput) fail
    where input.data keeps stream
    where input keeps stream.fileData
{
    let position = stream.offsets[index] + stream.tailBytes
    let end      = stream.packetEnds[index]

    deref input = BitInput{data: stream.fileData[position until end], bulk: true}
    if (try input.read(24)) != 1
    {
        fail InvalidFormatError{"missing JPEG XR tile packet marker"}
    }

    discard try input.read(8)
}

internal func readTileQuantizers(input: *BitInput, plane: *const PlaneHeader, band: u32, quant: *Quantization) fail
{
    quant.counts[band] = 1
    if plane.uniform[band]
    {
        quant.values[band][0] = plane.quant[band]
        return
    }

    if band and (try input.flag())
    {
        quant.inherits[band] = true
        quant.counts[band]   = quant.counts[band - 1]
        quant.values[band]   = quant.values[band - 1]
        return
    }

    let count = band ? (try input.read(4)) + 1 : 1_u32
    quant.counts[band] = cast(u8, count)
    for index in count
    {
        try readQuantizers(input, plane.channels, ref quant.values[band][index])
    }
}

internal func readQpIndex(input: *BitInput, count: u8)->u8 fail
{
    const Widths: [17] u32 = [0, 0, 1, 1, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 4, 4, 4]
    if count <= 1 or not (try input.flag())
    {
        return 0
    }

    let index = (try input.read(Widths[count])) + 1
    if index >= count
    {
        fail InvalidFormatError{"invalid JPEG XR macroblock quantizer index"}
    }

    return cast(u8, index)
}
