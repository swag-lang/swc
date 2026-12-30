const N = 16000000

var g_Text:   [N] u8
var g_Packed: [N + N / 8] u8
var g_Back:   [N] u8
var g_Table:  [65536] u32
var g_Words:  [4096] [8] u8
var g_Sizes:  [4096] u32
var g_Seed:   u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

// Writes the words of a small language, the first ones being the most frequent.
func writeText()
{
    for i in 4096
    {
        g_Sizes[i] = 2 + next() % 7
        for k in 8
        {
            g_Words[i][k] = cast(u8, 'a' + next() % 26)
        }
    }

    var at = 0_s64
    while at < N
    {
        let w = ((next() % 4096) * (next() % 4096)) >> 12
        for k in g_Sizes[w] where at < N
        {
            g_Text[at] = g_Words[w][k]
            at         += 1
        }

        if at < N
        {
            g_Text[at] = ' '
            at         += 1
        }
    }
}

func read32(at: s64)->u32 => deref cast(*u32, ref g_Text[at])

func put(o: *s64, b: u8)
{
    g_Packed[deref o] = b
    deref o += 1
}

func putLength(o: *s64, count: s64)
{
    var n = count
    while n >= 255
    {
        put(o, 255)
        n -= 255
    }

    put(o, cast(u8, n))
}

func putRun(o: *s64, start, count: s64)
{
    if count >= 15
    {
        putLength(o, count - 15)
    }

    for k in count
    {
        g_Packed[deref o + k] = g_Text[start + k]
    }

    deref o += count
}

func compress()->s64
{
    var i     = 0_s64
    var start = 0_s64
    var o     = 0_s64
    while i + 12 < N
    {
        let v    = read32(i)
        let h    = (v * #wrap 2654435761) >> 16
        let from = cast(s64, g_Table[h]) - 1
        g_Table[h] = cast(u32, i + 1)
        if from < 0 or i - from > 65535 or read32(from) != v
        {
            i += 1
            continue
        }

        var size = 4_s64
        let run  = i - start
        while i + size < N - 5 and g_Text[from + size] == g_Text[i + size]
        {
            size += 1
        }

        put(ref o, cast(u8, Swag.min(run, 15) << 4 | Swag.min(size - 4, 15)))
        putRun(ref o, start, run)
        put(ref o, cast(u8, (i - from) & 0xFF))
        put(ref o, cast(u8, (i - from) >> 8))
        if size - 4 >= 15
        {
            putLength(ref o, size - 4 - 15)
        }

        i     += size
        start = i
    }

    put(ref o, cast(u8, Swag.min(N - start, 15) << 4))
    putRun(ref o, start, N - start)
    return o
}

func readLength(i: *s64)->s64
{
    var n = 0_s64
    while g_Packed[deref i] == 255
    {
        n       += 255
        deref i += 1
    }

    n       += g_Packed[deref i]
    deref i += 1
    return n
}

func expand(count: s64)->s64
{
    var i = 0_s64
    var o = 0_s64
    while i < count
    {
        let token = g_Packed[i]
        var run   = cast(s64, token >> 4)
        var size  = cast(s64, token & 15) + 4
        i += 1
        if run == 15
        {
            run += readLength(ref i)
        }

        for k in run
        {
            g_Back[o + k] = g_Packed[i + k]
        }

        i += run
        o += run
        if i >= count
        {
            break
        }

        let far = cast(s64, g_Packed[i]) | cast(s64, g_Packed[i + 1]) << 8
        i += 2
        if size == 19
        {
            size += readLength(ref i)
        }

        for k in size
        {
            g_Back[o + k] = g_Back[o + k - far]
        }

        o += size
    }

    return o
}

#main
{
    writeText()
    var count, size: s64
    for _ in 3
    {
        Swag.memset(ref g_Table[0], 0, #sizeof(#typeof(g_Table)))
        count = compress()
        size  = expand(count)
    }

    var h = 2166136261_u32
    for i in count
    {
        h = (h ^ g_Packed[i]) * #wrap 16777619
    }

    var ok = size == N ? 1 : 0
    for i in N where g_Text[i] != g_Back[i]
    {
        ok = 0
    }

    Swag.print(count, " ", h, " ", ok, "\n")
}
