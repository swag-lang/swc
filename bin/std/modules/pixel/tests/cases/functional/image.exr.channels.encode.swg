#global private

using Swag, Core, Core.Errors

func channelTestBytes(width, height, sampleBytes: u64, seed: u32)->Array!{u8}
{
    var result: #returntype
    for y in height
    {
        for x in width
        {
            // Values stay finite, and full floats keep their low mantissa bits.
            var value = cast(u32, 0x3C00_0000 + x * (4099 + seed) * 64 + y * 131 * 512 + seed)
            if sampleBytes == 2
            {
                value >>= 16
            }

            let bytes = cast([*] const u8, cast(*const void, ref value))
            for byte in sampleBytes
            {
                result.add(bytes[byte])
            }
        }
    }

    return result
}

const Methods: [7] Exr.Compression = [.None, .Rle, .Zips, .Zip, .Piz, .Pxr24, .Zstd]

// Channels of every type come back unchanged from several parts, with their windows.
#test
{
    for method in Methods
    {
        const Width  = 37_u64
        const Height = 41_u64
        let halves   = channelTestBytes(Width, Height, 2, 3)
        let floats   = channelTestBytes(Width, Height, 4, 5)
        let integers = channelTestBytes(Width, Height, 4, 70001)
        let small    = channelTestBytes(5, 3, 2, 9)
        const Display: Exr.Window = {0, 0, 63, 47}
        let first: [5] Exr.ChannelSource = [
            {"id",                                  .Uint,  integers.toSlice()},
            {"diffuse.R",                           .Half,  halves.toSlice()},
            {"diffuse.G",                           .Half,  halves.toSlice()},
            {"diffuse.B",                           .Half,  halves.toSlice()},
            {"a layer with a very long name.depth", .Float, floats.toSlice()}]
        let second: [1] Exr.ChannelSource = [{"Y", .Half, small.toSlice()}]
        let parts:  [2] Exr.PartSource    = [
            {"beauty", {{-4, 2, 32, 42}, Display},  first,  {compression: method}},
            {"mask",   {{60, 50, 64, 52}, Display}, second, {compression: .Zip}}]
        let encoded = expect Exr.encodeChannels(parts)
        let bytes   = encoded.toArray()
        let reader  = expect Exr.ChannelReader.decode(bytes.toSlice())
        Swag.require(reader.parts.count == 2)
        for ref part, index in reader.parts
        {
            Swag.require(part.name == parts[index].name and
                         part.windows == parts[index].windows and
                         not part.deep)
            Swag.require(part.channels.count == parts[index].channels.count)
            for ref channel in parts[index].channels
            {
                let names: [1] string = [channel.name]
                let read = expect reader.read(cast(u32, index), names)
                Swag.require(read[0].sampleType == channel.sampleType)
                Swag.require(method == .Pxr24 and channel.sampleType == .Float or Slice.equals(read[0].bytes.toSlice(), channel.bytes))
            }
        }

        // The three `diffuse` channels form one image.
        let images = expect ImageReader.decode("parts.exr", bytes.toSlice())
        Swag.require(images.info.frames.count == 4)

        // A file with a single part needs no part name.
        let single:  [1] Exr.PartSource = [{"", parts[0].windows, second, {compression: method}}]
        var outcome: Swag.Error
        discard catch Exr.encodeChannels(single) into outcome
        Swag.require(outcome.value() is BadParameterError)
        let alone: [1] Exr.PartSource = [{"", parts[1].windows, second, {compression: method}}]
        let image = expect Image.decode("single.exr", (expect Exr.encodeChannels(alone)).toArray().toSlice())
        assertImage(image, 5, 3, .GrayF16)
    }
}

// Large parts go through worker threads and keep the file order of their blocks.
#test
{
    let samples = channelTestBytes(640, 411, 4, 1)
    let channel: [1] Exr.ChannelSource = [{"Z", .Float, samples.toSlice()}]
    for method in Methods where method != .Pxr24
    {
        let part: [1] Exr.PartSource = [{"", {{0, 0, 639, 410}, {0, 0, 639, 410}}, channel, {compression: method}}]
        let encoded = expect Exr.encodeChannels(part)
        let reader  = expect Exr.ChannelReader.decode(encoded.toArray().toSlice())
        let read    = expect reader.read(0, ["Z"])
        Swag.require(Slice.equals(read[0].bytes.toSlice(), samples.toSlice()))
    }
}

func assertRefusedParts(parts: [..] const Exr.PartSource)
{
    var outcome: Swag.Error
    discard catch Exr.encodeChannels(parts) into outcome
    Swag.require(outcome.value() is BadParameterError)
}

// Files that no reader could index are refused.
#test
{
    const Bytes:   [8] u8      = [0, 0, 0, 0, 0, 0, 0, 0]
    const Unit:    Exr.Windows = {{0, 0, 1, 1}, {0, 0, 1, 1}}
    const Other:   Exr.Windows = {{0, 0, 1, 1}, {0, 0, 2, 1}}
    const Inverse: Exr.Windows = {{0, 0, -1, 1}, {0, 0, 1, 1}}
    let good:     [1] Exr.ChannelSource = [{"Y", .Half, Bytes}]
    let repeated: [2] Exr.ChannelSource = [{"Y", .Half, Bytes}, {"Y", .Half, Bytes}]
    let unnamed:  [1] Exr.ChannelSource = [{"", .Half, Bytes}]
    let short:    [1] Exr.ChannelSource = [{"Y", .Float, Bytes}]
    assertRefusedParts([])
    let cases: [5] Exr.PartSource = [{"a", Unit, []}, {"a", Unit, repeated}, {"a", Unit, unnamed}, {"a", Unit, short}, {"a", Inverse, good}]
    for index in cases.count
    {
        assertRefusedParts(cases[index until index + 1])
    }

    let pairs: [4] Exr.PartSource = [{"a", Unit, good}, {"a", Unit, good}, {"", Unit, good}, {"b", Other, good}]
    for other in 1_u64 until pairs.count
    {
        let pair: [2] Exr.PartSource = [pairs[0], pairs[other]]
        assertRefusedParts(pair)
    }
}
