#global private

// An unoptimized function dispatches a dense switch through a jump table. The
// table target is computed in a register that dies at the jump, and the
// boundary flush before the jump must not drop it: the jump used to reload a
// stack slot that was never written and branch through stale data. The calls
// around the switch take enough registers that the target gets no register of
// its own for the whole function.

struct Triple
{
    a: u16
    b: s32
    c: s64
}

func spread(p0: s32, p1: s32, p2: Triple, p3: u8, p4: u32, p5: Triple, p6: u8, p7: u8)->s64
{
    return cast(s64, p0) + cast(s64, p1) + cast(s64, p2.a) + cast(s64, p2.b) + p2.c + cast(s64, p3) + cast(s64, p4) + cast(s64, p5.a) + cast(s64, p5.b) + p5.c + cast(s64, p6) + cast(s64, p7)
}

#[Swag.Optimize(false), Swag.NoInline]
func dispatch(selector: u32)->s64
{
    var value: s64 = spread(0, 0, {a: 1, b: 2, c: 0}, 0, 0, {a: 0, b: cast #wrap (s32, spread(0, 7, {a: 4, b: 4, c: 0}, 255, 1, {a: 6, b: 7, c: 8}, 14, 97)), c: 0}, 0, 0)
    var hash:  u64 = 11499000501868135756
    switch selector
    {
    case 0:
        value = spread(cast #wrap (s32, value), 0, {a: cast #wrap (u16, value), b: cast #wrap (s32, value), c: value}, 0, 6, {a: 1, b: 6, c: 22}, cast #wrap (u8, value), cast #wrap (u8, value))
    case 1:      value = 54
    case 9:      value = 0
    case 10:     value = value
    case 11:     value = 0
    case 12:     value = ~value
    case 13:     hash = hash * #wrap 1099511628211
    case 14:     value = 40
    case 15, 16: value = 0
    case 17:     value = 0
    case 18:
        value = spread(1, cast #wrap (s32, value), {a: cast #wrap (u16, value), b: cast #wrap (s32, value), c: value}, 175, 5, {a: cast #wrap (u16, value), b: 0, c: value}, 0, cast #wrap (u8, value))
    case 19: value = 0
    case 20, 21:
        value = spread(cast #wrap (s32, value), 9, {a: 0, b: 14, c: 9}, 83, 1, {a: cast #wrap (u16, value), b: 30, c: 29}, 255, cast #wrap (u8, value))
    case 22: value = value * #wrap value
    case 23: value = 61
    case 24:
        value = spread(0, 22, {a: 65534, b: 0, c: value}, 19, cast #wrap (u32, value), {a: 35, b: 4, c: value}, cast #wrap (u8, value), 0)
    case 25:     value = 1
    case 26:     value = 0
    case 27:     value = value
    case 28:     value = value - #wrap value
    case 29:     hash = hash * #wrap 1099511628211
    case 30:     value = 0
    case 31:     value = 0
    case 32:     value = 0
    case 33:     value = 0
    case 34:     value = 0
    case 35, 36: value = 0
    case 37, 38: value = Swag.max(123, value)
    case 39:     value = 0
    case 40:
        value = spread(5, cast #wrap (s32, value), {a: 65534, b: cast #wrap (s32, value), c: 1}, cast #wrap (u8, value), 4, {a: cast #wrap (u16, value), b: 20, c: value}, 254, cast #wrap (u8, value))
    case 41: value = 58
    case 42: value = 9
    }

    var lanes: [8] f32
    for lane in lanes
    {
        hash = (hash ^ cast #wrap (u64, cast #bit (u32, lane))) * #wrap 1099511628211
    }

    return value + #wrap cast #wrap (s64, hash)
}

#test
{
    var hash: s64 = 0
    for selector in 48
    {
        hash = hash * #wrap 31 + #wrap dispatch(cast(u32, selector))
    }

    Swag.require(hash == -2204742536841609454)
}
