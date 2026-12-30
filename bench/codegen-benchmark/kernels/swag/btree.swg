const M    = 31
const Most = 200000

struct Node
{
    count:  s32
    leaf:   bool
    keys:   [M] u32
    values: [M] u32
    kids:   [M + 1] u32
}

var g_Nodes: [Most] Node
var g_Made:  u32
var g_Seed:  u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

func make(leaf: bool)->u32
{
    let index = g_Made
    g_Nodes[index].leaf = leaf
    g_Made              += 1
    return index
}

func place(n: *const Node, key: u32)->s32
{
    var low  = 0_s32
    var high = n.count
    while low < high
    {
        let mid = (low + high) / 2
        if n.keys[mid] < key
        {
            low = mid + 1
        }
        else
        {
            high = mid
        }
    }

    return low
}

func split(n: *Node, at: s32)
{
    const Half = M / 2
    let left  = ref g_Nodes[n.kids[at]]
    let index = make(left.leaf)
    let right = ref g_Nodes[index]
    right.count = M - Half - 1
    for i in right.count
    {
        right.keys[i]   = left.keys[Half + 1 + i]
        right.values[i] = left.values[Half + 1 + i]
    }

    if not left.leaf
    {
        for i in right.count + 1
        {
            right.kids[i] = left.kids[Half + 1 + i]
        }
    }

    left.count = Half
    var i = n.count
    while i > at
    {
        n.keys[i]     = n.keys[i - 1]
        n.values[i]   = n.values[i - 1]
        n.kids[i + 1] = n.kids[i]
        i -= 1
    }

    n.keys[at]     = left.keys[Half]
    n.values[at]   = left.values[Half]
    n.kids[at + 1] = index
    n.count += 1
}

func insert(root, key, value: u32)->u32
{
    var top = root
    if g_Nodes[root].count == M
    {
        top                  = make(false)
        g_Nodes[top].kids[0] = root
        split(ref g_Nodes[top], 0)
    }

    var n = ref g_Nodes[top]
    for
    {
        var at = place(n, key)
        if at < n.count and n.keys[at] == key
        {
            n.values[at] += value
            break
        }

        if n.leaf
        {
            var i = n.count
            while i > at
            {
                n.keys[i]   = n.keys[i - 1]
                n.values[i] = n.values[i - 1]
                i -= 1
            }

            n.keys[at]   = key
            n.values[at] = value
            n.count      += 1
            break
        }

        if g_Nodes[n.kids[at]].count == M
        {
            split(n, at)
            if n.keys[at] == key
            {
                n.values[at] += value
                break
            }

            if n.keys[at] < key
            {
                at += 1
            }
        }

        n = ref g_Nodes[n.kids[at]]
    }

    return top
}

func find(root: *const Node, key: u32)->maybe *const u32
{
    var n = root
    for
    {
        let at = place(n, key)
        if at < n.count and n.keys[at] == key
        {
            return ref n.values[at]
        }

        if n.leaf
        {
            break
        }

        n = ref g_Nodes[n.kids[at]]
    }

    return null
}

func walk(n: *const Node, before: u64)->u64
{
    var sum = before
    for i in n.count
    {
        if not n.leaf
        {
            sum = walk(ref g_Nodes[n.kids[i]], sum)
        }

        sum = sum * #wrap 31 + #wrap (n.keys[i] ^ n.values[i])
    }

    return n.leaf ? sum : walk(ref g_Nodes[n.kids[n.count]], sum)
}

#main
{
    var root = make(true)
    for i in 1000000_u32
    {
        root = insert(root, next() % 2000000, i)
    }

    var found: u64
    var sum:   u64
    for _ in 1000000
    {
        let v = find(ref g_Nodes[root], next() % 2000000)
        if v
        {
            found += 1
            sum   += deref v
        }
    }

    for _ in 10
    {
        sum = walk(ref g_Nodes[root], sum)
    }

    Swag.print(g_Made, " ", found, " ", sum, "\n")
}
