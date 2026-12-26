//! Zstandard compression for OpenEXR, the inverse of `decodeZstdSamples`.
//
#global namespace Exr
#global #[Swag.StrictSafety]

using Core, Core.Math

// Stores the samples of one channel width as byte planes of differences along each row.
private func splitRuns!{T}(source: [..] const u8, planes: [..] const ChunkPlane, rows: u64, output: *Array!{u8})
{
    var samples: u64
    for ref plane in planes where plane.sampleBytes == #sizeof(T)
    {
        samples += plane.width * rows
    }

    if not samples
    {
        return
    }

    let start = output.count
    output.resize(start + 8 + samples * #sizeof(T))
    Math.writeLittleEndian(output.toSlice(), start, samples * #sizeof(T))
    var target = output.toSlice()[start + 8 to]
    for row in rows
    {
        for ref plane in planes where plane.sampleBytes == #sizeof(T)
        {
            let input = source[plane.offset + row * plane.stride to]
            var previous: T
            for x in plane.width
            {
                let value      = Math.readLittleEndian!{T}(input, x * #sizeof(T))
                let difference = value - #wrap previous
                previous = value
                for byte in #sizeof(T)
                {
                    target[byte * samples + x] = cast(u8, (difference >> cast(u32, byte * 8)) & 0xFF)
                }
            }

            target = target[plane.width to]
        }
    }
}

func encodeZstdSamples(source: [..] const u8, planes: [..] const ChunkPlane, rows: u64)->Array!{u8}
    where result from nothing
{
    var stream: Array!{u8}
    splitRuns!{u16}(source, planes, rows, ref stream)
    splitRuns!{u32}(source, planes, rows, ref stream)
    let frame = Compress.Zstd.compress(stream.toSlice(), .Balanced)
    let header: [4] u64 = [
        Math.nativeToLittleEndian(ZstdSignature),
        Math.nativeToLittleEndian(2_u64 | (cast(u64, ZstdDifferences) << 32)),
        Math.nativeToLittleEndian(frame.count), 0]
    var result: #returntype
    result.resize(ZstdHeaderBytes)
    Slice.copy(result.toSlice(), Slice.asBytes(header)[until ZstdHeaderBytes])
    result.add(frame.toSlice())
    return result
}
