const N = 10_s32

#main
{
    var perm1, count, perm: [N] s32
    var most  = 0_s32
    var r     = N
    var sum   = 0_s64
    var index = 0_s64
    for i in N
    {
        perm1[i] = i
    }

    while true
    {
        while r != 1
        {
            count[r - 1] = r
            r -= 1
        }

        for i in N
        {
            perm[i] = perm1[i]
        }

        var flips = 0_s32
        var last  = perm[0]
        while last != 0
        {
            var i = 0_s32
            var j = last
            while i < j
            {
                let t = perm[i]
                perm[i] = perm[j]
                perm[j] = t
                i       += 1
                j       -= 1
            }

            flips += 1
            last  = perm[0]
        }

        most = Swag.max(most, flips)
        sum  += index % 2 == 0 ? flips : -flips
        while true
        {
            if r == N
            {
                Swag.print(sum, " ", most, "\n")
                return
            }

            let first = perm1[0]
            for i in r
            {
                perm1[i] = perm1[i + 1]
            }

            perm1[r] = first
            count[r] -= 1
            if count[r] > 0
            {
                break
            }

            r += 1
        }

        index += 1
    }
}
