//! Reconstructs OpenEXR's 4 by 4 B44/B44A half-float blocks and stored float planes.
//! Perceptually linear channels go through the format's logarithmic table.
//
#global namespace Exr

using Core, Core.Errors, Core.Math

const B44Compression  = 6_u8
const B44ACompression = 7_u8

#[Swag.Inline]
func isB44(compression: u8)->bool => compression == B44Compression or compression == B44ACompression

// B44 orders the half values by their signed numeric value before predicting differences.
#[Swag.Inline]
func b44Half(ordered: u16)->u16 => ordered & 0x8000 ? ordered & 0x7FFF : ~ordered

#[Swag.Inline]
func b44Word(source: [*] const u8)->u32
{
    return (cast(u32, source[0]) << 16) | (cast(u32, source[1]) << 8) | source[2]
}

#[Swag.Inline]
func b44Sample(previous: u16, word: u32, shift: u64, scale: s32)->u16
{
    let delta = cast(s32, (word >> shift) & 63) - 32
    return cast #wrap(u16, cast(s32, previous) + delta * scale)
}

// Maps the exponentially coded samples of a perceptually linear channel back to their values.
func buildB44LinearTable()->Array!{u16}
{
    const Infinity = 0x7C00_u64
    var result: #returntype
    result.resize(65536)
    Memory.clear(result.storage(), result.count * 2)
    for code in 1 until Infinity
    {
        let logarithm = Math.log(cast(f64, halfToFloat(cast(u16, code))))
        result[code] = floatToHalf(8 * cast(f32, logarithm))
    }

    // Both zeros stand for the logarithm of zero. Other negative codes have no value.
    result[0]      = 0xFC00
    result[0x8000] = 0xFC00
    return result
}

func readB44Block(packed: [..] const u8, offset: *u64)->[16] u16 fail
{
    let remaining = packed.count - deref offset
    if remaining < 3
    {
        fail InvalidFormatError{"OpenEXR B44 block is truncated"}
    }

    let source = packed.buffer + deref offset
    let pivot  = (cast(u16, source[0]) << 8) | source[1]
    var result: #returntype
    if source[2] == 0xFC
    {
        let value = b44Half(pivot)
        for sample in result.count
        {
            result[sample] = value
        }

        deref offset += 3
        return result
    }

    if remaining < 14
    {
        fail InvalidFormatError{"OpenEXR B44 block is truncated"}
    }

    let first = b44Word(source + 2)
    let shift = first >> 18
    if shift > 12
    {
        fail InvalidFormatError{"OpenEXR B44 block has an invalid shift"}
    }

    let scale = 1_s32 << shift
    result[0] = pivot

    // The first three differences run down the first column. Each other column
    // stores four differences from the samples immediately to its left.
    for row in 1 until 4_u64
    {
        result[row * 4] = b44Sample(result[(row - 1) * 4], first, (3 - row) * 6, scale)
    }

    for column in 1 until 4_u64
    {
        let word = b44Word(source + 2 + column * 3)
        for row in 4_u64
        {
            let index = row * 4 + column
            result[index] = b44Sample(result[index - 1], word, (3 - row) * 6, scale)
        }
    }

    for sample in result.count
    {
        result[sample] = b44Half(result[sample])
    }

    deref offset += 14
    return result
}

func decodeB44(packed: [..] const u8, expected, width, rows: u64, channels: [..] const Channel, toLinear: [..] const u16, output: *Array!{u8}) fail
{
    // A chunk encodes complete channel planes. Write each sample directly to the
    // scanline/channel layout expected by the existing pixel packing paths.
    output.grow(expected)
    output.count = expected
    let destination = output.storage()
    let rowBytes    = expected / rows
    var packedOffset, channelOffset: u64
    for channel in channels
    {
        if channel.pixelType == 1
        {
            var y: u64
            while y < rows
            {
                var x: u64
                while x < width
                {
                    var block = try readB44Block(packed, ref packedOffset)
                    if channel.pLinear
                    {
                        for sample in block.count
                        {
                            block[sample] = toLinear[block[sample]]
                        }
                    }

                    let columns = Math.min(4_u64, width - x)
                    for row in Math.min(4_u64, rows - y)
                    {
                        let target = cast([*] u16, destination + (y + row) * rowBytes + channelOffset + x * 2)
                        for column in columns
                        {
                            target[column] = Math.nativeToLittleEndian(block[row * 4 + column])
                        }
                    }

                    x += 4
                }

                y += 4
            }

            channelOffset += width * 2
        }
        else
        {
            let planeRowBytes = width * 4
            let planeBytes    = planeRowBytes * rows
            if planeBytes > packed.count - packedOffset
            {
                fail InvalidFormatError{"OpenEXR B44 float plane is truncated"}
            }

            for row in rows
            {
                Memory.copy(destination + row * rowBytes + channelOffset, packed.buffer + packedOffset + row * planeRowBytes, planeRowBytes)
            }

            packedOffset  += planeBytes
            channelOffset += planeRowBytes
        }
    }

    if packedOffset != packed.count
    {
        fail InvalidFormatError{"OpenEXR B44 chunk has extra bytes"}
    }
}
