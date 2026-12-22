//! Format: Apple ProRes (SMPTE RDD 36) decoder component.
//! Supported: Lossless alpha of eight or sixteen bits, reduced to eight.
//! Not supported: Keeping the low bits of sixteen-bit alpha, which no image a reader returns holds beside its colour.
//! Role: This file owns the alpha of one slice.
//
#global namespace ProRes
#global internal

using Core, Core.Errors

private const AlphaRows = 16_u64

// Decodes the alpha of a slice `width` samples wide into the 16 rows at `target`.
//
// Samples run from left to right and row by row. Each is coded as its difference to the previous
// one, and a count of repetitions follows every sequence of differences.
func readAlpha(bytes: [..] const u8, kind: AlphaKind, target: [*] u8, stride, width: u64) fail
{
    let isWide    = kind == .Bits16
    let fullBits  = isWide ? 16_u32 : 8_u32
    let smallBits = isWide ? 7_u32 : 4_u32
    let mask      = (1_s32 << fullBits) - 1
    let count     = width * AlphaRows
    var reader    = BitReader.create(bytes)
    var value     = mask
    var at        = 0_u64
    while at < count
    {
        while true
        {
            if reader.read(1)
            {
                value += cast(s32, reader.read(fullBits))
            }
            else
            {
                // The last bit is the sign of the size before it, which starts from one.
                let code = cast(s32, reader.read(smallBits))
                let size = (code + 2) >> 1
                value += code & 1 ? -size : size
            }

            value &= mask
            target[(at / width) * stride + at % width] = reduceAlpha(value, isWide)
            at    += 1
            if at == count or not reader.read(1)
            {
                break
            }
        }

        if at == count
        {
            break
        }

        var repeats = cast(u64, reader.read(4))
        if not repeats
        {
            repeats = reader.read(11)
        }

        // Every sequence consumes bits, so a truncated slice ends here.
        if reader.overran()
        {
            fail InvalidFormatError{"ProRes alpha is truncated"}
        }

        let sample = reduceAlpha(value, isWide)
        repeats = Math.min(repeats, count - at)
        while repeats
        {
            let column = at % width
            let length = Math.min(repeats, width - column)
            Memory.set(target + (at / width) * stride + column, sample, length)
            at      += length
            repeats -= length
        }
    }

    if reader.overran()
    {
        fail InvalidFormatError{"ProRes alpha is truncated"}
    }
}

// Scales sixteen bits to eight, so that both ends of the range are kept, rounding to nearest.
#[Swag.Inline]
private func reduceAlpha(value: s32, isWide: bool)->u8 => cast(u8, isWide ? (cast(u32, value) * 255 + 32_895) >> 16 : cast(u32, value))
