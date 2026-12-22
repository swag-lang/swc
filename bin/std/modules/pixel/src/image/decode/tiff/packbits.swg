//! Format: Tagged Image File Format (TIFF) decoder component.
//! Supported: PackBits literal and repeat packets, including direct bottom-up output.
//! Role: This file owns PackBits block expansion.
//
#global namespace Tiff

using Core, Core.Errors

// Decodes literal and repeated PackBits packets. For bottom-up output, packets
// that cross a source row are split between the corresponding destination rows.
private func unpackBitsRows!{REVERSE_ROWS: bool, SHORT_RUNS: bool}(dst: [*] u8, expected: u64, src, last: [*] const u8, rowBytes: u64) fail
{
    var remaining    = expected
    var row          = dst
    var rowRemaining = rowBytes
    var p            = src
    while remaining
    {
        if p >= last
        {
            fail InvalidFormatError{"invalid source buffer"}
        }

        let header = cast(s32, cast #bit(s8, p[0]))
        p += 1
        if header == -128
        {
            continue
        }

        let literal     = header >= 0
        let count       = cast(u64, (literal ? header + 1 : 1 - header))
        let sourceBytes = literal ? count : 1_u64
        if count > remaining or p + sourceBytes > last
        {
            fail InvalidFormatError{"invalid source buffer"}
        }

        #static if REVERSE_ROWS
        {
            var copied = 0_u64
            while copied < count
            {
                let size   = Math.min(count - copied, rowRemaining)
                let target = row + (rowBytes - rowRemaining)
                if literal
                {
                    Memory.copy(target, p + copied, size)
                }
                else
                {
                    Memory.set(target, p[0], size)
                }

                copied       += size
                remaining    -= size
                rowRemaining -= size
                if not rowRemaining and remaining
                {
                    row -= rowBytes
                    rowRemaining = rowBytes
                }
            }
        }
        else
        {
            if literal
            {
                Memory.copy(row, p, count)
            }
            else if SHORT_RUNS and count <= 8 and remaining >= 8
            {
                // Later packets overwrite the extra bytes inside this strip.
                deref cast(*u64, row) = cast(u64, p[0]) * 0x0101_0101_0101_0101_u64
            }
            else
            {
                Memory.set(row, p[0], count)
            }

            row       += count
            remaining -= count
        }

        p += sourceBytes
    }
}

func unpackBits(dst: [*] u8, expected: u64, src, last: [*] const u8, reverseRowBytes: u64 = 0) fail
{
    // Short repeats store two to eight output bytes in two source bytes.
    // Use the word fill when those packets could dominate the strip.
    let compressed = cast(u64, (last - src))
    if reverseRowBytes
    {
        try unpackBitsRows!{true, false}(dst, expected, src, last, reverseRowBytes)
    }
    else if compressed < expected and compressed >= expected / 4
    {
        try unpackBitsRows!{false, true}(dst, expected, src, last, expected)
    }
    else
    {
        try unpackBitsRows!{false, false}(dst, expected, src, last, expected)
    }
}
