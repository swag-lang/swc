#global private

#test
{
    let source =
        #raw """
            var calls: u32
            alias Domain = Swag.Grid2
            func cells()->Domain
            {
                calls += 1
                return Swag.grid2(33, 2)
            }

            #main
            {
                var a: [66] u32
                parallel for #cpu |ref a| at in cells()
                {
                    if at.x == 1 { continue }
                    for i in 2 { a[at.index] += at.x + 100 * at.y + cast(u32, i) }
                }
                Swag.print(calls, " ", a[0], " ", a[1], " ", a[65], "\n")

                var total = 0_u64
                let shape = Swag.grid2(3, 5)
                parallel for |reduce total with +| at in shape { total += at.index }
                parallel for |reduce total with +| _ in Swag.grid2(0, Swag.U32.Max) { total += 1 }
                parallel for |reduce total with +| _ in Swag.grid2(Swag.U32.Max, 0) { total += 1 }
                Swag.print(total, "\n")

                var b: [2, 6] u32
                parallel for |ref b| row in 2
                {
                    parallel for |ref b, row| at in Swag.grid2(3, 2)
                    {
                        b[row, at.index] = 100 * cast(u32, row) + at.y * 10 + at.x
                    }
                }
                Swag.print(b[1, 5], "\n")
            }
            """
    expectOutput(source, "1 1 0 265\n105\n112\n")
}

#test
{
    let source =
        #raw """
            struct Stop { index: u64 }
            #main
            {
                catch parallel for || at in Swag.grid2(65536, 65536)
                {
                    fail Stop{at.index}
                }
                as error { Swag.print(error is Stop, "\n") }
            }
            """
    expectOutput(source, "true\n")
}

#test
{
    let source =
        #raw """
            #global #[Swag.StrictSafety]
            #main
            {
                var a: [15] u32
                parallel for |ref a| at in Swag.grid2(3, 5)
                {
                    a[at.index] = 100 * at.y + at.x
                }
                Swag.print(a[2], " ", a[3], " ", a[14], "\n")
            }
            """
    expectOutput(source, "2 100 402\n")
}

#test
{
    let source =
        #raw """
            struct Grid2 { width, height: u32 }
            #main
            {
                let domain = Grid2{3, 5}
                parallel for || at in domain { discard at }
                expect parallel for #gpu || at in Swag.grid2(5, 3) { discard at }
                parallel for || at in Swag.grid2(1, 1) { at.x = 2 }
            }
            """
    let expected =
        """
            5:27 sema_err_cannot_cast: cannot cast from 'Grid2' to 'u64'
            6:12 sema_err_parallel_gpu: 'parallel for #gpu' needs a one-dimensional range
            7:46 sema_err_field_readonly: field 'x' of 'GridIndex2' is read-only outside the type that declares it; [help] read it here, and write it from an 'impl GridIndex2' or through a public method
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        #raw """
            #global #[Swag.StrictSafety]
            #main
            {
                var a: [15] u32
                parallel for |ref a| at in Swag.grid2(3, 5)
                {
                    a[at.x] = 100 * at.y + at.x
                }
                Swag.print(a[2], " ", a[3], " ", a[14], "\n")
            }
            """
    let expected =
        """
            7:17 strict_err_shared_write: 'a' is not reached in the same way by each access of a turn, so that two turns can meet; [help] use only the element of the index, or 'index * step + k' with 'k' below 'step'
            """
    expectMessages(source, expected)
}
