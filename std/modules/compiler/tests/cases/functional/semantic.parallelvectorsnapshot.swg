#global #[Swag.StrictSafety]
#global private

// The second initializer mutates the source of the first capture. Even an
// empty range evaluates its capture exactly once.
#test
{
    let source =
        #raw """
            alias U32x4 = #simd [4] u32
            var calls: u32
            func update(original: *U32x4)->u32
            {
                calls += 1
                deref original = [9, 8, 7, 6]
                return calls
            }
            func create()->U32x4
            {
                calls += 1
                return [1, 2, 4, 8]
            }
            #main
            {
                var a, b: [67] U32x4
                a[2] = [8, 4, 2, 1]
                var first: U32x4 = [1, 2, 4, 8]
                parallel for #cpu |mask = first, changed = update(ref first), const a, ref b| i in 2 to 66
                {
                    b[i] = (a[i] ^ mask) | changed
                }
                Swag.print(calls, " ", first[0], " ", b[2][0], " ", b[2][3], " ", b[66][2], "\n")
                parallel for |mask = create(), const a, ref b| i in 2 until 67
                {
                    b[i] = a[i] ^ mask
                }
                Swag.print(calls, " ", b[1][0], " ", b[2][1], " ", b[66][3], "\n")
                parallel for #cpu |mask = create(), const a, ref b| i in 3 until 3
                {
                    b[i] = a[i] ^ mask
                }
                Swag.print(calls, "\n")
            }
            """
    expectOutput(source, "1 9 9 9 5\n2 0 6 8\n3\n")
}

// Nested ranges have distinct aligned snapshots. A failing range must
// propagate the value observed by its failing partition after the join.
#test
{
    let source =
        #raw """
            alias U32x4 = #simd [4] u32
            struct Wrong { lane: u32 }
            #main
            {
                var values: [4098] u32
                let mask: U32x4 = [1, 2, 4, 8]
                parallel for |mask, ref values| row in 16
                {
                    let v = mask ^ cast(u32, row)
                    parallel for #cpu |mask, v, row, ref values| col in 256
                    {
                        values[1 + row * 256 + col] = v[col & 3] + mask[0]
                    }
                }
                for i in 4096
                {
                    Swag.require(values[i + 1] == (mask[i & 3] ^ cast(u32, i / 256)) + 1)
                }
                catch parallel for #cpu |ref values, mask| i in 1 until 4097
                {
                    if i == 1024 { fail Wrong{mask[3]} }
                    values[i] = mask[i & 3]
                }
                as e { Swag.print((assume cast(Wrong, e)).lane, "\n") }
                Swag.require(values[0] == 0 and values[4097] == 0)
            }
            """
    expectOutput(source, "8\n")
}

// A strict caller can use the same captures as a forced GPU map.
#test
{
    let source =
        #raw """
            #global #[Swag.StrictSafety]
            alias U32x4 = #simd [4] u32
            #main
            {
                var a, b: [129] U32x4
                a[128] = [8, 4, 2, 1]
                let mask: U32x4 = [1, 2, 4, 8]
                parallel for #cpu |ref b, const a, mask| i in 129 { b[i] = a[i] ^ mask }
                Swag.require(b[0][0] == 1 and b[128][3] == 9)
            }
            """
    expectOutput(source, "")
}

// The general closure ABI and the alignment restrictions on writable
// copies and unsupported shapes are unchanged.
#test
{
    let source =
        #raw """
            alias U32x4 = #simd [4] u32
            func escaping()->(func||()->u32)
            {
                let mask: U32x4 = [1, 2, 4, 8]
                return func|mask|()->u32 => mask[0]
            }
            #main
            {
                var mask: U32x4 = [1, 2, 4, 8]
                parallel for |var mask| i in 4 { mask[i] = 0 }
                parallel for #cpu |mask| i in 4 { mask[i] = 0 }
                let wide: #simd [8] u32 = 0
                parallel for |wide| i in 8 { discard wide[i] }
                discard escaping()
            }
            """
    let expected =
        """
            5:17 sema_err_not_supported: the capture of a value with this alignment is not supported yet by this compiler
            10:23 sema_err_not_supported: the capture of a value with this alignment is not supported yet by this compiler
            11:39 sema_err_assign_to_capture: cannot assign to read-only capture 'mask'; [help] capture it with 'func|var mask|' to give the closure a writable copy, or with 'func|ref mask|' to write the outer variable
            11:24 sema_note_capture_declared_here: capture 'mask' is declared here
            13:19 sema_err_not_supported: the capture of a value with this alignment is not supported yet by this compiler
            """
    expectMessages(source, expected)
}
