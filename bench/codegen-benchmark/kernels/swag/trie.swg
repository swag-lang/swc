const Words = 200000
const Nodes = 1200000

struct Node
{
    next:  [26] s32
    count: s32
}

var g_Nodes: [Nodes] Node
var g_Made:  s32 = 1
var g_Seed:  u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

func word(into: [*] u8)->s32
{
    let size = 2 + cast(s32, next() % 6)
    for i in size
    {
        into[i] = cast(u8, 'a' + (next() % 26) * (next() % 26) / 26)
    }

    into[size] = 0
    return size
}

func add(text: [*] const u8)
{
    var s  = text
    var at = 0_s32
    while s[0] != 0
    {
        let place = ref g_Nodes[at].next[s[0] - 'a']
        if deref place == 0
        {
            deref place = g_Made
            g_Made      += 1
        }

        at = deref place
        s  += 1
    }

    g_Nodes[at].count += 1
}

func find(text: [*] const u8)->s32
{
    var s  = text
    var at = 0_s32
    while s[0] != 0
    {
        at = g_Nodes[at].next[s[0] - 'a']
        if at == 0
        {
            return 0
        }

        s += 1
    }

    return g_Nodes[at].count
}

func total(at, depth: s32)->s64
{
    var sum = cast(s64, g_Nodes[at].count) * depth
    for i in 26
    {
        if g_Nodes[at].next[i] != 0
        {
            sum += total(g_Nodes[at].next[i], depth + 1)
        }
    }

    return sum
}

#main
{
    var text:        [16] u8
    var found, size: s64
    for _ in Words
    {
        size += word(ref text[0])
        add(ref text[0])
    }

    for _ in Words * 8
    {
        discard word(ref text[0])
        found += find(ref text[0])
    }

    var sum = 0_s64
    for i in 4_s32
    {
        sum += total(0, i)
    }

    Swag.print(g_Made, " ", found, " ", size, " ", sum, "\n")
}
