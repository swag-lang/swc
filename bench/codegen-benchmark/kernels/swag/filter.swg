const N     = 6000000
const Bands = 4

struct Band
{
    b0, b1, b2, a1, a2: f32
}

struct State
{
    x, y: f32
}

var g_In:   [N * 2] s16
var g_Out:  [N * 2] s16
var g_Seed: u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

func bandOf(at, width, gain: f32)->Band
{
    let w = 6.2831853 * at / 48000
    let s = Swag.sin(w) / (2 * width)
    let a = Swag.pow(10_f32, gain / 40)
    let d = 1 + s / a
    return Band{(1 + s * a) / d, -2 * Swag.cos(w) / d, (1 - s * a) / d, -2 * Swag.cos(w) / d, (1 - s / a) / d}
}

func limit(v: f32)->f32 => v < -1 ? -1 : v > 1 ? 1 : v

#main
{
    var level = 0_s32
    for i in N * 2
    {
        level   += cast(s32, next() % 4001) - 2000 - level / 16
        g_In[i] = cast(s16, level)
    }

    let bands:  [Bands] Band = [bandOf(90, 0.8, 5), bandOf(700, 1.2, -4), bandOf(2500, 0.9, 3), bandOf(9000, 0.7, 6)]
    var states: [2, Bands] State
    for i in N
    {
        for c in 2
        {
            var v = cast(f32, g_In[i * 2 + c]) / 32768
            for k in Bands
            {
                let b = ref bands[k]
                let s = ref states[c, k]
                let y = b.b0 * v + s.x
                s.x = b.b1 * v - b.a1 * y + s.y
                s.y = b.b2 * v - b.a2 * y
                v   = y
            }

            v = limit(v * 1.5)
            g_Out[i * 2 + c] = cast(s16, (v - v * v * v / 3) * 32767)
        }
    }

    var loud   = 0_s64
    var energy = 0_f64
    for i in N * 2
    {
        let v = cast(f64, g_Out[i]) / 32768
        energy += v * v
        loud   += g_Out[i] > 12000 or g_Out[i] < -12000 ? 1 : 0
    }

    Swag.print(loud / 1000, " ", cast(s64, energy / 1000 + 0.5), "\n")
}
