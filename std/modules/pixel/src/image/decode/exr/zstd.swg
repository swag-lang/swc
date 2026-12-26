#global #[Swag.StrictSafety]
//! Zstandard chunks of OpenEXR files.
//! The samples of all half channels come first, then the samples of 32-bit channels. Each group
//! stores the bytes of its samples in separate planes, optionally as differences along each row.
//
#global namespace Exr

using Core, Core.Errors, Core.Math

const ZstdCompression = 13_u8

// "zstd-exr" in file order. A chunk without this signature holds uncompressed samples.
const ZstdSignature   = 0x7278_652D_6474_737A_u64
const ZstdHeaderBytes = 24_u64
const ZstdDifferences = 1_u32

// Consecutive samples of one channel in one row.
struct SampleRun
{
    offset:      u64     // Position in the unpacked chunk.
    count:       u64
    sampleBytes: u64
}

// Lists the runs of a chunk whose rows interleave their channels, as the file stores them.
func listSampleRuns(planes: [..] const ChunkPlane, firstRow, rows: u64, runs: *Array!{SampleRun})
    where ends runs
{
    runs.clear()
    var offset: u64
    for row in firstRow until firstRow + rows
    {
        for ref plane in planes where row % plane.ySampling == 0
        {
            runs.add({offset, plane.width, plane.sampleBytes})
            offset += plane.width * plane.sampleBytes
        }
    }
}

private func restoreRun!{T}(source: [..] const u8, planeBytes: u64, target: [..] u8, count: u64, differences: bool)
{
    var previous: T
    for index in count
    {
        var value: T
        for byte in #sizeof(T)
        {
            value |= cast(T, source[byte * planeBytes + index]) << cast(u32, byte * 8)
        }

        if differences
        {
            value += #wrap previous
        }

        previous = value
        Math.writeLittleEndian(target, index * #sizeof(T), value)
    }
}

func decodeZstdSamples(packed: [..] const u8, expected: u64, runs: [..] const SampleRun, output: *Array!{u8}) fail
    where ends output.buffer
{
    if packed.count < ZstdHeaderBytes or Math.readLittleEndian!{u64}(packed, 0) != ZstdSignature
    {
        fail InvalidFormatError{"OpenEXR Zstandard chunk has no signature"}
    }

    let version = Math.readLittleEndian!{u32}(packed, 8)
    let flags   = Math.readLittleEndian!{u32}(packed, 12)
    if version < 1 or version > 2 or flags > (version == 2 ? ZstdDifferences : 0)
    {
        fail UnsupportedFormatError{"OpenEXR Zstandard chunk version is not supported"}
    }

    if Math.readLittleEndian!{u64}(packed, 16) != packed.count - ZstdHeaderBytes
    {
        fail InvalidFormatError{"OpenEXR Zstandard chunk has an invalid size"}
    }

    // Each group of samples starts with its size.
    let stream = try Compress.Zstd.decompress(packed[ZstdHeaderBytes until packed.count], expected + 16)
    var sizes: [2] u64
    for ref run in runs
    {
        sizes[run.sampleBytes / 4] += run.count * run.sampleBytes
    }

    if sizes[0] + sizes[1] != expected
    {
        fail InvalidFormatError{"OpenEXR Zstandard chunk has an invalid decoded size"}
    }

    output.grow(expected)
    output.count = expected
    var start: u64
    for size, group in sizes where size
    {
        if stream.count - start < 8 or
           Math.readLittleEndian!{u64}(stream.toSlice(), start) != size or
           stream.count - start - 8 < size
        {
            fail InvalidFormatError{"OpenEXR Zstandard samples are truncated"}
        }

        start += 8
        var column     = start
        let planeBytes = size / (group ? 4 : 2)
        for ref run in runs where run.sampleBytes / 4 == group
        {
            let source = stream.toSlice()[column to]
            let target = output.toSlice()[run.offset to]
            if group
            {
                restoreRun!{u32}(source, planeBytes, target, run.count, flags != 0)
            }
            else
            {
                restoreRun!{u16}(source, planeBytes, target, run.count, flags != 0)
            }

            column += run.count
        }

        start += size
    }

    if start != stream.count
    {
        fail InvalidFormatError{"OpenEXR Zstandard chunk has extra bytes"}
    }
}
