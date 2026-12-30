#global internal
#global namespace Compress.Kraken
#global #[Swag.StrictSafety]

using Core.Errors

impl Bits
{
    mtd distance(code, scale, low: u64)->u64 fail
    {
        if scale
        {
            let width = code >> 3
            if width > 26
            {
                fail InvalidFormatError{"invalid Kraken distance width"}
            }

            let base = (8 + (code & 7)) << width
            return (base + (try .read(width)) - 8) * scale + low
        }

        if code < 240
        {
            let high = try .leadingOne(4 + (code >> 4))
            return high * 16 + (code & 15) - 248
        }

        let high = try .leadingOne(code - 236)
        return 8322816 + high * 4096 + (try .read(12))
    }
}

private struct Runs
{
    offsets: Array!{u64}
    lengths: Array!{u64}
    next:    u64
}

private impl Runs
{
    mtd unpack(source: *Reader, commands, size: u64) fail
    {
        let marker = try source.peek()
        var scale  = 0_u64
        if marker >= 128
        {
            scale     = marker - 127
            source.at += 1
        }

        let packed = try source.entropy(commands)
        var low: Array!{u8}
        if scale > 1
        {
            low = try source.entropy(packed.count)
            if low.count != packed.count
            {
                fail InvalidFormatError{"invalid Kraken scaled distance count"}
            }
        }

        let sizes   = try source.entropy(size / 4)
        let tail    = source.bytes[source.at to]
        var streams = [Bits{bytes: tail}, Bits{bytes: tail, reverse: true}]
        let width   = try streams[1].zeros(9)
        let count   = (try streams[1].leadingOne(width)) - 1
        if count > 512
        {
            fail InvalidFormatError{"too many Kraken run extensions"}
        }

        .offsets.reserve(packed.count)
        for value, i in packed
        {
            let suffix = scale > 1 ? low[i] : 0_u8
            .offsets.add(try streams[i & 1].distance(value, scale, suffix))
        }

        var extra = 0_u64
        .lengths.reserve(sizes.count)
        for value in sizes
        {
            var length = cast(u64, value) + 3
            if value == 255
            {
                let stream = ref streams[extra & 1]
                let prefix = try stream.zeros(12)
                length += (try stream.leadingOne(prefix + 6)) - 64
                extra  += 1
            }

            .lengths.add(length)
        }

        if extra != count or streams[0].consumed() + streams[1].consumed() != tail.count
        {
            fail InvalidFormatError{"invalid Kraken extension stream"}
        }
    }

    mtd length()->u64 fail
    {
        if .next >= .lengths.count
        {
            fail InvalidFormatError{"missing Kraken run length"}
        }

        .next += 1
        return .lengths[.next - 1]
    }
}

private func literals(output: [..] u8, at, distance: u64, input: [..] const u8, delta: bool)
{
    for value, i in input
    {
        let prior = delta ? output[at + i - distance] : 0_u8
        output[at + i] = cast #wrap(u8, cast(u32, prior) + value)
    }
}

impl Reader
{
    mtd expand(output: [..] u8, start: u64, delta: bool) fail
    {
        var at   = start
        let size = output.count - start
        if not start
        {
            if size < 8
            {
                fail InvalidFormatError{"short Kraken literal prefix"}
            }

            try copyExact(output[until 8], try .take(8))
            at = 8
        }

        if (try .peek()) & 128
        {
            fail UnsupportedFormatError{"unsupported Kraken extension layout"}
        }

        let data     = try .entropy(size)
        var plain    = Reader{bytes: data.toSlice()}
        let commands = try .entropy(size)
        var runs: Runs
        try runs.unpack(me, commands.count, size)
        var history = [8_u64, 8, 8, 0]
        var offset  = 0_u64
        for command in commands
        {
            let code   = cast(u64, command)
            let prefix = (code & 3) == 3 ? try runs.length() : code & 3
            if prefix > output.count - at
            {
                fail InvalidFormatError{"Kraken literals exceed the chunk"}
            }

            literals(output, at, history[0], try plain.take(prefix), delta)
            at += prefix

            // The first three slots are recent matches, ordered by last use.
            var slot = code >> 6
            if slot == 3
            {
                if offset >= runs.offsets.count
                {
                    fail InvalidFormatError{"missing Kraken distance"}
                }

                history[3] = runs.offsets[offset]
                offset     += 1
            }

            let distance = history[slot]
            while slot
            {
                history[slot] = history[slot - 1]
                slot -= 1
            }

            history[0] = distance
            let field = (code >> 2) & 15
            let n     = field == 15 ? (try runs.length()) + 14 : field + 2
            if not distance or distance > at or n > output.count - at
            {
                fail InvalidFormatError{"invalid Kraken match range"}
            }

            copyLzMatch(output, at, distance, n)
            at += n
        }

        if offset != runs.offsets.count or
           runs.next != runs.lengths.count or
           data.count - plain.at != output.count - at
        {
            fail InvalidFormatError{"unused Kraken runs"}
        }

        literals(output, at, history[0], data.toSlice()[plain.at to], delta)
    }
}
