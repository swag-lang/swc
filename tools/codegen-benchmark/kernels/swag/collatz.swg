#main
{
    var best  = 0_u64
    var bestn = 0_u64
    var n     = 1_u64
    while n < 6000000
    {
        var x = n
        var s = 0_u64
        while x != 1
        {
            if (x & 1) == 1
            {
                x = 3 * x + 1
            }
            else
            {
                x = x >> 1
            }

            s += 1
        }

        if s > best
        {
            best  = s
            bestn = n
        }

        n += 1
    }

    Swag.print(bestn, " ", best, "\n")
}
