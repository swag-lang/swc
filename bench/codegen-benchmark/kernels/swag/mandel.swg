#main
{
    const W   = 2400
    const H   = 2400
    const MAX = 200
    var inside = 0_u64

    for py in H
    {
        for px in W
        {
            let cr = -2.0 + 3.0 * cast(f64, px) / cast(f64, W)
            let ci = -1.5 + 3.0 * cast(f64, py) / cast(f64, H)
            var zr = 0.0_f64
            var zi = 0.0_f64
            var k  = 0
            while k < MAX and zr * zr + zi * zi <= 4.0
            {
                let t = zr * zr - zi * zi + cr
                zi = 2.0 * zr * zi + ci
                zr = t
                k  += 1
            }

            if k == MAX
            {
                inside += 1
            }
        }
    }

    Swag.print(inside, "\n")
}
