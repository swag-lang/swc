const Most = 4096

enum Kind
{
    Number
    X
    Y
    Add
    Sub
    Mul
    Less
    If
    Negate
}

struct Node
{
    kind:    Kind
    value:   s64
    a, b, c: maybe *const Node
}

var g_Nodes: [Most] Node
var g_Made:  s32
var g_Seed:  u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

func tree(depth: s32)->*const Node
{
    let n = ref g_Nodes[g_Made]
    g_Made += 1
    let pick = next() % 16
    if depth == 0
    {
        n.kind  = pick < 6 ? .X : pick < 11 ? .Y : .Number
        n.value = cast(s64, next() % 100) - 50
        return n
    }

    n.kind = pick < 5 ? .Add : pick < 8 ? .Sub : pick < 11 ? .Mul : pick < 13 ? .If : pick < 14 ? .Negate : .Less
    n.a    = tree(depth - 1)
    if n.kind != .Negate
    {
        n.b = tree(depth - 1)
    }

    if n.kind == .If
    {
        n.c = tree(depth - 1)
    }

    return n
}

func eval(n: *const Node, x, y: s64)->s64
{
    switch n.kind
    {
    case .Number: return n.value
    case .X:      return x
    case .Y:      return y
    case .Add:    return eval(unwrap n.a, x, y) + eval(unwrap n.b, x, y)
    case .Sub:    return eval(unwrap n.a, x, y) - eval(unwrap n.b, x, y)
    case .Mul:    return (eval(unwrap n.a, x, y) * eval(unwrap n.b, x, y)) % 1000003
    case .Less:   return eval(unwrap n.a, x, y) < eval(unwrap n.b, x, y) ? 1 : 0
    case .If:     return eval(unwrap n.a, x, y) > 0 ? eval(unwrap n.b, x, y) : eval(unwrap n.c, x, y)
    case .Negate: return -eval(unwrap n.a, x, y)
    }
}

#main
{
    let root = tree(7)
    var sum: u64
    for y in 600_s64
    {
        for x in 600_s64
        {
            sum = sum * #wrap 31 + #wrap cast #bit(u64, eval(root, x - 300, y - 300))
        }
    }

    Swag.print(g_Made, " ", sum, "\n")
}
