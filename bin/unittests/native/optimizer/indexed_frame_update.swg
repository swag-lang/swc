#global private
using Swag

// An element of a local array selected by a value read from memory is
// updated in place, `counts[byte] += 1` becoming one indexed increment. The
// index never becomes a constant, so the update does not wait for the array
// to be promoted to registers. Every operator and index width keeps its
// result.

#[Swag.NoInline]
func histogram(data: const [..] u8)->u64
{
    var counts: [256] u64
    for i in data.count
    {
        counts[data[i]] += 1
    }

    var acc = 0_u64
    for i in 256
    {
        acc = acc * #wrap 31 + #wrap counts[i]
    }
    return acc
}

#[Swag.NoInline]
func mixedUpdates(keys: const [..] u16, signedKeys: const [..] s8)->u32
{
    var slots: [16] u32
    for i in 16
    {
        slots[i] = cast(u32, i) * 0x0101 + 0x40
    }

    for i in keys.count
    {
        let key = keys[i] & 15
        slots[key] -= 3
        slots[key] ^= 0xF0
        slots[(keys[i] >> 4) & 15] |= 0x1000
    }

    for i in signedKeys.count
    {
        slots[signedKeys[i] + 8] &= 0xFFFF_FFF7
        slots[signedKeys[i] + 8] += 5
    }

    var acc = 0_u32
    for i in 16
    {
        acc = acc * #wrap 7 + #wrap slots[i]
    }
    return acc
}

func referenceMixed(keys: const [..] u16, signedKeys: const [..] s8)->u32
{
    var slots: [16] u32
    for i in 16
    {
        slots[i] = cast(u32, i) * 0x0101 + 0x40
    }

    for i in keys.count
    {
        let key   = keys[i] & 15
        let other = (keys[i] >> 4) & 15
        var value = slots[key]
        value        = (value - 3) ^ 0xF0
        slots[key]   = value
        slots[other] = slots[other] | 0x1000
    }

    for i in signedKeys.count
    {
        let at = signedKeys[i] + 8
        slots[at] = (slots[at] & 0xFFFF_FFF7) + 5
    }

    var acc = 0_u32
    for i in 16
    {
        acc = acc * #wrap 7 + #wrap slots[i]
    }
    return acc
}

#test
{
    let bytes:    [8] u8 = [3, 255, 3, 0, 128, 3, 255, 7]
    var expected: [256] u64
    for i in 8
    {
        expected[bytes[i]] += 1
    }
    var reference = 0_u64
    for i in 256
    {
        reference = reference * #wrap 31 + #wrap expected[i]
    }
    Swag.require(histogram(bytes) == reference)
    Swag.require(histogram(bytes[0 until 0]) == 0)

    let keys:       [6] u16 = [0x0013, 0x00F2, 0x0013, 0xFFFF, 0x0400, 0x00A5]
    let signedKeys: [5] s8  = [-8, 7, 0, -1, 7]
    Swag.require(mixedUpdates(keys, signedKeys) == referenceMixed(keys, signedKeys))
}
