//! Restores OpenEXR PXR24 byte planes for HALF, FLOAT and UINT channels.
//
#global namespace Exr

using Core, Core.Errors, Core.Math

const Pxr24Compression = 5_u8

func restorePxr24Half(planes: [*] const u8, output: [*] u8, width: u64)
{
    let low = planes + width
    var value: u16
    for column in width
    {
        let delta = (cast(u16, planes[column]) << 8) | low[column]
        value = cast #wrap(u16, cast(u32, value) + delta)
        cast([*] u16, output)[column] = Math.nativeToLittleEndian(value)
    }
}

func restorePxr24Float(planes: [*] const u8, output: [*] u8, width: u64)
{
    let middle = planes + width
    let low    = middle + width
    var value: u32
    for column in width
    {
        // The low eight bits of each FLOAT were discarded before differencing.
        let delta = (cast(u32, planes[column]) << 24) |
                    (cast(u32, middle[column]) << 16) |
                    (cast(u32, low[column]) << 8)
        value = cast #wrap(u32, cast(u64, value) + delta)
        let sample = Math.nativeToLittleEndian(value)
        Memory.copy(output + column * 4, ref sample, 4)
    }
}

func restorePxr24Integer(planes: [*] const u8, output: [*] u8, width: u64)
{
    var value: u32
    for column in width
    {
        var delta: u32
        for byte in 4_u64
        {
            delta = (delta << 8) | planes[byte * width + column]
        }

        value = cast #wrap(u32, cast(u64, value) + delta)
        let sample = Math.nativeToLittleEndian(value)
        Memory.copy(output + column * 4, ref sample, 4)
    }
}

func decodePxr24(packed: [..] const u8, expected, firstRow, rows: u64, planes: [..] const ChunkPlane, scratch: *ScanlineScratch) fail
    where scratch.zlib keeps packed
{
    // Only FLOAT samples drop their lowest byte.
    var encodedBytes = expected
    for ref plane in planes where plane.pixelType == FloatSamples
    {
        encodedBytes -= plane.width * plane.rows
    }

    scratch.unpacked.clear()
    try scratch.zlib.decompress(ref scratch.unpacked, packed, encodedBytes, maxOutputSize: encodedBytes)
    if scratch.unpacked.count != encodedBytes
    {
        fail InvalidFormatError{"OpenEXR PXR24 chunk has an invalid decoded size"}
    }

    scratch.reordered.grow(expected)
    scratch.reordered.count = expected
    var source = scratch.unpacked.storage()
    for row in firstRow until firstRow + rows
    {
        for ref plane in planes where row % plane.ySampling == 0
        {
            // Prediction restarts in each row and channel.
            let output = scratch.reordered.storage() + plane.offset + (row / plane.ySampling - plane.firstRow) * plane.stride
            switch plane.pixelType
            {
            case HalfSamples:
                restorePxr24Half(source, output, plane.width)
                source += plane.width * 2

            case FloatSamples:
                restorePxr24Float(source, output, plane.width)
                source += plane.width * 3

            default:
                restorePxr24Integer(source, output, plane.width)
                source += plane.width * 4
            }
        }
    }
}
