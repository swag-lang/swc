struct Body
{
    x, y, z, vx, vy, vz, m: f64
}

var g_Bodies: [5] Body

func advance(dt: f64)
{
    var i = 0
    while i < 5
    {
        var j = i + 1
        while j < 5
        {
            let dx  = g_Bodies[i].x - g_Bodies[j].x
            let dy  = g_Bodies[i].y - g_Bodies[j].y
            let dz  = g_Bodies[i].z - g_Bodies[j].z
            let d2  = dx * dx + dy * dy + dz * dz
            let mag = dt / (d2 * Swag.sqrt(d2))
            g_Bodies[i].vx -= dx * g_Bodies[j].m * mag
            g_Bodies[i].vy -= dy * g_Bodies[j].m * mag
            g_Bodies[i].vz -= dz * g_Bodies[j].m * mag
            g_Bodies[j].vx += dx * g_Bodies[i].m * mag
            g_Bodies[j].vy += dy * g_Bodies[i].m * mag
            g_Bodies[j].vz += dz * g_Bodies[i].m * mag
            j += 1
        }

        i += 1
    }

    i = 0
    while i < 5
    {
        g_Bodies[i].x += dt * g_Bodies[i].vx
        g_Bodies[i].y += dt * g_Bodies[i].vy
        g_Bodies[i].z += dt * g_Bodies[i].vz
        i += 1
    }
}

#main
{
    for i in 5
    {
        let f = cast(f64, i)
        g_Bodies[i].x  = f * 1.1 + 0.3
        g_Bodies[i].y  = f * 0.7 - 1.0
        g_Bodies[i].z  = f * 0.4 + 0.2
        g_Bodies[i].vx = 0.01 * f
        g_Bodies[i].vy = 0.02 * f
        g_Bodies[i].vz = -0.01 * f
        g_Bodies[i].m  = 1.0 + 0.1 * f
    }

    for _ in 10000000
    {
        advance(0.001)
    }

    var e = 0.0_f64
    for i in 5
    {
        e += 0.5 * g_Bodies[i].m * (g_Bodies[i].vx * g_Bodies[i].vx + g_Bodies[i].vy * g_Bodies[i].vy + g_Bodies[i].vz * g_Bodies[i].vz) + g_Bodies[i].x + g_Bodies[i].y + g_Bodies[i].z
    }

    Swag.print(cast(s64, Swag.round(100.0 * e)), "\n")
}
