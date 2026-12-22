#global private

using Swag, Core, Core.Errors

// libOpenEXR wrote the JPEG 2000 fixtures of this file and decoded each one into a lossless ZIP
// reference. `*-early-reference.exr` is what it reads once the chunk carries the older header.

func readEveryChannel(reader: *const Exr.ChannelReader, level: u32)->Array!{Exr.Samples}
{
    var names: Array!{string}
    for ref channel in reader.parts[0].channels
    {
        names.add(channel.name.toString())
    }

    return expect reader.read(0, names.toSlice(), level)
}

// Lossy samples may differ by the rounding of single-precision transforms, which weighs most on
// the samples closest to zero.
func requireClose(actual, expected: Exr.Samples)
{
    const Tolerance = 1e-3
    let floats    = actual.floats()
    let reference = expected.floats()
    Swag.require(floats.count == reference.count and floats.count != 0)
    for value, index in floats
    {
        Swag.require(Math.abs(value - reference[index]) <= Tolerance * Math.max(1.0, Math.abs(reference[index])))
    }
}

func requireSame(actual, expected: Exr.Samples)
{
    Swag.require(actual.sampleType == expected.sampleType)
    Swag.require(actual.width == expected.width and actual.height == expected.height)
    Swag.require(Slice.equals(actual.bytes.toSlice(), expected.bytes.toSlice()))
}

// Reversible chunks hold half, float and integer channels exactly, in tiles of every mipmap level
// and in scanlines whose channels have different sampling.
#test
{
    for name in ["exr-htj2k-mipmap", "exr-htj2k-subsampled"]
    {
        let reader    = expect Exr.ChannelReader.load(getTestFixturePath(Format.toString("%.exr", name)))
        let reference = expect Exr.ChannelReader.load(getTestFixturePath(Format.toString("%-reference.exr", name)))
        for level in reader.parts[0].levels.count
        {
            let actual   = readEveryChannel(ref reader, cast(u32, level))
            let expected = readEveryChannel(ref reference, cast(u32, level))
            Swag.require(actual.count == expected.count)
            for index in actual.count
            {
                requireSame(actual[index], expected[index])
            }
        }
    }
}

// Lossy chunks round only the RGB channels.
#test
{
    var bytes = expect File.readAllBytes(getTestFixturePath("exr-lj2k-mixed.exr"))
    for name in ["exr-lj2k-mixed", "exr-lj2k-early"]
    {
        let reader    = expect Exr.ChannelReader.decode(bytes.toSlice())
        let reference = expect Exr.ChannelReader.load(getTestFixturePath(Format.toString("%-reference.exr", name)))
        let actual    = readEveryChannel(ref reader, 0)
        let expected  = readEveryChannel(ref reference, 0)
        Swag.require(actual.count == 5)
        for ref channel, index in reader.parts[0].channels
        {
            if channel.name == "R" or channel.name == "G" or channel.name == "B"
            {
                requireClose(actual[index], expected[index])
            }
            else
            {
                requireSame(actual[index], expected[index])
            }
        }

        // The older header applies a fixed curve after the codestream.
        for index in bytes.count - 4
        {
            if bytes[index] == 'H' and
               bytes[index + 1] == 'L' and
               not bytes[index + 2] and
               not bytes[index + 3]
            {
                bytes[index + 1] = 'T'
            }
        }
    }
}

// A damaged chunk is refused.
#test
{
    const ChunkHeaderBytes = 8_u64
    let source = expect File.readAllBytes(getTestFixturePath("exr-lj2k-mixed.exr"))
    var chunk: u64
    while not (source[chunk] == 'H' and source[chunk + 1] == 'L' and not source[chunk + 2])
    {
        chunk += 1
    }

    Swag.require(chunk > ChunkHeaderBytes)

    // The magic number, the table size, the channel count, a repeated channel, and the first marker.
    for offset in [0_u64, 2, 7, 9, 18]
    {
        var bytes = source
        bytes[chunk + offset] ^= 1
        var error: Swag.Error
        discard catch Image.decode("damaged.exr", bytes.toSlice()) into error
        Swag.require(error.value() is InvalidFormatError)
    }
}
