const N = 32000000

var g_Data:  [N] u8
var g_Table: [8] [256] u32
var g_Seed:  u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

func crc(from, size: u64)->u32
{
    var c = 0xFFFFFFFF_u32
    var p = cast([*] const u8, ref g_Data[from])
    var n = size
    while n >= 8
    {
        let a = deref cast([*] const u32, p) ^ c
        let b = deref cast([*] const u32, p + 4)
        c = g_Table[7][a & 255] ^ g_Table[6][(a >> 8) & 255] ^ g_Table[5][(a >> 16) & 255] ^ g_Table[4][a >> 24] ^
            g_Table[3][b & 255] ^ g_Table[2][(b >> 8) & 255] ^ g_Table[1][(b >> 16) & 255] ^ g_Table[0][b >> 24]
        p += 8
        n -= 8
    }

    for i in n
    {
        c = (c >> 8) ^ g_Table[0][(c ^ p[i]) & 255]
    }

    return ~c
}

#main
{
    for i in 256
    {
        var c = cast(u32, i)
        for _ in 8
        {
            c = c & 1 ? (c >> 1) ^ 0xEDB88320 : c >> 1
        }

        g_Table[0][i] = c
    }

    for i in 256
    {
        for k in 1 until 8
        {
            let before = g_Table[k - 1][i]
            g_Table[k][i] = (before >> 8) ^ g_Table[0][before & 255]
        }
    }

    for i in N
    {
        g_Data[i] = cast #wrap(u8, next())
    }

    var sum: u64
    for i in 12_u64
    {
        sum = sum * #wrap 31 + #wrap crc(i, N - i * 3)
    }

    Swag.print(sum, "\n")
}
