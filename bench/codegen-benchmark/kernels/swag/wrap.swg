const N = 300000

var g_Sizes:  [N] s32
var g_Ends:   [N + 1] s32
var g_Cost:   [N + 1] s32
var g_Breaks: [N + 1] s32
var g_Seed:   u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

#main
{
    for i in N
    {
        g_Sizes[i] = 1 + cast(s32, next() % 6 + next() % 5)
        if i % 97 == 96
        {
            g_Sizes[i] = -g_Sizes[i]
        }
    }

    var sum   = 0_u64
    var lines = 0_s64
    var width = 60_s32
    while width < 140
    {
        // The words of a paragraph go in the lines whose empty ends have the least sum of squares, but for the last line.
        var first = 0_s64
        while first < N
        {
            var last = first
            while last < N and g_Sizes[last] > 0
            {
                last += 1
            }

            last += last < N ? 1 : 0
            let count = last - first
            g_Cost[0] = 0
            g_Ends[0] = 0
            for i in 1 to count
            {
                g_Ends[i] = g_Ends[i - 1] + Swag.abs(g_Sizes[first + i - 1]) + 1
                var best = Swag.S32.Max
                var from = 0_s32
                var j    = i
                while j > 0
                {
                    j -= 1
                    let empty = width - (g_Ends[i] - g_Ends[j] - 1)
                    if empty < 0
                    {
                        break
                    }

                    let total = g_Cost[j] + (i == count ? 0 : empty * empty)
                    if total < best
                    {
                        best = total
                        from = cast(s32, j)
                    }
                }

                g_Cost[i]   = best
                g_Breaks[i] = from
            }

            var at = count
            while at > 0
            {
                lines += 1
                at    = g_Breaks[at]
            }

            sum   = sum * #wrap 31 + #wrap cast(u64, g_Cost[count])
            first = last
        }

        width += 4
    }

    Swag.print(lines, " ", sum, "\n")
}
