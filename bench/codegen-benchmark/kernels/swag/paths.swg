const Side  = 1024_s64
const Cells = Side * Side

var g_Cost:  [Cells] u8
var g_Best:  [Cells] u32
var g_Heap:  [4 * Cells] u64     // Distance in the high half, cell in the low one
var g_Count: s64

func push(v: u64)
{
    var i = g_Count
    g_Count += 1
    while i > 0
    {
        let up = (i - 1) >> 1
        if g_Heap[up] <= v
        {
            break
        }

        g_Heap[i] = g_Heap[up]
        i         = up
    }

    g_Heap[i] = v
}

func pop()->u64
{
    let top = g_Heap[0]
    g_Count -= 1
    let v = g_Heap[g_Count]
    var i = 0_s64
    for
    {
        var k = 2 * i + 1
        if k >= g_Count
        {
            break
        }

        if k + 1 < g_Count and g_Heap[k + 1] < g_Heap[k]
        {
            k += 1
        }

        if g_Heap[k] >= v
        {
            break
        }

        g_Heap[i] = g_Heap[k]
        i         = k
    }

    g_Heap[i] = v
    return top
}

func visit(cell: s64, from: u32)
{
    if g_Cost[cell] == 0
    {
        return
    }

    let d = from + g_Cost[cell]
    if d < g_Best[cell]
    {
        g_Best[cell] = d
        push(cast(u64, d) << 32 | cast(u64, cell))
    }
}

func search(start, goal: s64)->u32
{
    for i in Cells
    {
        g_Best[i] = 0xFFFFFFFF
    }

    g_Count       = 0
    g_Best[start] = 0
    push(cast(u64, start))
    while g_Count > 0
    {
        let v    = pop()
        let d    = cast(u32, v >> 32)
        let cell = cast(s64, v & 0xFFFFFFFF)
        if cell == goal
        {
            return d
        }

        if d > g_Best[cell]
        {
            continue
        }

        let x = cell & (Side - 1)
        if x > 0
        {
            visit(cell - 1, d)
        }

        if x < Side - 1
        {
            visit(cell + 1, d)
        }

        if cell >= Side
        {
            visit(cell - Side, d)
        }

        if cell < Cells - Side
        {
            visit(cell + Side, d)
        }
    }

    return 0
}

#main
{
    var s = 7_u32
    for i in Cells
    {
        s = s * #wrap 1664525 + #wrap 1013904223
        let v = s >> 16
        g_Cost[i] = v % 4 == 0 ? 0 : cast(u8, 1 + v % 9)
    }

    var sum   = 0_u64
    var found = 0
    for i in 8_s64
    {
        let start = 517 * Side + 13 + i * 40
        let goal  = (60 + i * 110) * Side + 990 - i * 7
        g_Cost[start] = 1
        g_Cost[goal]  = 1
        let d = search(start, goal)
        sum   = sum * #wrap 31 + #wrap d
        found += d != 0 ? 1 : 0
    }

    Swag.print(sum, " ", found, "\n")
}
