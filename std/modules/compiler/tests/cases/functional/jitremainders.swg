#global #[Swag.StrictSafety]
// The last iterations of a loop that only stores, done by a step that works again on some elements.

#test
{
    // Each kernel runs, as machine code, on views of one array, at every distance that can change the result.
    let source =
        """
            var g_Data: [512] s32
            var g_Expected: [512] s32
            var g_Narrow: [256] u8

            func fill()
            {
                for i in 512
                {
                    g_Data[i] = cast #wrap(s32, i * #wrap 2654435761_u32) >> 8
                    g_Expected[i] = g_Data[i]
                }
            }

            #[Swag.NoInline]
            func mix(x: s32)->s32 => (x * #wrap 3) ^ (x >> 5)

            #[Swag.NoInline]
            func change(o: [*] s32, a: [*] const s32, count: u64)
            {
                for i in count
                {
                    o[i] = (a[i] * #wrap 3) ^ (a[i] >> 5)
                }
            }

            #[Swag.NoInline]
            func changeOneByOne(o: [*] s32, a: [*] const s32, count: u64)
            {
                for i in count
                {
                    o[i] = mix(a[i])
                }
            }

            #[Swag.NoInline]
            func join(o: [*] s32, a, b: [*] const s32, count: u64)
            {
                for i in count
                {
                    if a[i] > b[i]
                    {
                        o[i] = a[i] - #wrap b[i]
                    }
                }
            }

            #[Swag.NoInline]
            func joinOneByOne(o: [*] s32, a, b: [*] const s32, count: u64)
            {
                for i in count
                {
                    if a[i] > b[i]
                    {
                        o[i] = mix(0) + #wrap a[i] - #wrap b[i]
                    }
                }
            }

            #[Swag.NoInline]
            func shift(a: [*] s32, count: u64)
            {
                for i in count
                {
                    a[i] = a[i + 5] + #wrap 1
                }
            }

            #[Swag.NoInline]
            func classify(o: [*] u8, a: [*] const s32, count: u64)
            {
                for i in count
                {
                    o[i] = cast(u8, a[i] > 1000 ? 255 : 7)
                }
            }

            func countWrong()->u32
            {
                var wrong = 0_u32
                for i in 512
                {
                    wrong += g_Data[i] != g_Expected[i] ? 1_u32 : 0
                }

                return wrong
            }

            #main
            {
                var wrong = 0_u32
                for count in 45_u64
                {
                    for distance in 40_u64
                    {
                        fill()
                        change(ref g_Data[100 + distance], ref g_Data[120], count)
                        changeOneByOne(ref g_Expected[100 + distance], ref g_Expected[120], count)
                        wrong += countWrong()
                        join(ref g_Data[200 + distance], ref g_Data[220], ref g_Data[211], count)
                        joinOneByOne(ref g_Expected[200 + distance], ref g_Expected[220], ref g_Expected[211], count)
                        wrong += countWrong()
                    }

                    fill()
                    shift(ref g_Data[8], count)
                    for i in count
                    {
                        g_Expected[8 + i] = mix(0) + #wrap g_Expected[13 + i] + #wrap 1
                    }

                    wrong += countWrong()
                    Swag.memset(ref g_Narrow[0], 1, 256)
                    classify(ref g_Narrow[3], ref g_Data[9], count)
                    for i in 100_u64
                    {
                        let isInside = i >= 3 and i < 3 + count
                        let expected = not isInside ? 1_u8 : g_Data[6 + i] > 1000 ? 255_u8 : 7
                        wrong += g_Narrow[i] != expected ? 1_u32 : 0
                    }
                }

                Swag.print(wrong, "\\n")
            }
            """
    expectCompiledOutput(source, "0\n")
}
