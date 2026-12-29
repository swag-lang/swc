#global internal
#global namespace Compress.Kraken
#global #[Swag.StrictSafety]

using Core.Errors

impl Reader
{
    mtd entropy(limit: u64, depth = 0_u32)->Array!{u8} fail
    {
        if depth > 3
        {
            fail InvalidFormatError{"too many nested Kraken streams"}
        }

        let tag = try .peek()
        let kind = (tag >> 4) & 7
        var size, encoded: u64
        if not kind
        {
            size = tag & 128 ? (try .big(2)) & 4095 : try .big(3)
            encoded = size
        }
        else if tag & 128
        {
            let bits = try .big(3)
            encoded = bits & 1023
            size = encoded + ((bits >> 10) & 1023) + 1
        }
        else
        {
            let bits = try .big(5)
            encoded = bits & 0x3FFFF
            size = ((bits >> 18) & 0x3FFFF) + 1
        }

        if size > limit or (kind and encoded >= size)
        {
            fail InvalidFormatError{"invalid Kraken entropy stream size"}
        }

        let data = try .take(encoded)
        var result: Array!{u8}
        result.resize(size)
        switch kind
        {
        case 0:
            try copyExact(result.toSlice(), data)
        case 2, 4:
            try decodeHuffman(result.toSlice(), data, kind == 4)
        case 3:
            try decodeRuns(result.toSlice(), data, depth)
        default:
            fail UnsupportedFormatError{"unsupported Kraken entropy coding"}
        }

        return #move result
    }
}

// Literals grow from the front while the control words consume the back.
private func decodeRuns(output: [..] u8, data: [..] const u8, depth: u32) fail
{
    if not data.count
    {
        fail InvalidFormatError{"empty Kraken run stream"}
    }

    if data.count == 1
    {
        for ref value in output
        {
            deref value = data[0]
        }

        return
    }

    if not data[0]
    {
        try expandRuns(output, data[1 to])
        return
    }

    let end = data.count
    var reader = Reader{bytes: data}
    var storage = try reader.entropy(262144, depth + 1)
    while reader.at < end
    {
        let command = try reader.big(1)
        storage.add(cast(u8, command))
    }

    try expandRuns(output, storage.toSlice())
}

private func expandRuns(output: [..] u8, source: [..] const u8) fail
{
    var first, at: u64
    var last = source.count
    var value = 0_u8
    while first < last
    {
        last -= 1
        let code = cast(u64, source[last])
        var copy, repeat: u64
        if not code or code >= 48
        {
            copy = 15 - (code & 15)
            repeat = code >> 4
        }
        else
        {
            if last == first
            {
                fail InvalidFormatError{"truncated Kraken run command"}
            }

            if code == 1
            {
                value = source[first]
                first += 1
                continue
            }

            last -= 1
            let word = code * 256 + source[last]
            if code >= 16
            {
                copy = word & 63
                repeat = (word - 4096) >> 6
            }
            else if code >= 9
            {
                repeat = (word - 2303) * 128
            }
            else
            {
                copy = (word - 511) * 64
            }
        }

        if copy > last - first or copy + repeat > output.count - at
        {
            fail InvalidFormatError{"invalid Kraken run size"}
        }

        try copyExact(output[at until at + copy], source[first until first + copy])
        at += copy
        first += copy
        for i in repeat
        {
            output[at + i] = value
        }

        at += repeat
    }

    if at != output.count
    {
        fail InvalidFormatError{"incomplete Kraken runs"}
    }
}
