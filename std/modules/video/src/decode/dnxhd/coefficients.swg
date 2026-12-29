#global #[Swag.StrictSafety]
//! Format: Avid DNxHD and DNxHR (VC-3, SMPTE ST 2019-1) decoder component.
//! Supported: The variable-length codes of the coefficients of one block, and inverse quantization.
//! Not supported: The lossless codes of the alpha channel of compression identifier 1270.
//! Role: This file owns the code books in the form they are searched in, and the coefficients.
//
#global namespace Dnxhd
#global internal

using Core, Core.Errors

// The scan of a block, ST 2019-1 figure 50, from the position in the code to the place where the
// transform takes the coefficient: rows and columns are exchanged.
private const Scan: [64] u8 = [
    0, 8, 1, 2, 9, 16, 24, 17, 10, 3, 4, 11, 18, 25, 32, 40,
    33, 26, 19, 12, 5, 6, 13, 20, 27, 34, 41, 48, 56, 49, 42, 35,
    28, 21, 14, 7, 15, 22, 29, 36, 43, 50, 57, 58, 51, 44, 37, 30,
    23, 31, 38, 45, 52, 59, 60, 53, 46, 39, 47, 54, 61, 62, 55, 63]

// Codes up to this long are found with one access.
private const DirectBits = 10_u32

// What the direct table holds for a longer code.
private const LongCode = 0xFFFF_u16

struct CodeEntry
{
    value: u16
    size:  u16
}

// One code table in the form the decoder searches.
struct CodeBook
{
    direct: [1 << DirectBits] CodeEntry
    limits: [17] u32     // First 16-bit window past the codes of every length.
    shifts: [17] s32     // Added to a code of every length to give the index of its value.
    values: [..] const u16 = []
}

impl CodeBook
{
    mtd build(table: *const CodeTable)
        where .values keeps table
    {
        .values = table.values
        var code  = 0_u32
        var index = 0_u32
        for size in 1_u32 to 16
        {
            let count = cast(u32, table.counts[size - 1])
            .shifts[size] = cast(s32, index) - cast(s32, code)
            if size <= DirectBits
            {
                for offset in count
                {
                    let first = (code + offset) << (DirectBits - size)
                    for slot in 1_u32 << (DirectBits - size)
                    {
                        .direct[first + slot] = {table.values[index + offset], cast(u16, size)}
                    }
                }
            }

            code          += count
            index         += count
            .limits[size] = code << (16 - size)
            code          <<= 1
        }

        for ref entry in .direct where not entry.size
        {
            entry.value = LongCode
        }
    }

    // Decodes the code at the top of `window`. The tables give a value to every bit pattern.
    #[Swag.Inline]
    mtd const find(window: u64)->CodeEntry
    {
        let entry = .direct[window >> (64 - DirectBits)]
        if entry.size
        {
            return entry
        }

        let bits = cast(u32, window >> 48)
        var size = DirectBits + 1
        while size < 16 and bits >= .limits[size]
        {
            size += 1
        }

        let code = cast(s32, bits >> (16 - size))
        return {.values[code + .shifts[size]], cast(u16, size)}
    }
}

// What the blocks of a frame are read with, for its compression identifier.
struct BlockReader
{
    amplitudes:  CodeBook
    runs:        CodeBook
    differences: CodeBook
    weights:     [128] u32     // Of the luma then the chroma blocks, in the order of the scan.
    divisor:     u32           // As a shift.
    indexBits:   u32
    lowest:      s32
    highest:     s32
    identity:    u32
}

impl BlockReader
{
    mtd prepare(header: *const FrameHeader)
    {
        if .identity == header.identity
        {
            return
        }

        let profile = ref header.profile
        .identity = header.identity
        .amplitudes.build(ref AmplitudeTables[profile.codebook])
        .runs.build(ref RunTables[profile.codebook])
        .differences.build(ref DifferenceTables[profile.codebook])
        .divisor   = profile.divisor
        .indexBits = profile.isDeep ? 6 : 4
        .highest   = profile.isDeep ? 4095 : 1023
        .lowest    = -.highest - 1
        for kind in 2_u64
        {
            for index in 64_u64
            {
                let target = cast(u64, Scan[index])
                .weights[kind * 64 + index] = Weights[profile.weights - 1, kind, (target >> 3) | ((target & 7) << 3)]
            }
        }
    }

    // Decodes one block into `block`, which is zero. `previous` is the first coefficient of the
    // last block of the same component, and `scale` that of the macroblock.
    mtd const read(bits: *ProRes.BitReader, block: *[64] s16, kind: u64, scale: u32, previous: *s32) fail
    {
        var window = bits.window()
        let size   = .differences.find(window)
        window      <<= size.size
        bits.bitPos += size.size
        if size.value
        {
            // The upper half of the numbers of that size stands for the positive differences.
            let count = cast(u32, size.value)
            let bias  = window >> 63 ? 0_s32 : 1 - (1_s32 << count)
            deref previous += cast(s32, window >> (64 - count)) + bias
            bits.bitPos    += count
        }

        (deref block)[0] = cast(s16, Math.clamp(deref previous, .lowest, .highest))

        let weights  = .weights[kind * 64 until kind * 64 + 64]
        let half     = 1_u32 << (.divisor - 1)
        var position = 1_u32
        for
        {
            // One window holds an amplitude, its sign, its index and its run.
            window = bits.window()
            let entry = .amplitudes.find(window)
            var used  = cast(u32, entry.size)
            var level = cast(u32, entry.value & 0x7F)
            if not level
            {
                bits.bitPos += used
                break
            }

            let sign = cast(s32, (window << used) >> 63)
            used += 1
            if entry.value & 0x100
            {
                level += cast(u32, (window << used) >> (64 - .indexBits)) << 6
                used  += .indexBits
            }

            if entry.value & 0x80
            {
                let run = .runs.find(window << used)
                position += run.value
                used     += run.size
            }

            bits.bitPos += used
            if position > 63
            {
                fail InvalidFormatError{"DNxHD block holds an invalid run"}
            }

            // Formula 10.1 of ST 2019-1.
            let factor    = weights[position] * scale
            let rounding  = factor != 1_u32 << .divisor ? (factor >> 1) + half : factor >> 1
            let magnitude = cast(s32, (level * factor + rounding) >> .divisor)
            let value     = Math.min((magnitude ^ -sign) + sign, .highest)
            (deref block)[Scan[position]] = cast(s16, Math.max(value, .lowest))
            position += 1
        }
    }
}
