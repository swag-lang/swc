const N = 3000000

var g_Box:    [256] u8
var g_Tables: [4] [256] u32
var g_Keys:   [44] u32
var g_Seed:   u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

func twice(x: u8)->u8 => (x << 1) ^ (x & 128 ? 0x1B : 0)

func prepare()
{
    var p = 1_u8
    var q = 1_u8
    for
    {
        p ^= twice(p)
        q ^= q << 1
        q ^= q << 2
        q ^= q << 4
        if q & 128
        {
            q ^= 9
        }

        let x = cast(u32, q) * 257
        g_Box[p] = cast #bit(u8, (q ^ (x >> 7) ^ (x >> 6) ^ (x >> 5) ^ (x >> 4) ^ 0x63) & 255)
        if p == 1
        {
            break
        }
    }

    g_Box[0] = 0x63
    for i in 256
    {
        let s = cast(u32, g_Box[i])
        let d = cast(u32, twice(g_Box[i]))
        var w = (d << 24) | (s << 16) | (s << 8) | (d ^ s)
        for t in 4
        {
            g_Tables[t][i] = w
            w = (w >> 8) | (w << 24)
        }
    }
}

func last(a, b, c, d: u32)->u32
{
    return (cast(u32, g_Box[a >> 24]) << 24) |
           (cast(u32, g_Box[(b >> 16) & 255]) << 16) |
           (cast(u32, g_Box[(c >> 8) & 255]) << 8) |
           g_Box[d & 255]
}

func mix(a, b, c, d: u32)->u32
{
    return g_Tables[0][a >> 24] ^
           g_Tables[1][(b >> 16) & 255] ^
           g_Tables[2][(c >> 8) & 255] ^
           g_Tables[3][d & 255]
}

func expand(key: [4] u32)
{
    var round = 1_u8
    for i in 4
    {
        g_Keys[i] = key[i]
    }

    for i in 4 until 44
    {
        var w = g_Keys[i - 1]
        if i % 4 == 0
        {
            w     = (w << 8) | (w >> 24)
            w     = last(w, w, w, w) ^ (cast(u32, round) << 24)
            round = twice(round)
        }

        g_Keys[i] = g_Keys[i - 4] ^ w
    }
}

func encrypt(b: [..] u32)
{
    var s0 = b[0] ^ g_Keys[0]
    var s1 = b[1] ^ g_Keys[1]
    var s2 = b[2] ^ g_Keys[2]
    var s3 = b[3] ^ g_Keys[3]
    for round in 1 until 10
    {
        let r  = round * 4
        let t0 = mix(s0, s1, s2, s3) ^ g_Keys[r]
        let t1 = mix(s1, s2, s3, s0) ^ g_Keys[r + 1]
        let t2 = mix(s2, s3, s0, s1) ^ g_Keys[r + 2]
        let t3 = mix(s3, s0, s1, s2) ^ g_Keys[r + 3]
        s0 = t0
        s1 = t1
        s2 = t2
        s3 = t3
    }

    b[0] = last(s0, s1, s2, s3) ^ g_Keys[40]
    b[1] = last(s1, s2, s3, s0) ^ g_Keys[41]
    b[2] = last(s2, s3, s0, s1) ^ g_Keys[42]
    b[3] = last(s3, s0, s1, s2) ^ g_Keys[43]
}

#main
{
    var check: [4] u32 = [0x6BC1BEE2, 0x2E409F96, 0xE93D7E11, 0x7393172A]
    var chain: [4] u32
    prepare()
    expand([0x2B7E1516, 0x28AED2A6, 0xABF71588, 0x09CF4F3C])
    encrypt(check)
    for _ in N
    {
        for k in 4
        {
            chain[k] ^= next()
        }

        encrypt(chain)
    }

    var sum: u64
    for i in N
    {
        var b: [4] u32 = [1, 2, 3, i]
        encrypt(b)
        sum = sum * #wrap 31 + #wrap (b[0] ^ b[1] ^ b[2] ^ b[3])
    }

    Swag.print(check[0], " ", chain[0] ^ chain[1] ^ chain[2] ^ chain[3], " ", sum, "\n")
}
