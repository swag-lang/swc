enum Operation: u8
{
    Set
    Move
    Add
    Mul
    And
    Half
    AddImm
    Load
    Store
    Jump
    IfLess
    IfZero
    Call
    Return
    Stop
}

struct Code
{
    op:      Operation
    a, b, c: u8
    imm:     s32
}

// Counts the primes under 5,000,000 with a sieve, then sums the steps of `x = x * 3 + 1` and `x = x / 2` by a call.
const Program: [41] Code = [
    {.Set,    0,  0,  0,  0},
    {.Set,    1,  0,  0,  5000000},
    {.Set,    2,  0,  0,  2},
    {.Set,    3,  0,  0,  1},
    {.Load,   4,  2,  0,  0},
    {.IfZero, 4,  0,  0,  7},
    {.Jump,   0,  0,  0,  12},
    {.AddImm, 0,  0,  0,  1},
    {.Add,    5,  2,  2,  0},
    {.IfLess, 5,  1,  0,  11},
    {.Jump,   0,  0,  0,  12},
    {.Jump,   0,  0,  0,  15},
    {.AddImm, 2,  2,  0,  1},
    {.IfLess, 2,  1,  0,  4},
    {.Jump,   0,  0,  0,  18},
    {.Store,  3,  5,  0,  0},
    {.Add,    5,  5,  2,  0},
    {.Jump,   0,  0,  0,  9},
    {.Set,    6,  0,  0,  1},
    {.Set,    7,  0,  0,  300000},
    {.Set,    8,  0,  0,  0},
    {.Set,    12, 0,  0,  1},
    {.Move,   9,  6,  0,  0},
    {.Call,   0,  0,  0,  28},
    {.Add,    8,  8,  10, 0},
    {.AddImm, 6,  6,  0,  1},
    {.IfLess, 6,  7,  0,  22},
    {.Stop,   0,  0,  0,  0},
    {.Set,    10, 0,  0,  0},
    {.Set,    13, 0,  0,  1},
    {.Set,    14, 0,  0,  3},
    {.IfLess, 13, 9,  0,  33},
    {.Return, 0,  0,  0,  0},
    {.AddImm, 10, 10, 0,  1},
    {.And,    11, 9,  12, 0},
    {.IfZero, 11, 0,  0,  39},
    {.Mul,    9,  9,  14, 0},
    {.AddImm, 9,  9,  0,  1},
    {.Jump,   0,  0,  0,  31},
    {.Half,   9,  9,  0,  0},
    {.Jump,   0,  0,  0,  31}]

var g_Memory: [5000001] s64
var g_R:      [16] s64

func run()->u64
{
    var pc    = 0_s64
    var back  = 0_s64
    var count = 0_u64
    while true
    {
        let i = Program[pc]
        pc    += 1
        count += 1
        switch i.op
        {
        case .Set:
            g_R[i.a] = i.imm

        case .Move:
            g_R[i.a] = g_R[i.b]

        case .Add:
            g_R[i.a] = g_R[i.b] + g_R[i.c]

        case .Mul:
            g_R[i.a] = g_R[i.b] * g_R[i.c]

        case .And:
            g_R[i.a] = g_R[i.b] & g_R[i.c]

        case .Half:
            g_R[i.a] = g_R[i.b] >> 1

        case .AddImm:
            g_R[i.a] = g_R[i.b] + i.imm

        case .Load:
            g_R[i.a] = g_Memory[g_R[i.b] + i.imm]

        case .Store:
            g_Memory[g_R[i.b] + i.imm] = g_R[i.a]

        case .Jump:
            pc = i.imm

        case .IfLess:
            if g_R[i.a] < g_R[i.b]
            {
                pc = i.imm
            }

        case .IfZero:
            if g_R[i.a] == 0
            {
                pc = i.imm
            }

        case .Call:
            back = pc
            pc   = i.imm

        case .Return:
            pc = back

        case .Stop:
            return count
        }
    }

    return count
}

#main
{
    let count = run()
    Swag.print(g_R[0], " ", g_R[8], " ", count, "\n")
}
