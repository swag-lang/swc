const W = 2000
const H = 1500

var g_Image: [H] [W] u8
var g_Out:   [H] [W] u8
var g_Seed:  u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

func order(a, b: *u8)
{
    let x = deref a
    let y = deref b
    deref a = Swag.min(x, y)
    deref b = Swag.max(x, y)
}

#main
{
    for y in H
    {
        for x in W
        {
            g_Image[y][x] = next() % 8 == 0 ? cast #wrap(u8, next()) : cast #wrap(u8, (x + y) / 4)
        }
    }

    for _ in 20
    {
        for y in 1 until H - 1
        {
            for x in 1 until W - 1
            {
                var a = g_Image[y - 1][x - 1]
                var b = g_Image[y - 1][x]
                var c = g_Image[y - 1][x + 1]
                var d = g_Image[y][x - 1]
                var e = g_Image[y][x]
                var f = g_Image[y][x + 1]
                var g = g_Image[y + 1][x - 1]
                var h = g_Image[y + 1][x]
                var i = g_Image[y + 1][x + 1]
                order(ref a, ref b)
                order(ref b, ref c)
                order(ref a, ref b)
                order(ref d, ref e)
                order(ref e, ref f)
                order(ref d, ref e)
                order(ref g, ref h)
                order(ref h, ref i)
                order(ref g, ref h)
                var most  = Swag.max(Swag.max(a, d), g)
                var least = Swag.min(Swag.min(c, f), i)
                order(ref b, ref e)
                e = Swag.min(e, h)
                e = Swag.max(b, e)
                order(ref most, ref least)
                e = Swag.min(e, least)
                g_Out[y][x] = Swag.max(most, e)
            }
        }

        for y in 1 until H - 1
        {
            for x in 1 until W - 1
            {
                g_Image[y][x] = g_Out[y][x]
            }
        }
    }

    var sum: u64
    for y in H
    {
        for x in W
        {
            sum = sum * #wrap 31 + #wrap g_Image[y][x]
        }
    }

    Swag.print(sum, "\n")
}
