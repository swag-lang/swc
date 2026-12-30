const N = 200000_s32

var g_Text:   [N] u8
var g_Order:  [N] s32
var g_Rank:   [N] s32
var g_Next:   [N] s32
var g_Counts: [N + 256] s32
var g_Seed:   u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

func build()
{
    var kinds = 256_s32
    for i in kinds
    {
        g_Counts[i] = 0
    }

    for i in N
    {
        g_Rank[i] = g_Text[i]
        g_Counts[g_Text[i]] += 1
    }

    for i in 1 until kinds
    {
        g_Counts[i] += g_Counts[i - 1]
    }

    var at = N - 1
    while at >= 0
    {
        let kind = g_Rank[at]
        g_Counts[kind] -= 1
        g_Order[g_Counts[kind]] = at
        at -= 1
    }

    var k = 1_s32
    while k < N
    {
        var made = 0_s32
        for i in N - k until N
        {
            g_Next[made] = i
            made         += 1
        }

        for i in N
        {
            if g_Order[i] >= k
            {
                g_Next[made] = g_Order[i] - k
                made         += 1
            }
        }

        for i in kinds
        {
            g_Counts[i] = 0
        }

        for i in N
        {
            g_Counts[g_Rank[i]] += 1
        }

        for i in 1 until kinds
        {
            g_Counts[i] += g_Counts[i - 1]
        }

        at = N - 1
        while at >= 0
        {
            let kind = g_Rank[g_Next[at]]
            g_Counts[kind] -= 1
            g_Order[g_Counts[kind]] = g_Next[at]
            at -= 1
        }

        g_Next[g_Order[0]] = 0
        var last = 0_s32
        for i in 1 until N
        {
            let a = g_Order[i - 1]
            let b = g_Order[i]
            let x = a + k < N ? g_Rank[a + k] : -1
            let y = b + k < N ? g_Rank[b + k] : -1
            if g_Rank[a] != g_Rank[b] or x != y
            {
                last += 1
            }

            g_Next[b] = last
        }

        for i in N
        {
            g_Rank[i] = g_Next[i]
        }

        kinds = last + 1
        if kinds == N
        {
            break
        }

        k *= 2
    }
}

#main
{
    var sum = 0_u64
    for _ in 12
    {
        for i in N
        {
            if i >= 1000 and next() % 50 != 0
            {
                g_Text[i] = g_Text[i - 1000 + cast(s32, next() % 2)]
            }
            else
            {
                g_Text[i] = cast(u8, 'a' + next() % 4)
            }
        }

        build()
        var common = 0_s64
        var size   = 0_s32
        for i in N
        {
            if g_Rank[i] == 0
            {
                size = 0
                continue
            }

            let other = g_Order[g_Rank[i] - 1]
            while i + size < N and other + size < N and g_Text[i + size] == g_Text[other + size]
            {
                size += 1
            }

            common += size
            if size > 0
            {
                size -= 1
            }
        }

        sum = sum * #wrap 31 + #wrap cast(u64, common) + #wrap cast(u64, g_Order[N / 2])
    }

    Swag.print(sum, "\n")
}
