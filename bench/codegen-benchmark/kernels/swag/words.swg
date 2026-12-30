const N    = 8000000
const Most = 2000000

struct Word
{
    at, size: u32
}

var g_Text:  [N] u8
var g_Words: [Most] Word
var g_Seed:  u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

func isLetter(c: u8)->bool => (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z')
func lower(c: u8)->u8      => c >= 'A' and c <= 'Z' ? c + 32 : c

func compare(a, b: Word)->s32
{
    for i in Swag.min(a.size, b.size)
    {
        let d = cast(s32, lower(g_Text[a.at + i])) - cast(s32, lower(g_Text[b.at + i]))
        if d != 0
        {
            return d
        }
    }

    return cast(s32, a.size) - cast(s32, b.size)
}

func sortWords(lo0, hi0: s64)
{
    var lo = lo0
    var hi = hi0
    while lo < hi
    {
        let p = g_Words[(lo + hi) >> 1]
        var i = lo
        var j = hi
        while i <= j
        {
            while compare(g_Words[i], p) < 0
            {
                i += 1
            }

            while compare(g_Words[j], p) > 0
            {
                j -= 1
            }

            if i <= j
            {
                let t = g_Words[i]
                g_Words[i] = g_Words[j]
                g_Words[j] = t
                i          += 1
                j          -= 1
            }
        }

        if j - lo < hi - i
        {
            sortWords(lo, j)
            lo = i
        }
        else
        {
            sortWords(i, hi)
            hi = j
        }
    }
}

func letterOf(v: u32)->u8
{
    if v < 100
    {
        return cast(u8, 'a' + v % 5 * (v % 3 + 1))
    }

    return v < 110 ? cast(u8, 'A' + v % 12) : v < 125 ? ' ' : '.'
}

#main
{
    for i in N
    {
        g_Text[i] = letterOf(next() % 128)
    }

    var count = 0_s64
    var i     = 0_s64
    while i < N
    {
        while i < N and not isLetter(g_Text[i])
        {
            i += 1
        }

        let at = i
        while i < N and isLetter(g_Text[i])
        {
            i += 1
        }

        if i > at
        {
            g_Words[count] = Word{cast(u32, at), cast(u32, i - at)}
            count += 1
        }
    }

    sortWords(0, count - 1)

    var kinds, most, same: s64
    var sum = 0_u64
    for k in count
    {
        same  = k > 0 and compare(g_Words[k - 1], g_Words[k]) == 0 ? same + 1 : 1
        kinds += same == 1 ? 1 : 0
        most  = Swag.max(most, same)
        sum   += cast(u64, g_Words[k].size) * cast(u64, k & 1023)
    }

    Swag.print(count, " ", kinds, " ", most, " ", sum, "\n")
}
