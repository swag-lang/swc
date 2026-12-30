const Items = 1500
const Room  = 100000

var g_Best:   [Room + 1] s32
var g_Weight: [Items] s32
var g_Value:  [Items] s32
var g_Seed:   u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

#main
{
    for i in Items
    {
        g_Weight[i] = cast(s32, next() % 400) + 20
        g_Value[i]  = g_Weight[i] * 3 + cast(s32, next() % 200)
    }

    for i in Items
    {
        var room = cast(s32, Room)
        while room >= g_Weight[i]
        {
            let total = g_Best[room - g_Weight[i]] + g_Value[i]
            if total > g_Best[room]
            {
                g_Best[room] = total
            }

            room -= 1
        }
    }

    var sum = 0_u64
    for i in Room + 1
    {
        sum = sum * #wrap 31 + #wrap cast(u64, g_Best[i])
    }

    Swag.print(g_Best[Room], " ", sum, "\n")
}
