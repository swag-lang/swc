const N = 100000000

var g_Flags: [N + 1] u8

#main
{
    var count = 0_u64
    var i     = 2_u64
    while i <= N
    {
        if g_Flags[i] == 0
        {
            count += 1
            var j = i * i
            while j <= N
            {
                g_Flags[j] = 1
                j += i
            }
        }

        i += 1
    }

    Swag.print(count, "\n")
}
