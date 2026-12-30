#global #[Swag.StrictSafety]
#global namespace Dts

using Core

// Reads the big-endian fields of a DTS-HD extension substream. A read past the end gives zero bits
// and marks the reader.
struct ExtensionReader
{
    data:    [..] const u8
    bit:     u64     // Position of the next bit.
    overrun: bool
}

impl ExtensionReader
{
    // Returns the next bits at the top of the word. At least 57 of them are bits of the stream.
    #[Swag.Inline]
    mtd const peek()->u64
    {
        let byte = .bit >> 3
        if byte + 8 <= .data.count
        {
            return Math.readBigEndian!{u64}(.data, byte) << cast(u32, .bit & 7)
        }

        var word: u64
        for index in 8_u32
        {
            word = (word << 8) | (byte + index < .data.count ? .data[byte + index] : 0)
        }

        return word << cast(u32, .bit & 7)
    }

    #[Swag.Inline]
    mtd skip(count: u64)
    {
        .bit += count
        if .bit > .data.count * 8
        {
            .bit     = .data.count * 8
            .overrun = true
        }
    }

    // Reads at most 32 bits.
    #[Swag.Inline]
    mtd read(count: u32)->u32
    {
        if not count
        {
            return 0
        }

        let word = .peek()
        .skip(count)
        return cast(u32, word >> (64 - count))
    }

    mtd readFlag()->bool => .read(1) != 0

    // Reads a value whose lowest bit is its sign.
    #[Swag.Inline]
    mtd readSigned(count: u32)->s32 => foldSign(.read(count))

    // Counts the zeros before the next one, and takes both.
    mtd readZeros()->u32
    {
        var total: u32
        while not .overrun
        {
            let word = .peek()
            if word >> 7
            {
                let zeros = cast(u32, Swag.leadingZeros(word))
                .skip(zeros + 1)
                return total + zeros
            }

            .skip(57)
            total += 57
        }

        return total
    }

    // Reads a Rice code with `width` low bits, as a value whose lowest bit is its sign.
    #[Swag.Inline,
      Swag.Safety(.Overflow, false)]
    mtd readRice(width: u32)->s32
    {
        let word  = .peek()
        let zeros = cast(u32, Swag.leadingZeros(word | 1))
        if zeros + 1 + width <= 57
        {
            .skip(zeros + 1 + width)
            let low = width ? cast(u32, (word << (zeros + 1)) >> (64 - width)) : 0
            return foldSign((zeros << width) | low)
        }

        let high = .readZeros()
        return foldSign((high << width) | .read(width))
    }

    mtd alignByte() => .skip((8 - (.bit & 7)) & 7)
}

#[Swag.Inline]
func foldSign(value: u32)->s32 => cast #bit(s32, (value >> 1) ^ (0 - #wrap (value & 1)))

// Reports whether `bytes`, which end with their checksum, are intact. ETSI TS 102 114, annex B.
func isIntact(bytes: [..] const u8)->bool
{
    const Table = #run buildChecksumTable()
    var checksum = 0xFFFF_u16
    for byte in bytes
    {
        checksum = (checksum << 8) ^ Table[(checksum >> 8) ^ byte]
    }

    return not checksum
}

private func buildChecksumTable()->[256] u16
{
    const Polynomial = 0x1021_u16
    var result: #returntype
    for index in 256
    {
        var value = cast(u16, index << 8)
        for _ in 8
        {
            value = (value & 0x8000) != 0 ? (value << 1) ^ Polynomial : value << 1
        }

        result[index] = value
    }

    return result
}
