#global private

// A dense switch dispatches through a jump table, and the values split around
// it need edge moves on the way to its arms. Those moves used to be placed in
// front of the jump, where one of them reloaded the jump's own target register.

struct Pair
{
    low:  s64
    high: s64
}

var g_state: u64 = 4536965703389724131

func next()->u64
{
    var state = g_state
    state   ^= state >> 7
    g_state = state
    switch state & 15
    {
    default:
        return state
    }
}

func fold(base: s32, width: u16, low: s16, high: s16, limit: u16, extra: s64)->u32
{
    var hash: u64 = 2737053797400441370
    hash = (hash ^ cast #wrap (u64, low)) * #wrap 1099511628211
    var floor: s64 = Swag.min(extra, 0)
    var bias:  f32 = cast(f32, cast #wrap (s32, high > high ? base : base) & 0xFFF) - 2048.0
    var lanes: [8] f32
    var zero:  s8  = 0
    lanes[cast #wrap (u32, floor) & 7] = bias
    var none:  f32 = bias - bias
    var mixed: u8  = ((limit <= 0 and 0) ? cast #wrap (u8, 14386_u16) : cast #wrap (u8, floor) | cast #wrap (u8, base)) + #wrap ((cast #wrap (u8, base) << (cast #wrap (u8, width) & 7_u8)) % (0_u8 | 1_u8))
    var fill:  s8  = (zero <= zero ? zero : 9) >> ((cast #wrap (u8, extra) - #wrap mixed) & 7)
    var tail:  u8  = cast #wrap (u8, cast(s64, none))
    hash = (hash ^ cast #wrap (u64, fill)) * #wrap 1099511628211
    hash = (hash ^ cast #wrap (u64, tail)) * #wrap 1099511628211
    return cast #wrap (u32, hash)
}

func dispatch(key: u64, width: u16, tag: s8)->u64
{
    var hash:   u64 = 16959217854833260848
    var first:  f64 = cast(f64, cast #wrap (s32, fold(cast #wrap (s32, tag), width, cast #wrap (s16, width), cast #wrap (s16, tag), width, cast #wrap (s64, key))) & 0xFFF) - 2048.0
    var value:  s32 = cast #wrap (s32, cast(s64, first))
    var square: f64 = first * first
    var zero:   f32 = 0
    switch cast #wrap (u16, fold(cast #wrap (s32, cast(s64, square)), cast #wrap (u16, fold(value, 29, cast #wrap (s16, key), 50, width, cast #wrap (s64, key))), cast #wrap (s16, value) * #wrap cast #wrap (s16, tag), cast #wrap (s16, fold(value, 65534, cast #wrap (s16, width), 0, width, 0)), 0, 0))
    {
    case 64:
        value = 1
    }

    switch ((zero >= zero ? cast #wrap (u16, tag) : width) != 0 ? (0_u8 | cast #wrap (u8, key)) : 2) & 127
    {
    case 36:     hash = 0
    case 37:     value = 2147483647
    case 38:     value = cast #wrap (s32, fold(cast #wrap (s32, tag), width, cast #wrap (s16, width), 0, width, 60))
    case 39:     value = 0
    case 40, 41: value = 1
    case 42:     value = Swag.min(value, 1)
    case 43:     hash = 0
    case 44:     hash = 0
    case 45:     value = 2147483647
    case 46:     value = 60
    case 47:     value = 0
    case 48:     value = 2147483647
    case 49:     value = 0
    case 50:     value = 0
    case 51:     value = 0
    case 52:     value = 37
    case 53:     hash = 0
    case 54:     value = value
    case 55:     value = value
    case 56:     value = 0
    case 57, 58: value = 0
    case 59:     value = 47
    case 60:     value = 0
    case 61:     value = 0
    case 62, 63: value = 0
    case 64:     value = 0
    case 65:     hash = 0
    case 66:     hash = 0
    case 67:     hash = 0
    case 71:     value = value & cast #wrap (s32, key)
    case 73:     value = tag > 0 ? value : value
    case 74, 75: value = 0
    }

    var bytes: [64] u8
    Swag.memset(ref bytes[0], cast #wrap (u8, tag) + #wrap 0, 64)
    var pair: Pair = {low: 0, high: cast #wrap (s64, value)}
    hash = (hash ^ cast #wrap (u64, pair.high)) * #wrap 1099511628211
    return hash
}

#test
{
    var hash: u64 = 14695981039346656037
    for _ in 64
    {
        let result = dispatch(next(), cast #wrap (u16, next()), cast #wrap (s8, next()))
        hash = (hash ^ result) * #wrap 1099511628211
    }

    Swag.require(hash == 17639311202005938149)
}
