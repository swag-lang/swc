//! Restores OpenEXR PXR24 byte planes for unit-sampled HALF and FLOAT channels.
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

func decodePxr24(packed: [..] const u8, expected, width, rows: u64, channels: [..] const Channel, scratch: *ScanlineScratch) fail
{
    var encodedPixelBytes: u64
    for channel in channels
    {
        encodedPixelBytes += channel.pixelType == 1 ? 2 : 3
    }

    let encodedBytes = encodedPixelBytes * width * rows
    scratch.unpacked.clear()
    try scratch.zlib.decompress(ref scratch.unpacked, packed, encodedBytes, maxOutputSize: encodedBytes)
    if scratch.unpacked.count != encodedBytes
    {
        fail InvalidFormatError{"OpenEXR PXR24 chunk has an invalid decoded size"}
    }

    scratch.reordered.grow(expected)
    scratch.reordered.count = expected
    var planes   = scratch.unpacked.storage()
    let rowBytes = expected / rows
    for row in rows
    {
        var output = scratch.reordered.storage() + row * rowBytes
        for channel in channels
        {
            // Prediction restarts in each row and channel.
            if channel.pixelType == 1
            {
                restorePxr24Half(planes, output, width)
                planes += width * 2
                output += width * 2
            }
            else
            {
                restorePxr24Float(planes, output, width)
                planes += width * 3
                output += width * 4
            }
        }
    }
}
