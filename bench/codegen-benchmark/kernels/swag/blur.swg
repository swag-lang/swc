const Width  = 1920_s64
const Height = 1080_s64

struct Pixel
{
    r, g, b, a: u8
}

var g_Image: [Width * Height] Pixel
var g_Other: [Width * Height] Pixel

const Weights: [5] u32 = [1, 4, 6, 4, 1]

func clampTo(v, most: s64)->s64 => v < 0 ? 0 : v > most ? most : v

// Five weights that add to 16, along `dx` or `dy`.
func blur(into: [*] Pixel, from: [*] const Pixel, width, height, dx, dy: s64)
{
    for y in height
    {
        for x in width
        {
            var r = 8_u32
            var g = 8_u32
            var b = 8_u32
            var a = 8_u32
            for k in 5_s64
            {
                let p = from[clampTo(y + (k - 2) * dy, height - 1) * width + clampTo(x + (k - 2) * dx, width - 1)]
                r += p.r * Weights[k]
                g += p.g * Weights[k]
                b += p.b * Weights[k]
                a += p.a * Weights[k]
            }

            into[y * width + x] = Pixel{cast(u8, r >> 4), cast(u8, g >> 4), cast(u8, b >> 4), cast(u8, a >> 4)}
        }
    }
}

func mixOne(front, back: u8, a: u32)->u8 => cast(u8, (front * a + back * (255 - a) + 127) / 255)

// Mixes `from` over `into` as a window over another one.
func mix(into: [*] Pixel, from: [*] const Pixel, count: s64)
{
    for i in count
    {
        let a = cast(u32, from[i].a)
        into[i].r = mixOne(from[i].r, into[i].r, a)
        into[i].g = mixOne(from[i].g, into[i].g, a)
        into[i].b = mixOne(from[i].b, into[i].b, a)
        into[i].a = cast(u8, a + into[i].a * (255 - a) / 255)
    }
}

#main
{
    var s = 1_u32
    for i in Width * Height
    {
        s = s * #wrap 1664525 + #wrap 1013904223
        g_Image[i] = Pixel{cast(u8, s >> 24), cast(u8, s >> 16 & 0xFF), cast(u8, i >> 3 & 0xFF), cast(u8, (i / Width) & 0xFF)}
    }

    for _ in 6
    {
        blur(ref g_Other[0], ref g_Image[0], Width, Height, 1, 0)
        blur(ref g_Image[0], ref g_Other[0], Width, Height, 0, 1)
        mix(ref g_Image[0], ref g_Other[0], Width * Height)
    }

    var h = 1469598103934665603_u64
    for i in Width * Height
    {
        let p = g_Image[i]
        h = (h ^ (cast(u32, p.r) | cast(u32, p.g) << 8 | cast(u32, p.b) << 16 | cast(u32, p.a) << 24)) * #wrap 1099511628211
    }

    Swag.print(h, "\n")
}
