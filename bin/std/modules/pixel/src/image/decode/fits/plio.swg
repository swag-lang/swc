//! Format: FITS PLIO_1 pixel-list tiles.
//! Role: Expands IRAF mask runs and their nonnegative 24-bit labels.

#global namespace Fits

using Swag, Core, Core.Errors

#[Swag.Inline]
private func plioValue!{Sample, NativeWords: bool}(value: u32, unsigned: bool)->Sample fail
{
    #static if Sample == u8
    {
        if value > U8.Max
        {
            fail InvalidFormatError{"FITS PLIO label exceeds the unsigned byte range"}
        }

        return cast(u8, value)
    }
    else if Sample == u16
    {
        let maximum = unsigned ? U16.Max : cast(u16, S16.Max)
        if value > maximum
        {
            fail InvalidFormatError{"FITS PLIO label exceeds the declared word range"}
        }

        let word = cast(u16, value)
        #static if NativeWords
        {
            return word
        }
        else
        {
            // PLIO stores the unsigned label even when FITS declares the signed wire convention.
            return Math.nativeToBigEndian(unsigned ? word ^ 0x8000_u16 : word)
        }
    }
    else if Sample == f32
    {
        return cast(f32, value)
    }
    else
    {
        return Math.nativeToBigEndian(value)
    }
}

#[Swag.Inline]
private func fillPlio!{Sample}(target: [*] Sample, count: u64, value: Sample)
{
    #static if Sample == u8
    {
        Memory.set(target, value, count)
    }
    else
    {
        if value == 0
        {
            Memory.clear(target, count * #sizeof(Sample))
        }
        else
        {
            for index in count
            {
                target[index] = value
            }
        }
    }
}

private func decodePlioWords!{Sample, NativeWords: bool}(target: [*] Sample, count: u64, packet: [..] const u8, unsigned: bool) fail
{
    if packet.count < 6
    {
        fail InvalidFormatError{"FITS PLIO line list is truncated"}
    }

    let words     = cast([*] const u16, packet.buffer)
    let signature = Math.bigEndianToNative(words[2])
    var first     = 3_u64
    var end       = cast(u64, signature)
    if signature & 0x8000 or not signature
    {
        if packet.count < 14 or signature != 0xFF9C
        {
            fail InvalidFormatError{"FITS PLIO line list header is invalid"}
        }

        first = Math.bigEndianToNative(words[1])
        let lower = Math.bigEndianToNative(words[3])
        let upper = Math.bigEndianToNative(words[4])
        if first < 7 or lower > S16.Max or upper > S16.Max
        {
            fail InvalidFormatError{"FITS PLIO extended line list length is invalid"}
        }

        end = (cast(u64, upper) << 15) | lower
    }

    if end < first or end > packet.count / 2
    {
        fail InvalidFormatError{"FITS PLIO line list exceeds its tile packet"}
    }

    let zero  = try plioValue!{Sample, NativeWords}(0, unsigned)
    var cursor: u64
    var label = 1_s32
    var word  = first
    while word < end and cursor < count
    {
        let command = Math.bigEndianToNative(words[word])
        let opcode  = command >> 12
        let n       = cast(u64, command & 4095)
        word += 1
        switch opcode
        {
        case 0, 4, 5:
            let run = Math.min(n, count - cursor)
            if run
            {
                let output = target + cursor
                if opcode == 4
                {
                    let value = try plioValue!{Sample, NativeWords}(cast(u32, label), unsigned)
                    fillPlio(output, run, value)
                }
                else
                {
                    fillPlio(output, run, zero)
                    if opcode == 5 and run == n
                    {
                        output[run - 1] = try plioValue!{Sample, NativeWords}(cast(u32, label), unsigned)
                    }
                }

                cursor += run
            }

        case 1:
            if word == end
            {
                fail InvalidFormatError{"FITS PLIO absolute label is truncated"}
            }

            let upper = Math.bigEndianToNative(words[word])
            if upper > 4095
            {
                fail InvalidFormatError{"FITS PLIO absolute label exceeds 24 bits"}
            }

            label = (cast(s32, upper) << 12) | cast(s32, n)
            word  += 1

        case 2, 3, 6, 7:
            let delta = cast(s32, n)
            label += opcode & 1 ? -delta : delta
            if label < 0 or label > 0xFF_FFFF
            {
                fail InvalidFormatError{"FITS PLIO label difference leaves the 24-bit range"}
            }

            if opcode >= 6
            {
                target[cursor] = try plioValue!{Sample, NativeWords}(cast(u32, label), unsigned)
                cursor         += 1
            }

        default:
            fail InvalidFormatError{"FITS PLIO instruction is invalid"}
        }
    }

    if cursor < count
    {
        // Unlisted trailing pixels are unmasked.
        fillPlio(target + cursor, count - cursor, zero)
    }
}

internal func nativePlioFloats(layout: *const Layout)->bool
{
    return layout.tile.compression == .Plio and
           layout.planes == 1 and
           layout.bitpix == 32 and
           layout.scale == 1 and
           layout.zero == 0 and
           not layout.hasBlank
}

internal func decodePlio(target: [*] u8, count: u64, packet: [..] const u8, wordBytes: u64, unsigned, nativeWords: bool, floatWords = false) fail
{
    switch wordBytes
    {
    case 1:
        try decodePlioWords!{u8, false}(target, count, packet, false)

    case 2:
        let words = cast([*] u16, target)
        if nativeWords
        {
            try decodePlioWords!{u16, true}(words, count, packet, true)
        }
        else
        {
            try decodePlioWords!{u16, false}(words, count, packet, unsigned)
        }

    default:
        if floatWords
        {
            try decodePlioWords!{f32, false}(cast([*] f32, target), count, packet, false)
        }
        else
        {
            try decodePlioWords!{u32, false}(cast([*] u32, target), count, packet, false)
        }
    }
}
