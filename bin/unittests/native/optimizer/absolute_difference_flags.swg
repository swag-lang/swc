#global private

// Absolute differences compute `a - b` next to the select that the compare
// of a and b feeds, and reuse its flags. Signed and unsigned values, bytes
// and words, equal ones and a whole row of bytes must give the same distances.

#[Swag.Optimize(true), Swag.NoInline, Swag.Safety(.Overflow, false)]
func distance32(a, b: u32)->u32 => a > b ? a - b : b - a

#[Swag.Optimize(true), Swag.NoInline, Swag.Safety(.Overflow, false)]
func distance64(a, b: s64)->s64 => a > b ? a - b : b - a

#[Swag.Optimize(true), Swag.NoInline, Swag.Safety(.Overflow, false)]
func sumOfDistances(a, b: [*] const u8, count: u64)->u32
{
    var total = 0_u32
    for i in count
    {
        let x = cast(u32, a[i])
        let y = cast(u32, b[i])
        total += x > y ? x - y : y - x
    }
    return total
}

#[Swag.Optimize(true), Swag.NoInline, Swag.Safety(.Overflow, false)]
func lowerDistance(a, b: s32)->s32 => a < b ? b - a : a - b

#[Swag.Optimize(true), Swag.NoInline, Swag.Safety(.Overflow, false)]
func distance8(a, b: u8)->u8 => a > b ? a - b : b - a

#[Swag.Optimize(true), Swag.NoInline, Swag.Safety(.Overflow, false)]
func distance16(a, b: s16)->s16 => a > b ? a - b : b - a

func slowDistance(a, b: s64)->s64 => a > b ? a - b : b - a

#test
{
    let values = [0_s64, 1, 2, 100, -1, -100, 0x7FFFFFFF, 0xFFFFFFFF]
    for a in values
    {
        for b in values
        {
            let ua         = cast #wrap (u32, a)
            let ub         = cast #wrap (u32, b)
            let expected32 = ua > ub ? ua - ub : ub - ua
            Swag.require(distance32(ua, ub) == expected32)
            Swag.require(distance64(a, b) == slowDistance(a, b))
            let sa        = cast #wrap (s32, a)
            let sb        = cast #wrap (s32, b)
            let expectedS = sa < sb ? cast #wrap (s32, (cast(s64, sb) - cast(s64, sa))) : cast #wrap (s32, (cast(s64, sa) - cast(s64, sb)))
            Swag.require(lowerDistance(sa, sb) == expectedS)
        }
    }

    for i in 0 until 256
    {
        for j in 0 until 256
        {
            let x = cast(u8, i)
            let y = cast(u8, j)
            Swag.require(cast(s64, distance8(x, y)) == slowDistance(i, j))
            let wx = cast #wrap (s16, (i * 131 - 16000))
            let wy = cast #wrap (s16, (j * 127 - 16000))
            Swag.require(distance16(wx, wy) == cast #wrap (s16, slowDistance(wx, wy)))
        }
    }

    var left:  [6] u8 = [0, 255, 10, 7, 128, 3]
    var right: [6] u8 = [255, 0, 10, 9, 127, 200]
    Swag.require(sumOfDistances(ref left[0], ref right[0], 6) == 255 + 255 + 0 + 2 + 1 + 197)
}
