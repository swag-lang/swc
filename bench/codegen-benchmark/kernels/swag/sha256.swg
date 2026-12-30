const N = 1 << 20

var g_Data:  [N] u8
var g_State: [8] u32 = [0x6A09E667, 0xBB67AE85, 0x3C6EF372, 0xA54FF53A, 0x510E527F, 0x9B05688C, 0x1F83D9AB, 0x5BE0CD19]

const Keys: [64] u32 = [
    0x428A2F98, 0x71374491, 0xB5C0FBCF, 0xE9B5DBA5, 0x3956C25B, 0x59F111F1, 0x923F82A4, 0xAB1C5ED5,
    0xD807AA98, 0x12835B01, 0x243185BE, 0x550C7DC3, 0x72BE5D74, 0x80DEB1FE, 0x9BDC06A7, 0xC19BF174,
    0xE49B69C1, 0xEFBE4786, 0x0FC19DC6, 0x240CA1CC, 0x2DE92C6F, 0x4A7484AA, 0x5CB0A9DC, 0x76F988DA,
    0x983E5152, 0xA831C66D, 0xB00327C8, 0xBF597FC7, 0xC6E00BF3, 0xD5A79147, 0x06CA6351, 0x14292967,
    0x27B70A85, 0x2E1B2138, 0x4D2C6DFC, 0x53380D13, 0x650A7354, 0x766A0ABB, 0x81C2C92E, 0x92722C85,
    0xA2BFE8A1, 0xA81A664B, 0xC24B8B70, 0xC76C51A3, 0xD192E819, 0xD6990624, 0xF40E3585, 0x106AA070,
    0x19A4C116, 0x1E376C08, 0x2748774C, 0x34B0BCB5, 0x391C0CB3, 0x4ED8AA4A, 0x5B9CCA4F, 0x682E6FF3,
    0x748F82EE, 0x78A5636F, 0x84C87814, 0x8CC70208, 0x90BEFFFA, 0xA4506CEB, 0xBEF9A3F7, 0xC67178F2]

func turn(x, n: u32)->u32 => x >> n | x << (32 - n)

func block(p: [*] const u8)
{
    var w: [64] u32
    for i in 16
    {
        w[i] = cast(u32, p[i * 4]) << 24 |
               cast(u32, p[i * 4 + 1]) << 16 |
               cast(u32, p[i * 4 + 2]) << 8 |
               p[i * 4 + 3]
    }

    for i in 16 until 64
    {
        let s0 = turn(w[i - 15], 7) ^ turn(w[i - 15], 18) ^ w[i - 15] >> 3
        let s1 = turn(w[i - 2], 17) ^ turn(w[i - 2], 19) ^ w[i - 2] >> 10
        w[i] = w[i - 16] + #wrap s0 + #wrap w[i - 7] + #wrap s1
    }

    var a = g_State[0]
    var b = g_State[1]
    var c = g_State[2]
    var d = g_State[3]
    var e = g_State[4]
    var f = g_State[5]
    var g = g_State[6]
    var h = g_State[7]
    for i in 64
    {
        let t1 = h + #wrap (turn(e, 6) ^ turn(e, 11) ^ turn(e, 25)) + #wrap ((e & f) ^ (~e & g)) + #wrap Keys[i] + #wrap w[i]
        let t2 = (turn(a, 2) ^ turn(a, 13) ^ turn(a, 22)) + #wrap ((a & b) ^ (a & c) ^ (b & c))
        h = g
        g = f
        f = e
        e = d + #wrap t1
        d = c
        c = b
        b = a
        a = t1 + #wrap t2
    }

    g_State[0] += #wrap a
    g_State[1] += #wrap b
    g_State[2] += #wrap c
    g_State[3] += #wrap d
    g_State[4] += #wrap e
    g_State[5] += #wrap f
    g_State[6] += #wrap g
    g_State[7] += #wrap h
}

#main
{
    var s = 1_u32
    for i in N
    {
        s         = s * #wrap 1664525 + #wrap 1013904223
        g_Data[i] = cast(u8, s >> 24)
    }

    for _ in 64
    {
        for i in N / 64
        {
            block(ref g_Data[i * 64])
        }
    }

    for i in 8
    {
        Swag.print(g_State[i], i < 7 ? " " : "\n")
    }
}
