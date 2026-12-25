const M    = 31
const Most = 200000

struct Node
{
    count:  s32
    leaf:   bool
    keys:   [M] u32
    values: [M] u32
    kids:   [M + 1] maybe *Node
}

var g_Nodes: [Most] Node
var g_Made:  s32
var g_Seed:  u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * 1664525 + 1013904223
    return g_Seed >> 8
}

func make(leaf: bool)->*Node
{
    let n = ref g_Nodes[g_Made]
    g_Made += 1
    n.leaf = leaf
    return n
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
    let left  = unwrap n.kids[at]
    let right = make(left.leaf)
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
    n.kids[at + 1] = right
    n.count += 1
}

func insert(root: *Node, key, value: u32)->*Node
{
    var top = root
    if root.count == M
    {
        top         = make(false)
        top.kids[0] = root
        split(top, 0)
    }

    var n = top
    while true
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

        if (unwrap n.kids[at]).count == M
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

        n = unwrap n.kids[at]
    }

    return top
}

func find(root: *const Node, key: u32)->maybe *const u32
{
    var n = root
    while true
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

        n = unwrap n.kids[at]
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
            sum = walk(unwrap n.kids[i], sum)
        }

        sum = sum * 31 + (n.keys[i] ^ n.values[i])
    }

    return n.leaf ? sum : walk(unwrap n.kids[n.count], sum)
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
    for 1000000
    {
        let v = find(root, next() % 2000000)
        if v
        {
            found += 1
            sum   += deref v
        }
    }

    for 10
    {
        sum = walk(root, sum)
    }

    Swag.print(g_Made, " ", found, " ", sum, "\n")
}
