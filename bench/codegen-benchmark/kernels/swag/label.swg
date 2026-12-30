const W = 1024
const H = 1024

var g_Image:   [H, W] u8
var g_Labels:  [H, W] s32
var g_Parents: [W * H / 2 + 2] s32
var g_Sizes:   [W * H / 2 + 2] s32
var g_Seed:    u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

func find(from: s32)->s32
{
    var x = from
    while g_Parents[x] != x
    {
        g_Parents[x] = g_Parents[g_Parents[x]]
        x = g_Parents[x]
    }

    return x
}

#main
{
    var sum = 0_u64
    for round in 12_u32
    {
        // Noise, then each point takes the color of the most of its square of nine.
        for y in H
        {
            for x in W
            {
                g_Image[y, x] = next() % 100 < 47 + round % 6 ? 1 : 0
            }
        }

        for y in 1 until H - 1
        {
            for x in 1 until W - 1
            {
                var n = 0
                for j in 3
                {
                    for i in 3
                    {
                        n += g_Image[y + j - 1, x + i - 1] & 1
                    }
                }

                g_Image[y, x] |= n >= 5 ? 2 : 0
            }
        }

        // A first pass gives each point the label of a neighbour, and joins the labels that meet.
        var count = 1_s32
        for y in 1 until H - 1
        {
            for x in 1 until W - 1
            {
                g_Labels[y, x] = 0
                if g_Image[y, x] & 2 == 0
                {
                    continue
                }

                let up   = g_Labels[y - 1, x]
                let left = g_Labels[y, x - 1]
                if up and left
                {
                    let a = find(up)
                    let b = find(left)
                    if a < b
                    {
                        g_Parents[b] = a
                    }
                    else
                    {
                        g_Parents[a] = b
                    }

                    g_Labels[y, x] = a < b ? a : b
                }
                else if up or left
                {
                    g_Labels[y, x] = up != 0 ? up : left
                }
                else
                {
                    g_Parents[count] = count
                    g_Labels[y, x]   = count
                    count += 1
                }
            }
        }

        Swag.memset(ref g_Sizes[0], 0, #sizeof(#typeof(g_Sizes)))

        for y in 1 until H - 1
        {
            for x in 1 until W - 1
            {
                if g_Labels[y, x]
                {
                    g_Sizes[find(g_Labels[y, x])] += 1
                }
            }
        }

        var areas   = 0_s32
        var largest = 0_s32
        for i in 1 until count
        {
            if g_Sizes[i]
            {
                areas   += 1
                largest = Swag.max(largest, g_Sizes[i])
            }
        }

        sum = sum * #wrap 31 + #wrap cast(u64, areas) * 1000003 + #wrap cast(u64, largest)
    }

    Swag.print(sum, "\n")
}
