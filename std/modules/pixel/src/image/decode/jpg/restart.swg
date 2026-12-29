//! Format: JPEG.
//! Role: This file finds the independent restart intervals of large sequential scans.

#global namespace Jpg
#global #[Swag.StrictSafety]

using Swag, Core, Core.Math

// One span of MCU rows that starts after a restart marker.
internal struct RestartChunk
{
    entropyOffset, firstMcuRow, lastMcuRow, nextMarker: s32
}

private func gcd(a, b: s32)->s32
{
    var left  = a
    var right = b
    while right
    {
        let remainder = left % right
        left  = right
        right = remainder
    }

    return left
}

impl Decoder
{
    // One restart interval can straddle rows. The smallest independently
    // decodable row span is the first common multiple of both boundaries.
    mtd restartPlan(bytes: [..] const u8, lanes: s32)->Array!{RestartChunk}
    {
        let quantum = .restartInterval / gcd(.restartInterval, .mcusPerRow)
        let units   = (.mcusPerCol + quantum - 1) / quantum
        let rows    = ((units + lanes - 1) / lanes) * quantum
        if rows >= .mcusPerCol or .entropyStart < 0
        {
            return {}
        }

        let restartCount = (.mcusPerRow * .mcusPerCol - 1) / .restartInterval
        let restartStep  = rows * .mcusPerRow / .restartInterval
        var position     = cast(u64, .entropyStart)
        var seen         = 0
        var result: #returntype
        result.add({.entropyStart, 0, rows, 0})
        while position < bytes.count
        {
            let at = Slice.findLinear(bytes[position to], 0xFF_u8)
            if at == U64.Max
            {
                return {}
            }

            position += at + 1
            while position < bytes.count and bytes[position] == 0xFF
            {
                position += 1
            }

            if position == bytes.count
            {
                return {}
            }

            let marker = bytes[position]
            position += 1
            if marker == 0
            {
                continue
            }

            if marker == 0xD9
            {
                return seen == restartCount ? #move result : Array!{RestartChunk}{}
            }

            if marker != 0xD0 + cast(u8, seen & 7) or seen == restartCount
            {
                return {}
            }

            seen += 1
            if seen % restartStep == 0
            {
                let first = result.count * cast(u64, rows)
                result.add({cast(s32, position), cast(s32, first), Math.min(cast(s32, first) + rows, .mcusPerCol), seen & 7})
            }
        }

        return {}
    }
}
