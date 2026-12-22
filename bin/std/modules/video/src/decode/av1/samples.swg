//! Format: AV1 samples of both widths.
//! Role: Moves groups of samples between a plane and wider lanes, for bytes at eight bits and words above.
//
#global namespace Av1
#global internal

using Core, Core.Math

// Bytes only ever hold eight bits, so their limit is known without the depth.
#[Swag.Inline]
func maximumSample!{T}(bitDepth: u32)->s32 => T == u8 ? 255_s32 : (1_s32 << bitDepth) - 1

#[Swag.Inline]
func fillSamples!{T}(destination: [*] T, value: T, count: u32)
{
    #static if T == u8
    {
        Memory.set(destination, value, count)
    }
    else
    {
        for index in count
        {
            destination[index] = value
        }
    }
}

// Divides by a power of two, to the nearest and upwards from the middle.
#[Swag.Inline]
func roundShift(value: s32, shift: u32)->s32 => shift ? (value + (1_s32 << (shift - 1))) >> shift : value

// Divides by a power of two, to the nearest and away from zero from the middle.
#[Swag.Inline]
func roundShiftSymmetric(value: s64, shift: u32)->s64
{
    if not shift
    {
        return value
    }

    let half = 1_s64 << (shift - 1)
    return value < 0 ? -((half - value) >> shift) : (value + half) >> shift
}
