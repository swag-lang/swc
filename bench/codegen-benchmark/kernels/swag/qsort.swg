const N = 10000000

var g_A: [N] u32

func quick(lo0, hi0: s64)
{
    var lo = lo0
    var hi = hi0
    while lo < hi
    {
        let p = g_A[(lo + hi) >> 1]
        var i = lo
        var j = hi
        while i <= j
        {
            while g_A[i] < p
            {
                i += 1
            }

            while g_A[j] > p
            {
                j -= 1
            }

            if i <= j
            {
                let t = g_A[i]
                g_A[i] = g_A[j]
                g_A[j] = t
                i      += 1
                j      -= 1
            }
        }

        if j - lo < hi - i
        {
            quick(lo, j)
            lo = i
        }
        else
        {
            quick(i, hi)
            hi = j
        }
    }
}

#main
{
    var s = 12345_u32
    for i in N
    {
        s      = s * #wrap 1664525 + #wrap 1013904223
        g_A[i] = s
    }

    quick(0, N - 1)

    var c  = 0_u64
    var ok = 1
    for i in N
    {
        c += #wrap cast(u64, g_A[i]) * cast(u64, i + 1)
        if i > 0 and g_A[i - 1] > g_A[i]
        {
            ok = 0
        }
    }

    Swag.print(c, " ", ok, "\n")
}
