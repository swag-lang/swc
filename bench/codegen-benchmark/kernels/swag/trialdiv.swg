#main
{
    var count = 0_u64
    var n     = 2_u64
    while n < 1500000
    {
        var prime = true
        var d     = 2_u64
        while d * d <= n
        {
            if n % d == 0
            {
                prime = false
                break
            }

            d += 1
        }

        if prime
        {
            count += 1
        }

        n += 1
    }

    Swag.print(count, "\n")
}
