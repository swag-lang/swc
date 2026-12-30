const N     = 3000000
const Words = "the quick brown fox jumps over a lazy dog and then runs to the river, where it drinks. "

struct Encoder
{
    low:   u64
    range: u32 = Swag.U32.Max
    left:  u32 = 1
    held:  u8
    at:    u64
}

struct Decoder
{
    range: u32 = Swag.U32.Max
    code:  u32
    at:    u64 = 1
}

var g_Text:   [N] u8
var g_Back:   [N] u8
var g_Packed: [N * 2] u8
var g_Odds:   [256, 256] u16
var g_Seed:   u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

func reset()
{
    for i in 256
    {
        for j in 256
        {
            g_Odds[i, j] = 1024
        }
    }
}

impl Encoder
{
    mtd shift()
    {
        if cast #wrap(u32, .low) < 0xFF000000 or .low >> 32
        {
            let carry = cast(u8, .low >> 32)
            var held  = .held
            for
            {
                g_Packed[.at] = held + #wrap carry
                .at           += 1
                held          = 0xFF
                .left         -= 1
                if .left == 0
                {
                    break
                }
            }

            .held = cast #wrap(u8, .low >> 24)
        }

        .left += 1
        .low  = (.low & 0x00FFFFFF) << 8
    }

    mtd put(odd: *u16, bit: u32)
    {
        let bound = (.range >> 11) * deref odd
        if bit == 0
        {
            .range    = bound
            deref odd += (2048 - deref odd) >> 5
        }
        else
        {
            .low      += bound
            .range    -= bound
            deref odd -= deref odd >> 5
        }

        while .range < 1 << 24
        {
            .range <<= 8
            .shift()
        }
    }
}

impl Decoder
{
    mtd get(odd: *u16)->u32
    {
        let bound = (.range >> 11) * deref odd
        var bit   = 0_u32
        if .code < bound
        {
            .range    = bound
            deref odd += (2048 - deref odd) >> 5
        }
        else
        {
            .code     -= bound
            .range    -= bound
            deref odd -= deref odd >> 5
            bit       = 1
        }

        while .range < 1 << 24
        {
            .range <<= 8
            .code  = .code << 8 | g_Packed[.at]
            .at    += 1
        }

        return bit
    }
}

#main
{
    var from = 0_u32
    for i in N
    {
        if next() % 9 == 0
        {
            from = next() % 87
        }

        g_Text[i] = Words[from]
        from      = from == 86 ? 0 : from + 1
    }

    var e:    Encoder
    var last: u8
    reset()
    for i in N
    {
        let c    = g_Text[i]
        var node = 1_u32
        for k in 8_u32
        {
            let bit = (cast(u32, c) >> (7 - k)) & 1
            e.put(ref g_Odds[last, node], bit)
            node = node * 2 + bit
        }

        last = c
    }

    for _ in 5
    {
        e.shift()
    }

    var d: Decoder
    for _ in 4
    {
        d.code = d.code << 8 | g_Packed[d.at]
        d.at   += 1
    }

    reset()
    last = 0
    for i in N
    {
        var node = 1_u32
        while node < 256
        {
            node = node * 2 + d.get(ref g_Odds[last, node])
        }

        last      = cast #wrap(u8, node)
        g_Back[i] = last
    }

    var wrong = 0_s64
    var sum   = 0_u64
    for i in N
    {
        wrong += g_Back[i] != g_Text[i] ? 1 : 0
    }

    for i in e.at
    {
        sum = sum * #wrap 31 + #wrap g_Packed[i]
    }

    Swag.print(e.at, " ", wrong, " ", sum, "\n")
}
