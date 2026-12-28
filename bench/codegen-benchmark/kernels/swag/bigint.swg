var g_Limbs: [16384] u32
var g_Count = 1_u64

func multiply(by: u32)
{
    var carry = 0_u64
    for i in g_Count
    {
        carry      += cast(u64, g_Limbs[i]) * by
        g_Limbs[i] = cast(u32, carry & 0xFFFFFFFF)
        carry      >>= 32
    }

    if carry != 0
    {
        g_Limbs[g_Count] = cast(u32, carry)
        g_Count += 1
    }
}

func divide(by: u32)->u32
{
    var rest = 0_u64
    var i    = g_Count
    while i > 0
    {
        i          -= 1
        rest       = rest << 32 | g_Limbs[i]
        g_Limbs[i] = cast(u32, rest / by)
        rest       %= by
    }

    while g_Count > 0 and g_Limbs[g_Count - 1] == 0
    {
        g_Count -= 1
    }

    return cast(u32, rest)
}

#main
{
    g_Limbs[0] = 1
    for i in 2_u32 to 20000
    {
        multiply(i)
    }

    var digits = 0_s64
    var sum    = 0_s64
    while g_Count > 0
    {
        var part = divide(1000000000)
        for _ in 9 where g_Count > 0 or part != 0
        {
            sum    += part % 10
            part   /= 10
            digits += 1
        }
    }

    Swag.print(digits, " ", sum, "\n")
}
