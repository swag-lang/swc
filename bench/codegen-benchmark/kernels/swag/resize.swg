const W = 640
const H = 480

var g_From: [W * H * 4] u8
var g_To:   [1280 * 960 * 4] u8

#main
{
    var seed = 12345_u32
    var sum  = 0_u32
    for i in W * H * 4
    {
        seed      = seed * #wrap 1664525 + #wrap 1013904223
        g_From[i] = cast #wrap(u8, cast(u32, i >> 4) + (seed >> 28))
    }

    for turn in 16_u32
    {
        // Each pixel mixes the four around its place, with weights on 8 bits.
        let w = 800 + turn * 32
        let h = 600 + turn * 24
        for y in h
        {
            let fy   = cast(s32, y * ((H - 1) << 8) / h)
            let wy   = fy & 255
            let a    = cast(u64, fy >> 8) * W * 4
            let b    = a + W * 4
            let row  = y * w * 4
            let step = cast(s32, ((W - 1) << 16) / w)
            var fx   = 0_s32
            for x in w
            {
                let x0 = cast(u64, fx >> 16) * 4
                let wx = (fx >> 8) & 255
                for c in 4_u32
                {
                    let top = g_From[a + x0 + c] * (256 - wx) + g_From[a + x0 + 4 + c] * wx
                    let low = g_From[b + x0 + c] * (256 - wx) + g_From[b + x0 + 4 + c] * wx
                    g_To[row + x * 4 + c] = cast(u8, (top * (256 - wy) + low * wy + 32768) >> 16)
                }

                fx += step
            }
        }

        var i = 0_u64
        while i < w * h * 4
        {
            sum = sum * #wrap 31 + #wrap g_To[i]
            i   += 997
        }
    }

    Swag.print(sum, "\n")
}
