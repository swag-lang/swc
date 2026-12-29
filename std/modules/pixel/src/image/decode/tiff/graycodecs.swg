//! Format: Tagged Image File Format (TIFF) decoder component.
//! Supported: ThunderScan 4-bit and NeXT 2-bit grayscale rows.
//! Role: This file owns the two scanline codecs of early grayscale scanners and displays.
//
#global namespace Tiff
#global #[Swag.StrictSafety]

using Core, Core.Errors

const COMPRESSION_NEXT        = 32766
const COMPRESSION_THUNDERSCAN = 32809

// Packs four-bit samples and remembers the last one, from which the next deltas start.
private struct ThunderRow
{
    target:   [..] u8
    width, x: u64
    last:     u8
}

private impl ThunderRow
{
    mtd put(value: u8) fail
    {
        if .x >= .width
        {
            fail InvalidFormatError{"TIFF ThunderScan row has too many pixels"}
        }

        .last = value & 15
        if .x & 1
        {
            .target[.x / 2] |= .last
        }
        else
        {
            .target[.x / 2] = .last << 4
        }

        .x += 1
    }
}

// Decodes rows of four-bit samples: runs of the last sample, two- or three-bit deltas, or a sample.
func unpackThunderScan(target: [..] u8, source: [..] const u8, width, rows: u64) fail
{
    const PairDeltas:   [4] u8 = [0, 1, 0, 15]
    const TripleDeltas: [8] u8 = [0, 1, 2, 3, 0, 13, 14, 15]
    const SkipPair             = 2_u8
    const SkipTriple           = 4_u8
    let rowBytes = (width + 1) / 2
    var at: u64
    for y in rows
    {
        var row = ThunderRow{target[y * rowBytes until (y + 1) * rowBytes], width}
        while row.x < width
        {
            if at >= source.count
            {
                fail InvalidFormatError{"TIFF ThunderScan row is truncated"}
            }

            let code = source[at]
            at += 1
            switch code >> 6
            {
            case 0:
                for _ in code & 63
                {
                    try row.put(row.last)
                }

            case 1:
                for shift in [4_u8, 2, 0] where ((code >> shift) & 3) != SkipPair
                {
                    try row.put(row.last + PairDeltas[(code >> shift) & 3])
                }

            case 2:
                for shift in [3_u8, 0] where ((code >> shift) & 7) != SkipTriple
                {
                    try row.put(row.last + TripleDeltas[(code >> shift) & 7])
                }

            default:
                try row.put(code)
            }
        }
    }
}

// Decodes rows of two-bit samples: literal bytes, a literal span over white, or runs.
func unpackNext(target: [..] u8, source: [..] const u8, width, rows: u64) fail
{
    const LiteralRow  = 0x00_u8
    const LiteralSpan = 0x40_u8
    let rowBytes = (width + 3) / 4
    var input    = source
    for y in rows
    {
        // Rows without data stay white.
        let row = target[y * rowBytes until (y + 1) * rowBytes]
        Slice.fill(row, 0xFF)
        if not input.count
        {
            continue
        }

        let first = input[0]
        if first == LiteralRow or first == LiteralSpan
        {
            var offset: u64
            var count  = rowBytes
            var header = 1_u64
            if first == LiteralSpan and input.count >= 5
            {
                offset = (cast(u64, input[1]) << 8) | input[2]
                count  = (cast(u64, input[3]) << 8) | input[4]
                header = 5
            }

            if (first == LiteralSpan and header == 1) or
               offset + count > rowBytes or
               input.count < header + count
            {
                fail InvalidFormatError{"TIFF NeXT row is truncated or exceeds its width"}
            }

            Slice.copy(row[offset until offset + count], input[header until header + count])
            input = input[header + count until]
            continue
        }

        var x:  u64
        var at: u64
        while x < width
        {
            if at >= input.count
            {
                fail InvalidFormatError{"TIFF NeXT row is truncated"}
            }

            // The last run can go past the edge.
            let code  = input[at]
            let count = Math.min(cast(u64, code & 63), width - x)
            for i in count
            {
                let shift = cast(u32, 6 - ((x + i) & 3) * 2)
                row[(x + i) / 4] = (row[(x + i) / 4] & ~(3_u8 << shift)) | ((code >> 6) << shift)
            }

            x  += count
            at += 1
        }

        input = input[at until]
    }
}
