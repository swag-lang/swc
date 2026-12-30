#global #[Swag.StrictSafety]
// Loops that read one element in two, or both, which come from lanes twice as large.

#test
{
    let source =
        """
            struct Pair { first, second: s32 }
            struct Point { x, y: f32 }

            var g_Pairs: [100] Pair
            var g_Points: [100] Point
            var g_Results: [300] s32

            #[Swag.NoInline]
            func same(x: s32)->s32 => x

            #[Swag.NoInline]
            func join(o: [*] s32, p: [*] const Pair, count: u64)
            {
                for i in count
                {
                    o[i] = (p[i].first ^ 5) - #wrap p[i].second
                }
            }

            #[Swag.NoInline]
            func takeSecond(o: [*] s32, p: [*] const Pair, count: u32)
            {
                for i in count
                {
                    o[i] = p[i].second + #wrap 3
                }
            }

            #[Swag.NoInline]
            func addNeighbors(p: [*] const s32, count: u64)->s32
            {
                var sum = 0_s32
                for i in count
                {
                    sum += #wrap p[i * 2 + 1] ^ p[i * 2 + 2]
                }

                return sum
            }

            #[Swag.NoInline]
            func addWide(p: [*] const Pair, count: u64)->s64
            {
                var sum = 0_s64
                for i in count
                {
                    sum += p[i].first
                }

                return sum
            }

            #[Swag.NoInline]
            func countNear(p: [*] const Point, count: u64)->u32
            {
                var near = 0_u32
                for i in count
                {
                    near += p[i].x * p[i].x + p[i].y * p[i].y < 2000 ? 1_u32 : 0
                }

                return near
            }

            // The second field is read again after it changed.
            #[Swag.NoInline]
            func shift(p: [*] s32, count: u64)
            {
                for i in count
                {
                    let before = p[i * 2]
                    p[i]       = before
                    p[i + 100] = p[i * 2 + 1] + #wrap before
                }
            }

            func fill()
            {
                for i in 100_u32
                {
                    g_Pairs[i]  = Pair{cast #wrap(s32, i * #wrap 2654435761_u32), cast #wrap(s32, i * #wrap 1103515245_u32) >> 3}
                    g_Points[i] = Point{cast(f32, i), cast(f32, i % 7) * 5 - 9}
                }
            }

            #main
            {
                var wrong = 0_u32
                fill()
                for count in 45_u32
                {
                    let isWide = cast(u64, count)
                    for ref r in g_Results { deref r = 99 }
                    join(ref g_Results[3], ref g_Pairs[2], isWide)
                    takeSecond(ref g_Results[103], ref g_Pairs[2], count)
                    var sum, near: s32
                    var wide: s64
                    for i in 60_u32
                    {
                        let isInside = i < count
                        let pair     = g_Pairs[i + 2]
                        let point    = g_Points[i]
                        wrong += g_Results[i + 3] != (isInside ? (same(pair.first) ^ 5) - #wrap pair.second : 99) ? 1_u32 : 0
                        wrong += g_Results[i + 103] != (isInside ? same(pair.second) + #wrap 3 : 99) ? 1_u32 : 0
                        if isInside
                        {
                            sum  += #wrap same(g_Pairs[i].second) ^ g_Pairs[i + 1].first
                            wide += same(g_Pairs[i].first)
                            near += same(point.x * point.x + point.y * point.y < 2000 ? 1 : 0)
                        }
                    }

                    let flat = cast([*] s32, ref g_Pairs[0].first)
                    wrong += sum != addNeighbors(flat, isWide) ? 1_u32 : 0
                    wrong += wide != addWide(ref g_Pairs[0], isWide) ? 1_u32 : 0
                    wrong += cast(u32, near) != countNear(ref g_Points[0], isWide) ? 1_u32 : 0

                    var expected: [200] s32
                    for i in 200_u32
                    {
                        expected[i] = flat[i]
                    }

                    for i in count
                    {
                        let before = same(expected[i * 2])
                        expected[i]       = before
                        expected[i + 100] = same(expected[i * 2 + 1]) + #wrap before
                    }

                    shift(flat, isWide)
                    for i in 200_u32
                    {
                        wrong += flat[i] != expected[i] ? 1_u32 : 0
                    }

                    fill()
                }

                Swag.print(wrong, "\\n")
            }
            """
    expectCompiledOutput(source, "0\n")
}
