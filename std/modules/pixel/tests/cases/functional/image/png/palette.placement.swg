#global private

using Core, Core.Errors

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyPngPaletteKernel(device)
}

#test
{
    for entries in [2_u32, 3, 13, 253]
    {
        for adam7 in [false, true]
        {
            for alpha in [false, true]
            {
                let bytes = expect indexedPngFixture(47, 19, entries, alpha, adam7)
                let cpu = expect Image.decode("indexed.png", bytes.toSlice(), {palettePlacement: .Cpu})
                let auto = expect Image.decode("indexed.png", bytes.toSlice(), {palettePlacement: .Auto})
                let depth = entries <= 2 ? 1 : entries <= 4 ? 2 : entries <= 16 ? 4 : 8
                Swag.require(bytes[24] == depth and bytes[25] == 3)
                assertIndexedPng(ref auto, ref cpu)
                let probe = expect Image.decode("indexed.png", bytes.toSlice(), {palettePlacement: .Gpu, decodePixels: false})
                Swag.require(probe.width == cpu.width and probe.height == cpu.height and probe.pixels.count == 0)
            }
        }
    }
}

#test
{
    let encoded = expect indexedPngFixture(19, 3, 2, false, false)
    let bytes = encoded.toSlice()
    var offset = 8_u64
    while not Slice.equals(bytes[offset + 4 until offset + 8], cast([..] const u8, "PLTE"))
    {
        offset += 12 + Math.readBigEndian!{u32}(bytes, offset)
    }
    Swag.require(Math.readBigEndian!{u32}(bytes, offset) == 6)

    // Keep a valid one-entry palette and checksum so decoding reaches index validation.
    var truncated: Array!{u8}
    truncated.add(bytes[until offset])
    truncated.addBigEndian(3_u32)
    truncated.add(bytes[offset + 4 until offset + 11])
    truncated.addBigEndian(Hash.Crc32.compute(truncated.toSlice()[offset + 4 to]))
    truncated.add(bytes[offset + 18 to])

    for placement in [Swag.ComputePlacement.Cpu, .Auto, .Gpu]
    {
        var failure: Swag.Error
        discard catch Image.decode("indexed.png", truncated.toSlice(), {palettePlacement: placement}) into failure
        Swag.require(failure.value() is InvalidFormatError)
    }
}
