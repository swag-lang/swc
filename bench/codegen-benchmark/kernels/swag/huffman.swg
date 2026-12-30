const N = 8000000

struct Node
{
    weight: u32
    zero:   s32
    one:    s32
}

var g_Text:   [N] u8
var g_Packed: [N + 8] u8
var g_Back:   [N] u8
var g_Nodes:  [511] Node
var g_Codes:  [256] u64
var g_Sizes:  [256] u32
var g_Seed:   u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

// Joins the two lightest trees until one is left, and returns it.
func plant()->s32
{
    var live: [256] s32
    var count = 0_s32
    var used  = 256_s32
    for i in N
    {
        g_Nodes[g_Text[i]].weight += 1
    }

    for i in 256_s32
    {
        g_Nodes[i].zero = -1
        g_Nodes[i].one  = -1
        if g_Nodes[i].weight != 0
        {
            live[count] = i
            count       += 1
        }
    }

    while count > 1
    {
        var pair: [2] s32
        for k in 2
        {
            var least = 0_s32
            for i in 1 until count where g_Nodes[live[i]].weight < g_Nodes[live[least]].weight
            {
                least = i
            }

            pair[k]     = live[least]
            count       -= 1
            live[least] = live[count]
        }

        g_Nodes[used] = {g_Nodes[pair[0]].weight + g_Nodes[pair[1]].weight, pair[0], pair[1]}
        live[count]   = used
        count         += 1
        used          += 1
    }

    return live[0]
}

func name(at: s32, code: u64, size: u32)
{
    if g_Nodes[at].zero < 0
    {
        g_Codes[at] = code
        g_Sizes[at] = size
        return
    }

    name(g_Nodes[at].zero, code, size + 1)
    name(g_Nodes[at].one, code | 1_u64 << size, size + 1)
}

func encode()->s64
{
    var bits = 0_u64
    var held = 0_u32
    var o    = 0_s64
    for i in N
    {
        bits |= g_Codes[g_Text[i]] << held
        held += g_Sizes[g_Text[i]]
        while held >= 8
        {
            g_Packed[o] = cast(u8, bits & 0xFF)
            o           += 1
            bits        >>= 8
            held        -= 8
        }
    }

    if held != 0
    {
        g_Packed[o] = cast(u8, bits & 0xFF)
        o += 1
    }

    return o
}

func decode(root: s32)
{
    var bit = 0_u64
    for i in N
    {
        var at = root
        while g_Nodes[at].zero >= 0
        {
            at  = (g_Packed[bit >> 3] >> cast(u32, bit & 7) & 1) != 0 ? g_Nodes[at].one : g_Nodes[at].zero
            bit += 1
        }

        g_Back[i] = cast(u8, at)
    }
}

#main
{
    for i in N
    {
        let v = next() % 256
        g_Text[i] = cast(u8, (v * (next() % 256) * v) >> 16)
    }

    let root = plant()
    name(root, 0, 0)
    let size = encode()
    decode(root)
    var h = 2166136261_u32
    for i in size
    {
        h = (h ^ g_Packed[i]) * #wrap 16777619
    }

    var ok = 1
    for i in N where g_Text[i] != g_Back[i]
    {
        ok = 0
    }

    Swag.print(size, " ", h, " ", ok, "\n")
}
