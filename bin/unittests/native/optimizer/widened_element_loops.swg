#global private

// Loops that compute on bytes or words in 32 bits and store the elements back. Each vector loop
// is compared with the same computation on one element at a time, on every length around the
// group sizes.

const Count = 211_u64

#[Swag.NoInline]
func blur(out: [*] u8, a: [*] const u8, count: u64)
{
    for i in count
    {
        out[i] = cast(u8, (cast(u32, a[i]) + 2 * cast(u32, a[i + 1]) + cast(u32, a[i + 2]) + 2) >> 2)
    }
}

#[Swag.NoInline]
func blurOne(a, b, c: u8)->u8 => cast(u8, (cast(u32, a) + 2 * cast(u32, b) + cast(u32, c) + 2) >> 2)

#[Swag.NoInline]
func luminance(out: [*] u8, r, g, b: [*] const u8, count: u64)
{
    for i in count
    {
        out[i] = cast(u8, (cast(u32, r[i]) * 77 + cast(u32, g[i]) * 150 + cast(u32, b[i]) * 29) >> 8)
    }
}

#[Swag.NoInline]
func luminanceOne(r, g, b: u8)->u8 => cast(u8, (cast(u32, r) * 77 + cast(u32, g) * 150 + cast(u32, b) * 29) >> 8)

// The difference is negative for some elements and is halved with its sign.
#[Swag.NoInline]
func halfGap(out: [*] s8, a, b: [*] const u8, count: u64)
{
    for i in count
    {
        out[i] = cast(s8, (cast(s32, a[i]) - cast(s32, b[i])) >> 1)
    }
}

#[Swag.NoInline]
func halfGapOne(a, b: u8)->s8 => cast(s8, (cast(s32, a) - cast(s32, b)) >> 1)

// The result is cut to its low byte.
#[Swag.NoInline]
func mixBits(out: [*] u8, a, b: [*] const u8, count: u64)
{
    for i in count
    {
        out[i] = cast(u8, ((cast(u32, a[i]) * cast(u32, b[i])) ^ (cast(u32, a[i]) << 3)) & 0xFF)
    }
}

#[Swag.NoInline]
func mixBitsOne(a, b: u8)->u8 => cast(u8, ((cast(u32, a) * cast(u32, b)) ^ (cast(u32, a) << 3)) & 0xFF)

// A signed product of words, back to a word.
#[Swag.NoInline]
func gain(out: [*] s16, a, b: [*] const s16, count: u64)
{
    for i in count
    {
        out[i] = cast(s16, (cast(s32, a[i]) * cast(s32, b[i])) >> 16)
    }
}

#[Swag.NoInline]
func gainOne(a, b: s16)->s16 => cast(s16, (cast(s32, a) * cast(s32, b)) >> 16)

// The full product of two unsigned words has its top bit set for large elements.
#[Swag.NoInline]
func highHalf(out: [*] u16, a, b: [*] const u16, count: u64)
{
    for i in count
    {
        out[i] = cast(u16, (cast(u32, a[i]) * cast(u32, b[i])) >> 16)
    }
}

#[Swag.NoInline]
func highHalfOne(a, b: u16)->u16 => cast(u16, (cast(u32, a) * cast(u32, b)) >> 16)

// A sum of products that a word cannot hold is still computed exactly.
#[Swag.NoInline]
func blendBytes(out: [*] u8, a, b, alpha: [*] const u8, count: u64)
{
    for i in count
    {
        let weight = cast(u32, alpha[i])
        out[i]     = cast(u8, (cast(u32, a[i]) * weight + cast(u32, b[i]) * (255 - weight) + 255) >> 8)
    }
}

#[Swag.NoInline]
func blendOne(a, b, alpha: u8)->u8
{
    let weight = cast(u32, alpha)
    return cast(u8, (cast(u32, a) * weight + cast(u32, b) * (255 - weight) + 255) >> 8)
}

struct Inputs
{
    a, b, c: [Count + 2] u8
    x, y:    [Count] s16
}

func fill(inputs: *Inputs)
{
    var seed = 0x1234_5678_u32
    for i in Count + 2
    {
        seed        = seed ^ (seed << 13)
        seed        = seed ^ (seed >> 17)
        seed        = seed ^ (seed << 5)
        inputs.a[i] = cast(u8, seed & 0xFF)
        inputs.b[i] = cast(u8, (seed >> 8) & 0xFF)
        inputs.c[i] = cast(u8, (seed >> 16) & 0xFF)
        if i < Count
        {
            inputs.x[i] = cast(s16, cast(s32, seed & 0xFFFF) - 32768)
            inputs.y[i] = cast(s16, cast(s32, seed >> 16) - 32768)
        }
    }

    // The extreme values, met by one element each.
    inputs.a[0] = 255
    inputs.b[0] = 255
    inputs.c[0] = 255
    inputs.a[1] = 0
    inputs.b[1] = 255
    inputs.x[0] = -32768
    inputs.y[0] = -32768
    inputs.x[1] = 32767
    inputs.y[1] = -32768
}

#test
{
    var inputs: Inputs
    fill(ref inputs)
    let a = inputs.a.buffer
    let b = inputs.b.buffer
    let c = inputs.c.buffer
    for count in Count
    {
        var bytes: [Count + 1] u8
        bytes[count] = 0xA5
        blur(bytes.buffer, a, count)
        for i in count
        {
            Swag.require(bytes[i] == blurOne(a[i], a[i + 1], a[i + 2]))
        }

        luminance(bytes.buffer, a, b, c, count)
        for i in count
        {
            Swag.require(bytes[i] == luminanceOne(a[i], b[i], c[i]))
        }

        mixBits(bytes.buffer, a, b, count)
        for i in count
        {
            Swag.require(bytes[i] == mixBitsOne(a[i], b[i]))
        }

        blendBytes(bytes.buffer, a, b, c, count)
        for i in count
        {
            Swag.require(bytes[i] == blendOne(a[i], b[i], c[i]))
        }

        Swag.require(bytes[count] == 0xA5)

        var gaps: [Count + 1] s8
        halfGap(gaps.buffer, a, b, count)
        for i in count
        {
            Swag.require(gaps[i] == halfGapOne(a[i], b[i]))
        }
    }
}

#test
{
    var inputs: Inputs
    fill(ref inputs)
    let x = inputs.x.buffer
    let y = inputs.y.buffer
    let u = cast([*] const u16, x)
    let v = cast([*] const u16, y)
    for count in Count
    {
        var words:  [Count + 1] s16
        var halves: [Count + 1] u16
        gain(words.buffer, x, y, count)
        highHalf(halves.buffer, u, v, count)
        for i in count
        {
            Swag.require(words[i] == gainOne(x[i], y[i]))
            Swag.require(halves[i] == highHalfOne(u[i], v[i]))
        }

        Swag.require(words[count] == 0 and halves[count] == 0)
    }
}

// The output written over the elements the next trip reads keeps the scalar order.
#test
{
    for shift in 5_u64
    {
        var bytes:    [Count + 8] u8
        var expected: [Count + 8] u8
        for i in Count + 8
        {
            bytes[i]    = cast(u8, (i * 37) & 0xFF)
            expected[i] = bytes[i]
        }

        for i in Count
        {
            expected[i + shift] = blurOne(expected[i], expected[i + 1], expected[i + 2])
        }

        blur(bytes.buffer + shift, bytes.buffer, Count)
        Swag.require(bytes == expected)
    }
}
