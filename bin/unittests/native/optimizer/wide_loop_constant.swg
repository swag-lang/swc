#global private

// A 64-bit constant no instruction takes as an immediate is loaded once before the loop that
// reads it. Each operation is checked against the same arithmetic done outside a loop, and a
// counter advanced in 64 bits indexes its bytes without a sign extension.

const Prime  = 1099511628211_u64
const Offset = 1469598103934665603_u64

#[Swag.NoInline]
func fnv1a(bytes: [*] const u8, count: s32)->u64
{
    var h = Offset
    for i in count
    {
        h = h ^ cast(u64, bytes[i])
        h = h * #wrap Prime
    }

    return h
}

#[Swag.NoInline]
func mixWide(values: [*] const u64, count: u64)->u64
{
    var acc = 0_u64
    for i in count
    {
        var v = values[i]
        v   = v & 0xF0F0F0F0F0F0F0F0
        v   = v ^ 0x123456789ABCDEF0
        v   = v + #wrap 0x7FFFFFFF00000001
        v   = v | 0x8000000000000000
        acc = acc + #wrap v
    }

    return acc
}

#[Swag.NoInline]
func mixOnce(value: u64)->u64
{
    var v = value & 0xF0F0F0F0F0F0F0F0
    v = v ^ 0x123456789ABCDEF0
    v = v + #wrap 0x7FFFFFFF00000001
    v = v | 0x8000000000000000
    return v
}

#test
{
    let text     = [0x61_u8, 0x62, 0x63, 0xFF, 0x00, 0x80]
    var expected = Offset
    expected = (expected ^ 0x61) * #wrap Prime
    expected = (expected ^ 0x62) * #wrap Prime
    expected = (expected ^ 0x63) * #wrap Prime
    Swag.require(fnv1a(ref text[0], 3) == expected)
    Swag.require(fnv1a(ref text[0], 0) == Offset)

    var all = Offset
    for i in text.count
    {
        all = (all ^ cast(u64, text[i])) * #wrap Prime
    }

    Swag.require(fnv1a(ref text[0], 6) == all)

    let values = [0_u64, 0xFFFFFFFFFFFFFFFF, 0x0123456789ABCDEF, 1, 0x8000000000000000]
    var sum    = 0_u64
    for i in values.count
    {
        sum = sum + #wrap mixOnce(values[i])
    }

    Swag.require(mixWide(ref values[0], values.count) == sum)
}
