const N = 1 << 20

var g_Text: [N] u8

func rotl(x: u32, n: u32)->u32 => (x << n) | (x >> (32 - n))

func quarter(x: [*] u32, a, b, c, d: u32)
{
    x[a] += #wrap x[b]
    x[d] = rotl(x[d] ^ x[a], 16)
    x[c] += #wrap x[d]
    x[b] = rotl(x[b] ^ x[c], 12)
    x[a] += #wrap x[b]
    x[d] = rotl(x[d] ^ x[a], 8)
    x[c] += #wrap x[d]
    x[b] = rotl(x[b] ^ x[c], 7)
}

func encrypt(state: [*] u32)
{
    var at = 0_u64
    while at < N
    {
        var x: [16] u32
        for i in 16
        {
            x[i] = state[i]
        }

        for _ in 10
        {
            quarter(ref x[0], 0, 4, 8, 12)
            quarter(ref x[0], 1, 5, 9, 13)
            quarter(ref x[0], 2, 6, 10, 14)
            quarter(ref x[0], 3, 7, 11, 15)
            quarter(ref x[0], 0, 5, 10, 15)
            quarter(ref x[0], 1, 6, 11, 12)
            quarter(ref x[0], 2, 7, 8, 13)
            quarter(ref x[0], 3, 4, 9, 14)
        }

        for i in 16_u32
        {
            let word = x[i] + #wrap state[i]
            g_Text[at + i * 4]     ^= cast #wrap(u8, word)
            g_Text[at + i * 4 + 1] ^= cast #wrap(u8, word >> 8)
            g_Text[at + i * 4 + 2] ^= cast #wrap(u8, word >> 16)
            g_Text[at + i * 4 + 3] ^= cast #wrap(u8, word >> 24)
        }

        state[12] += 1
        at        += 64
    }
}

#main
{
    var state: [16] u32
    state[0] = 0x61707865
    state[1] = 0x3320646E
    state[2] = 0x79622D32
    state[3] = 0x6B206574
    for i in 8
    {
        state[i + 4] = 0x03020100 + cast(u32, i) * 0x04040404
    }

    for i in N
    {
        g_Text[i] = cast #wrap(u8, i * 7 + (i >> 9))
    }

    for round in 80
    {
        state[13] = cast(u32, round)
        encrypt(ref state[0])
    }

    var sum = 0_u64
    for i in N
    {
        sum = sum * #wrap 31 + #wrap g_Text[i]
    }

    Swag.print(state[12], " ", sum, "\n")
}
