//! Reconstructs OpenEXR's 4 by 4 B44/B44A half-float blocks and stored float planes.
//! Perceptually linear channels go through the format's logarithmic table.
//
#global #[Swag.StrictSafety]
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
func b44Word(source: [..] const u8)->u32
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

    let source = packed[deref offset to]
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

    let block = packed[deref offset until deref offset + 14]
    let first = b44Word(block[2 until 5])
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
        let word = b44Word(block[2 + column * 3 until 5 + column * 3])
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

func decodeB44(packed: [..] const u8, expected: u64, planes: [..] const ChunkPlane, channels: [..] const Channel, toLinear: [..] const u16, output: *Array!{u8}) fail
    where ends output.buffer
{
    // A chunk encodes complete channel planes, one after the other.
    output.resize(expected)
    var packedOffset: u64
    for index in planes.count
    {
        let plane       = planes[index]
        let destination = output.toSlice()[plane.offset to]
        if plane.pixelType != HalfSamples
        {
            // Float and integer planes are stored as they are.
            let planeRowBytes = plane.width * 4
            let planeBytes    = planeRowBytes * plane.rows
            if planeBytes > packed.count - packedOffset
            {
                fail InvalidFormatError{"OpenEXR B44 float plane is truncated"}
            }

            for row in plane.rows
            {
                Slice.copy(destination[row * plane.stride until row * plane.stride + planeRowBytes], packed[packedOffset + row * planeRowBytes until packedOffset + (row + 1) * planeRowBytes])
            }

            packedOffset += planeBytes
            continue
        }

        let linear = channels[index].pLinear
        var y: u64
        while y < plane.rows
        {
            var x: u64
            while x < plane.width
            {
                var block = try readB44Block(packed, ref packedOffset)
                if linear
                {
                    for sample in block.count
                    {
                        block[sample] = toLinear[block[sample]]
                    }
                }

                let columns = Math.min(4_u64, plane.width - x)
                for row in Math.min(4_u64, plane.rows - y)
                {
                    let start = (y + row) * plane.stride + x * 2
                    if columns == 4
                    {
                        let target = destination[start until start + 8]
                        for column in 4_u64
                        {
                            Math.writeLittleEndian(target, column * 2, block[row * 4 + column])
                        }

                        continue
                    }

                    let target = destination[start until start + columns * 2]
                    for column in columns
                    {
                        Math.writeLittleEndian(target, column * 2, block[row * 4 + column])
                    }
                }

                x += 4
            }

            y += 4
        }
    }

    if packedOffset != packed.count
    {
        fail InvalidFormatError{"OpenEXR B44 chunk has extra bytes"}
    }
}
