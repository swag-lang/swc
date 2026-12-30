const W = 1280
const H = 720

var g_Image: [W * H * 4] u8
var g_Back:  [W * H * 4] u8
var g_Luma:  [W * H] u8
var g_Blue:  [W * H / 4] u8
var g_Red:   [W * H / 4] u8

func clamp(x: s32)->u8 => cast(u8, x < 0 ? 0 : x > 255 ? 255 : x)

func split()
{
    for y in H
    {
        for x in W
        {
            let p = cast([*] const u8, ref g_Image[(y * W + x) * 4])
            g_Luma[y * W + x] = cast #wrap(u8, (66 * cast(s32, p[0]) + 129 * cast(s32, p[1]) + 25 * cast(s32, p[2]) + 128) / 256 + 16)
        }
    }

    for y in H / 2
    {
        for x in W / 2
        {
            let p = cast([*] const u8, ref g_Image[(y * W + x) * 8])
            let q = p + W * 4
            let r = cast(s32, p[0]) + p[4] + q[0] + q[4]
            let g = cast(s32, p[1]) + p[5] + q[1] + q[5]
            let b = cast(s32, p[2]) + p[6] + q[2] + q[6]
            g_Blue[y * W / 2 + x] = cast #wrap(u8, ((-38 * r - 74 * g + 112 * b + 512) >> 10) + 128)
            g_Red[y * W / 2 + x]  = cast #wrap(u8, ((112 * r - 94 * g - 18 * b + 512) >> 10) + 128)
        }
    }
}

func join()
{
    for y in H
    {
        for x in W
        {
            let half = y / 2 * (W / 2) + x / 2
            let c    = 298 * (cast(s32, g_Luma[y * W + x]) - 16) + 128
            let d    = cast(s32, g_Blue[half]) - 128
            let e    = cast(s32, g_Red[half]) - 128
            let p    = cast([*] u8, ref g_Back[(y * W + x) * 4])
            p[0] = clamp((c + 409 * e) >> 8)
            p[1] = clamp((c - 100 * d - 208 * e) >> 8)
            p[2] = clamp((c + 516 * d) >> 8)
            p[3] = 255
        }
    }
}

#main
{
    for i in cast(u64, W * H)
    {
        g_Image[i * 4]     = cast #wrap(u8, i * 3)
        g_Image[i * 4 + 1] = cast #wrap(u8, i / W + i)
        g_Image[i * 4 + 2] = cast #wrap(u8, (i * i) >> 8)
        g_Image[i * 4 + 3] = 255
    }

    var sum = 0_u64
    for round in 60
    {
        split()
        join()
        var i = cast(u64, round)
        while i < W * H * 4
        {
            sum = sum * #wrap 31 + #wrap g_Back[i]
            i   += 997
        }

        g_Image[round * 5000] ^= 255
    }

    Swag.print(sum, "\n")
}
