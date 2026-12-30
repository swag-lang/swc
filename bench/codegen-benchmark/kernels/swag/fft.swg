const N = 1048576_s64

struct Complex
{
    re, im: f64
}

var g_Data:  [N] Complex
var g_Turns: [N / 2] Complex
var g_Roots: [N / 2] Complex
var g_Seed:  u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

func mul(a, b: Complex)->Complex => {a.re * b.re - a.im * b.im, a.re * b.im + a.im * b.re}

func add(a, b: Complex)->Complex => {a.re + b.re, a.im + b.im}

func sub(a, b: Complex)->Complex => {a.re - b.re, a.im - b.im}

// Finds the roots of one from products of the ones at each power of two, which halve the angle of the one before.
func findTurns()
{
    var root = Complex{0, 1}
    var m    = N / 4
    while m > 0
    {
        g_Roots[m] = root
        let re = Swag.sqrt((1 + root.re) / 2)
        root = {re, root.im / (2 * re)}
        m    /= 2
    }

    g_Turns[0] = {1, 0}
    m = 1
    while m < N / 2
    {
        for k in m
        {
            g_Turns[m + k] = mul(g_Turns[k], g_Roots[m])
        }

        m *= 2
    }
}

func transform(sign: f64)
{
    var j = 0_s64
    for i in 1 until N
    {
        var bit = N >> 1
        while (j & bit) != 0
        {
            j   ^= bit
            bit >>= 1
        }

        j |= bit
        if i < j
        {
            let t = g_Data[i]
            g_Data[i] = g_Data[j]
            g_Data[j] = t
        }
    }

    var half = 1_s64
    while half < N
    {
        let step = N / 2 / half
        var at   = 0_s64
        while at < N
        {
            for k in half
            {
                var w = g_Turns[k * step]
                w.im *= sign
                let a = g_Data[at + k]
                let b = mul(g_Data[at + k + half], w)
                g_Data[at + k]        = add(a, b)
                g_Data[at + k + half] = sub(a, b)
            }

            at += 2 * half
        }

        half *= 2
    }
}

#main
{
    findTurns()
    for i in N
    {
        g_Data[i].re = cast(f64, next() % 256)
        g_Data[i].im = cast(f64, next() % 256)
    }

    transform(1)
    var top  = 1_s64
    var most = 0.0_f64
    for i in 1 until N
    {
        let e = g_Data[i].re * g_Data[i].re + g_Data[i].im * g_Data[i].im
        if e > most
        {
            most = e
            top  = i
        }
    }

    transform(-1)
    var right = 0_s64
    g_Seed = 12345
    for i in N
    {
        right += cast(s64, g_Data[i].re / N + 0.5) == next() % 256 ? 1 : 0
        right += cast(s64, g_Data[i].im / N + 0.5) == next() % 256 ? 1 : 0
    }

    Swag.print(top, " ", right, "\n")
}
