const Keys = 200000

struct Node
{
    key, rank, left, right: u32
}

var g_Nodes: [Keys + 1] Node
var g_Used:  u32
var g_Seed:  u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

func insert(at, key: u32)->u32
{
    if at == 0
    {
        g_Used += 1
        g_Nodes[g_Used] = {key, next(), 0, 0}
        return g_Used
    }

    let n = ref g_Nodes[at]
    if key < n.key
    {
        let l = insert(n.left, key)
        n.left = l
        if g_Nodes[l].rank > n.rank
        {
            n.left = g_Nodes[l].right
            g_Nodes[l].right = at
            return l
        }
    }
    else if key > n.key
    {
        let r = insert(n.right, key)
        n.right = r
        if g_Nodes[r].rank > n.rank
        {
            n.right         = g_Nodes[r].left
            g_Nodes[r].left = at
            return r
        }
    }

    return at
}

func merge(a, b: u32)->u32
{
    if a == 0
    {
        return b
    }

    if b == 0
    {
        return a
    }

    if g_Nodes[a].rank > g_Nodes[b].rank
    {
        g_Nodes[a].right = merge(g_Nodes[a].right, b)
        return a
    }

    g_Nodes[b].left = merge(a, g_Nodes[b].left)
    return b
}

func erase(at, key: u32)->u32
{
    if at == 0
    {
        return 0
    }

    let n = ref g_Nodes[at]
    if key == n.key
    {
        return merge(n.left, n.right)
    }

    if key < n.key
    {
        n.left = erase(n.left, key)
    }
    else
    {
        n.right = erase(n.right, key)
    }

    return at
}

func has(root, key: u32)->bool
{
    var at = root
    while at != 0 and g_Nodes[at].key != key
    {
        at = key < g_Nodes[at].key ? g_Nodes[at].left : g_Nodes[at].right
    }

    return at != 0
}

func walk(at: u32, h: u64)->u64
{
    return at == 0 ? h : walk(g_Nodes[at].right, walk(g_Nodes[at].left, h) * #wrap 31 + #wrap g_Nodes[at].key)
}

#main
{
    var root  = 0_u32
    var found = 0_s64
    for _ in Keys
    {
        root = insert(root, next() % 400000)
    }

    for _ in 1000000
    {
        found += has(root, next() % 400000) ? 1 : 0
    }

    for _ in Keys
    {
        root = erase(root, next() % 400000)
    }

    Swag.print(g_Used, " ", found, " ", walk(root, 0), "\n")
}
