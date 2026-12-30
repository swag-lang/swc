const N       = 4000000
const Letters = "etaoin shrdlu.,\n0123456789@ab"

const Patterns: [6] string = ["[a-z]+@[a-z]+", "th?e", "[0-9]+\\.[0-9]*", "a.*b", "s[aeiou]+n?t", "[0-9][0-9][0-9]+ [a-z]"]

var g_Text: [N + 1] u8
var g_Seed: u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

// Letters, `.`, ranges such as `[a-f]`, and `*`, `+` and `?` after one of them.
struct Item
{
    at:   [*] const u8
    size: s32
}

func itemOf(p: [*] const u8)->Item
{
    var it = Item{p, 1}
    if p[0] == '['
    {
        while p[it.size - 1] != ']'
        {
            it.size += 1
        }
    }

    return it
}

func accepts(it: Item, c: u8)->bool
{
    if c == 0
    {
        return false
    }

    if it.at[0] == '.'
    {
        return c != '\n'
    }

    if it.at[0] != '['
    {
        return it.at[0] == c
    }

    var i = 1_s32
    while i < it.size - 1
    {
        if it.at[i + 1] == '-' and i + 2 < it.size - 1
        {
            if c >= it.at[i] and c <= it.at[i + 2]
            {
                return true
            }

            i += 2
        }
        else if it.at[i] == c
        {
            return true
        }

        i += 1
    }

    return false
}

// Returns the length of the match, or -1.
func find(p, s: [*] const u8)->s64
{
    if p[0] == 0
    {
        return 0
    }

    let it   = itemOf(p)
    let many = p[it.size]
    if many == '*' or many == '+' or many == '?'
    {
        var most  = 0_s64
        let least = many == '+' ? 1_s64 : 0
        let limit = many == '?' ? 1_s64 : 1000
        while most < limit and accepts(it, s[most])
        {
            most += 1
        }

        while most >= least
        {
            let rest = find(p + it.size + 1, s + most)
            if rest >= 0
            {
                return most + rest
            }

            most -= 1
        }

        return -1
    }

    if not accepts(it, s[0])
    {
        return -1
    }

    let rest = find(p + it.size, s + 1)
    return rest < 0 ? -1 : rest + 1
}

#main
{
    for i in N
    {
        g_Text[i] = Letters[next() % 29]
    }

    var sum   = 0_u64
    var found = 0_s64
    for pattern in Patterns
    {
        var i = 0_s64
        while i < N
        {
            let size = find(cast([*] const u8, pattern), cast([*] const u8, ref g_Text[i]))
            if size > 0
            {
                found += 1
                sum   = sum * #wrap 31 + #wrap cast(u64, i ^ size)
                i     += size
            }
            else
            {
                i += 1
            }
        }
    }

    Swag.print(found, " ", sum, "\n")
}
