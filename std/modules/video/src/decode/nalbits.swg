//! Format: Format-neutral network abstraction layer bit reader.
//! Supported: Bounded RBSP bit reading, Exp-Golomb decoding, and emulation-prevention unescaping, for both H.264 and H.265.
//! Not supported: This file does not decode or encode a concrete picture format.
//! Role: This file owns what the two coded picture formats read their syntax elements with.
//
#global #[Swag.StrictSafety]
#global internal

using Core, Core.Errors

// The NAL unit bit layer H.264 and H.265 share.
//
// Both formats carry their syntax in the same raw byte sequence payload: the same emulation
// prevention, the same most-significant-bit-first order, and the same Exp-Golomb codes. This
// sits at module scope so both decoders read one implementation.

// Reads the bits of one raw byte sequence payload, most significant bit first.
//
// Reading past the end returns zero bits and records the overrun instead of failing on the
// spot, so the innermost entropy loops carry no failure path; the parser checks [[overran]]
// once per syntax structure and reports one error for the whole run.
struct BitReader
{
    #[Swag.View]
    data:    [..] const u8 = []     // Payload bytes, already free of emulation-prevention bytes.
    bitPos:  u64      // Read position, in bits from the first byte.
    overran: bool     // Whether a read ran past the end of the payload.
}

impl BitReader
{
    mtd init(payload: [..] const u8)
        where .data keeps payload
    {
        .data    = payload
        .bitPos  = 0
        .overran = false
    }

    // Returns the number of unread bits.
    mtd const bitsLeft()->u64 => .bitPos >= .data.count * 8 ? 0 : .data.count * 8 - .bitPos

    // Reads one bit.
    mtd bit()->u32
    {
        if .bitPos >= .data.count * 8
        {
            .overran = true
            return 0
        }

        let value = (.data[.bitPos >> 3] >> cast(u32, (7 - (.bitPos & 7)))) & 1
        .bitPos += 1
        return value
    }

    // Reads `count` bits as an unsigned value. `count` is at most 32.
    mtd read(count: u32)->u32
    {
        if count == 1
        {
            return .bit()
        }

        if count >= 2 and count <= 32
        {
            let totalBits = .data.count * 8
            if .bitPos <= totalBits and cast(u64, count) <= totalBits - .bitPos
            {
                let startBit  = .bitPos
                let startByte = startBit >> 3
                let endBit    = startBit + count
                if .data.count - startByte >= 8
                {
                    // The full word is inside the payload, even when the requested field
                    // uses fewer bytes. Its first stream bit becomes the high bit.
                    let packed = Math.bigEndianToNative(Slice.loadAt!{u64}(.data, startByte))
                    let shift  = 64 - cast(u32, (startBit & 7)) - count
                    .bitPos = endBit
                    return cast(u32, ((packed >> shift) & ((1_u64 << count) - 1)))
                }

                let endByte = (endBit + 7) >> 3
                var packed  = 0_u64
                for index in startByte until endByte
                {
                    packed = (packed << 8) | .data[index]
                }

                .bitPos = endBit
                let shift = cast(u32, (endByte * 8 - endBit))
                return cast(u32, ((packed >> shift) & ((1_u64 << count) - 1)))
            }
        }

        var result = 0_u32
        for _ in count
        {
            result = (result << 1) | .bit()
        }

        return result
    }

    // Returns the next 16 bits without consuming them, padding past the end with zeros.
    mtd const peek16()->u32
    {
        let byteIndex = .bitPos >> 3
        if byteIndex <= .data.count and .data.count - byteIndex >= 4
        {
            let packed = Math.bigEndianToNative(Slice.loadAt!{u32}(.data, byteIndex))
            return (packed >> cast(u32, (16 - (.bitPos & 7)))) & 0xFFFF
        }

        var result = 0_u32
        for offset in 3_u64
        {
            result <<= 8
            if byteIndex + offset < .data.count
            {
                result |= cast(u32, .data[byteIndex + offset])
            }
        }

        return (result >> cast(u32, (8 - (.bitPos & 7)))) & 0xFFFF
    }

    // Moves the read position to `position`, which a caller advanced on its own copy of it.
    #[Swag.Inline]
    mtd commit(position: u64)
    {
        .bitPos = position
        if position > .data.count * 8
        {
            .bitPos  = .data.count * 8
            .overran = true
        }
    }

    // Advances the read position by `count` bits.
    mtd skip(count: u32)
    {
        .bitPos += count
        if .bitPos > .data.count * 8
        {
            .bitPos  = .data.count * 8
            .overran = true
        }
    }

    // Reads one unsigned Exp-Golomb value.
    mtd ue()->u32
    {
        // A code of up to 49 bits lies whole in one word loaded well inside the payload.
        let startByte = .bitPos >> 3
        if .data.count >= 8 and startByte <= .data.count - 8
        {
            let packed = Math.bigEndianToNative(Slice.loadAt!{u64}(.data, startByte)) << cast(u32, (.bitPos & 7))
            let zeros  = Swag.leadingZeros(packed)
            if zeros <= 24
            {
                let width = 2 * zeros + 1
                .bitPos += cast(u64, width)
                return cast(u32, (packed >> (64 - width))) - 1
            }
        }

        if .bit()
        {
            return 0
        }

        if .overran
        {
            return 0
        }

        if .bit()
        {
            return 1 + .read(1)
        }

        if .overran
        {
            return 0
        }

        if .bit()
        {
            return 3 + .read(2)
        }

        if .overran
        {
            return 0
        }

        var zeros = 3_u32
        while not .bit()
        {
            zeros += 1
            if zeros > 31 or .overran
            {
                .overran = true
                return 0
            }
        }

        return (1_u32 << zeros) - 1 + .read(zeros)
    }

    // Reads one signed Exp-Golomb value.
    mtd se()->s32
    {
        let code      = .ue()
        let magnitude = cast(s32, ((code + 1) >> 1))
        return code & 1 ? magnitude : -magnitude
    }

    // Reads one signed value of a header that its reader adds to others.
    //
    // A damaged code can hold any 32-bit value. This one stops at 24 bits, which is past every
    // value of a real stream and leaves room for the sums.
    mtd seBounded()->s32 => Math.clamp(.se(), -0x100_0000_s32, 0x100_0000_s32)

    // Reports whether more syntax follows, before the trailing stop bit of the payload.
    mtd const moreData()->bool
    {
        if .overran or .bitPos >= .data.count * 8
        {
            return false
        }

        // The payload ends with a stop bit and zero padding. Its last set bit is the
        // least significant set bit of the last nonzero byte.
        let firstByte = .bitPos >> 3
        var index     = .data.count
        while index > firstByte
        {
            index -= 1
            let value = .data[index]
            if value
            {
                let lastSet = index * 8 + 7 - cast(u64, Math.trailingZeros(value))
                return lastSet > .bitPos
            }
        }

        return false
    }
}

// Zero bytes kept past the end of an unescaped payload, beyond its count.
//
// A reader that tops its bit buffer up with one whole-word load can then do so right up to the
// last payload byte without a bound, and what it loads past the end is the zeros a read past
// the end yields anyway.
const RbspPadding = 8_u64

// Appends the raw byte sequence payload of one NAL unit, removing emulation-prevention bytes.
//
// `data` is the NAL payload after its header byte. The destination is reset first and reused
// across NAL units, so a decoder unescapes a whole stream with one allocation. The payload is
// followed by [[RbspPadding]] zero bytes in the destination's storage, past its count.
func unescapeRbsp(destination: *Array!{u8}, data: [..] const u8)
    where ends destination
{
    let count = data.count
    destination.clear()
    destination.resize(count)
    let output = destination.toSlice()
    var index, outputIndex = 0_u64
    var zeros  = 0_u32
    let threes = Math.Simd.splat(3_u8)
    while index < count
    {
        if count - index >= 16
        {
            let bytes = Slice.loadAt!{Math.Simd.U8x16}(data, index)
            if not Math.Simd.anyTrue(bytes == threes)
            {
                Slice.storeAt(output, outputIndex, bytes)
                outputIndex += 16
                index       += 16
                if data[index - 1] == 0
                {
                    zeros = data[index - 2] == 0 ? 2 : 1
                }
                else
                {
                    zeros = 0
                }

                continue
            }
        }

        let value = data[index]
        if zeros >= 2 and value == 3
        {
            zeros = 0
            index += 1
            continue
        }

        zeros               = value == 0 ? zeros + 1 : 0
        output[outputIndex] = value
        outputIndex         += 1
        index               += 1
    }

    destination.truncate(outputIndex)
    destination.resize(outputIndex + RbspPadding)
    destination.truncate(outputIndex)
}

// Returns the position in `data` of the byte that unescapes to output byte `unescapedCount`.
//
// A container states the entry points of a slice in bytes of the escaped payload, while the
// parser works on the unescaped one; this converts between the two without keeping a map.
func escapedOffsetOf(data: [..] const u8, unescapedCount: u64)->u64
{
    let count    = data.count
    var produced = 0_u64
    var index    = 0_u64
    var zeros    = 0_u32
    while index < count and produced < unescapedCount
    {
        let value = data[index]
        if zeros >= 2 and value == 3
        {
            zeros = 0
            index += 1
            continue
        }

        zeros    = value == 0 ? zeros + 1 : 0
        produced += 1
        index    += 1
    }

    return index
}

// Appends the raw byte sequence payload of `data`, reporting where each escaped boundary landed.
//
// `escapedBounds` holds byte positions in `data`, in increasing order; `unescapedBounds` receives
// the position each of them takes in the unescaped output. Unescaping the substreams of a slice
// in one pass is what keeps a zero run that crosses a boundary from being read twice.
func unescapeRbspWithBounds(destination: *Array!{u8}, data: [..] const u8, escapedBounds: [..] const u64, unescapedBounds: *Array!{u64})
    where ends destination
    where ends unescapedBounds
{
    let count = data.count
    destination.clear()
    destination.resize(count)
    unescapedBounds.clear()

    let output    = destination.toSlice()
    var index     = 0_u64
    var produced  = 0_u64
    var zeros     = 0_u32
    var boundary  = 0_u64
    var nextBlock = 0_u64
    let threes    = Math.Simd.splat(3_u8)

    while index < count
    {
        while boundary < escapedBounds.count and escapedBounds[boundary] <= index
        {
            unescapedBounds.add(produced)
            boundary += 1
        }

        // A block with no prevention byte can be copied intact, provided it does not
        // cross a boundary. A nonzero byte in its last two positions also determines
        // the exact zero-run length without scanning the block backwards.
        if index >= nextBlock and
           count - index >= 16 and
           (boundary == escapedBounds.count or escapedBounds[boundary] - index >= 16)
        {
            let values = Slice.loadAt!{Math.Simd.U8x16}(data, index)
            if not Math.Simd.anyTrue(values == threes) and (data[index + 14] != 0 or data[index + 15] != 0)
            {
                Slice.storeAt(output, produced, values)
                zeros    = data[index + 15] == 0 ? 1 : 0
                index    += 16
                produced += 16
                continue
            }

            // A failed block is processed scalarly once, rather than testing the same
            // escape or trailing zero run in overlapping blocks at every byte.
            nextBlock = index + 16
        }

        let value = data[index]
        if zeros >= 2 and value == 3
        {
            zeros = 0
            index += 1
            continue
        }

        zeros            = value == 0 ? zeros + 1 : 0
        output[produced] = value
        produced         += 1
        index            += 1
    }

    while boundary < escapedBounds.count
    {
        unescapedBounds.add(produced)
        boundary += 1
    }

    destination.truncate(produced)
}
