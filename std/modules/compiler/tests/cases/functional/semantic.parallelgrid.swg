#global #[Swag.StrictSafety]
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
            6:12 sema_err_parallel_gpu: 'parallel for #gpu' needs one 'ref' u32 array, optionally one or two 'const' u32 inputs or one input and one u32 value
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

#test
{
    let source =
        #raw """
            func observe(kernel: *const Swag.ShaderCode, values: [..] u32, width, height: u32) fail
            {
                Swag.require(kernel.workgroup[0] == 8 and kernel.workgroup[1] == 8 and kernel.workgroup[2] == 1)
                Swag.require(kernel.constantSize == 12 and kernel.hasResourceInfo and kernel.resources.count == 1)
                Swag.print(width, " ", height, " ", values.count, "\n")
            }

            #main
            {
                var pixels: [100] u32
                expect parallel for #gpu |ref pixels| cell in Swag.grid2(0, 7) { pixels[cell.index] = cell.x }
                catch parallel for #gpu |ref pixels| cell in Swag.grid2(1, 1) { pixels[cell.index] = cell.y }
                as error { Swag.require(error is Swag.ParallelComputeUnavailable)
                    Swag.print("unavailable\n") }
                Swag.registerParallelGridProvider(ref observe)
                let grid = Swag.grid2(9, 7)
                expect parallel for #gpu |ref pixels| cell in grid
                {
                    pixels[cell.index] = 100 * cell.y + cell.x + cast(u32, cell.index)
                }
                catch parallel for #gpu |ref pixels| cell in Swag.grid2(65536, 65536) { pixels[cell.index] = cell.x }
                as error { Swag.require(error is Swag.ParallelComputeRangeError)
                    Swag.print("range\n") }
            }
            """
    expectOutput(source, "unavailable\n9 7 63\nrange\n")
}

#test
{
    let source =
        #raw """
            #main
            {
                var a: [128] u32
                expect parallel for #gpu |ref a| at in Swag.grid2(9, 7) { a[at.x] = at.y }
                expect parallel for #gpu |ref a| at in Swag.grid2(9, 7) { a[at.index] = at.x * 4294967295 }
            }
            """
    let expected =
        """
            4:61 sema_err_parallel_gpu: 'parallel for #gpu' needs one assignment to the captured array at cell.index
            5:77 sema_err_parallel_gpu: 'parallel for #gpu' needs arithmetic that fits in u32 over the array, or an explicit '#wrap' on this operator
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        #raw """
            var calls, reads: u32
            func mask()->u32
            {
                reads += 1
                return 17
            }
            func observe(shader: *const Swag.ShaderCode, values: [..] u32, source: [..] const u32, width, height, scalar: u32) fail
            {
                calls += 1
                Swag.require(width == 9 and height == 7 and values.count == 63 and source.count == 63)
                Swag.require(shader.hasResourceInfo and shader.resources.count == 2)
                for r in shader.resources { Swag.require(r.descriptorOffset == 12 ? r.access == .Read : r.descriptorOffset == 0 and r.access == .Write) }
                Swag.print(shader.constantSize, " ", scalar, "\n")
                if scalar != 0 { fail Swag.BaseError{"provider"} }
            }
            #main
            {
                var a: [70] u32
                var b: [64] u32
                let shape = Swag.grid2(9, 7)
                expect parallel for #gpu |ref a, const b| at in Swag.grid2(0, 7) { a[at.index] = b[at.index] }
                catch parallel for #gpu |ref a, const b| at in shape { a[at.index] = b[at.index] }
                as e { Swag.require(e is Swag.ParallelComputeUnavailable)
                    Swag.print("unavailable\n") }
                Swag.registerParallelGridTransformProvider(ref observe)
                expect parallel for #gpu |const b, ref a| at in shape { a[at.index] = b[at.index] ^ at.y }
                catch parallel for #gpu |ref a, bits = mask(), const b| at in shape { a[at.index] = b[at.index] ^ bits }
                as e { Swag.require(e is Swag.BaseError)
                    Swag.print("failure\n") }
                catch parallel for #gpu |ref a, const src = a| at in shape { a[at.index] = src[at.index] }
                as e { Swag.require(e is Swag.ParallelComputeRangeError)
                    Swag.print("overlap\n") }
                catch parallel for #gpu |ref a, const b| at in Swag.grid2(10, 7) { a[at.index] = b[at.index] }
                as e { Swag.require(e is Swag.ParallelComputeRangeError)
                    Swag.print("bounds\n") }
                Swag.require(calls == 2 and reads == 1)
            }
            """
    expectOutput(source, "unavailable\n16 0\n20 17\nfailure\noverlap\nbounds\n")
}

#test
{
    let source =
        #raw """
            #main
            {
                var a, b: [70] u32
                let shape = Swag.grid2(9, 7)
                expect parallel for #gpu |ref a, const b| at in shape { a[at.index] = b[at.x] }
                expect parallel for #gpu |ref a, const b| at in shape { a[at.index] = b[at.index] + 1 }
            }
            """
    let expected =
        """
            5:75 sema_err_parallel_gpu: 'parallel for #gpu' needs an access to the captured input at cell.index
            6:75 sema_err_parallel_gpu: 'parallel for #gpu' needs arithmetic that fits in u32 over the array, or an explicit '#wrap' on this operator
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        #raw """
            var calls: u32
            alias Domain = Swag.Grid3
            func volume()->Domain
            {
                calls += 1
                return Swag.grid3(5, 3, 7)
            }

            #main
            {
                var a: [105] u32
                parallel for #cpu |ref a| at in volume()
                {
                    a[at.index] = 100 * at.z + 10 * at.y + at.x
                }
                Swag.print(calls, " ", a[0], " ", a[14], " ", a[15], " ", a[104], "\n")
                var count = 0_u64
                parallel for |reduce count with +| at in Swag.grid3(2, 3, 4) { count += at.index }
                parallel for |reduce count with +| _ in Swag.grid3(Swag.U32.Max, Swag.U32.Max, 0) { count += 1 }
                Swag.print(count, "\n")
                catch parallel for || _ in Swag.grid3(65536, 32768, 2) { fail Swag.BaseError{"stop"} }
                as e { Swag.require(e is Swag.BaseError)
                    Swag.print("wide\n") }
                catch parallel for |reduce count with +| _ in Swag.grid3(Swag.U32.Max, Swag.U32.Max, 2) { count += 1 }
                as e { Swag.require(e is Swag.ParallelComputeRangeError)
                    Swag.print("overflow\n") }
            }
            """
    expectOutput(source, "1 0 24 100 624\n276\nwide\noverflow\n")
}

#test
{
    let source =
        #raw """
            #global #[Swag.StrictSafety]
            #main
            {
                var a: [30] u32
                parallel for |ref a| at in Swag.grid3(3, 5, 2)
                {
                    a[at.index] = 100 * at.z + 10 * at.y + at.x
                }
                Swag.print(a[29], "\n")
            }
            """
    expectOutput(source, "142\n")
}

#test
{
    let source =
        #raw """
            func observe(shader: *const Swag.ShaderCode, values: [..] u32, width, height, depth: u32) fail
            {
                Swag.require(shader.constantSize == 16 and shader.workgroup[0] == 4 and shader.workgroup[1] == 4 and shader.workgroup[2] == 4)
                Swag.print(width, " ", height, " ", depth, " ", values.count, "\n")
            }
            #main
            {
                var a: [110] u32
                let shape = Swag.grid3(5, 3, 7)
                expect parallel for #gpu |ref a| at in Swag.grid3(0, 3, 7) { a[at.index] = at.z }
                catch parallel for #gpu |ref a| at in shape { a[at.index] = at.z }
                as e { Swag.require(e is Swag.ParallelComputeUnavailable)
                    Swag.print("unavailable\n") }
                Swag.registerParallelVolumeProvider(ref observe)
                expect parallel for #gpu |ref a| at in shape { a[at.index] = 100 * at.z + 10 * at.y + at.x }
                catch parallel for #gpu |ref a| at in Swag.grid3(5, 3, 8) { a[at.index] = at.x }
                as e { Swag.require(e is Swag.ParallelComputeRangeError)
                    Swag.print("bounds\n") }
                catch parallel for #gpu |ref a| at in Swag.grid3(Swag.U32.Max, Swag.U32.Max, 2) { a[at.index] = at.x }
                as e { Swag.require(e is Swag.ParallelComputeRangeError)
                    Swag.print("overflow\n") }
            }
            """
    expectOutput(source, "unavailable\n5 3 7 105\nbounds\noverflow\n")
}

#test
{
    let source =
        #raw """
            #main
            {
                var a, b, c: [30] u32
                let shape = Swag.grid3(3, 5, 2)
                expect parallel for #gpu |ref a, const b, const c| at in shape { a[at.index] = b[at.index] ^ c[at.index] }
                expect parallel for #gpu |ref a| at in shape { a[at.z] = at.x }
                parallel for || at in shape { at.z = 2 }
            }
            """
    let expected =
        """
            5:12 sema_err_parallel_gpu: 'parallel for #gpu' needs one 'ref' u32 volume destination, optionally a 'const' u32 input and one u32 value with that input
            6:50 sema_err_parallel_gpu: 'parallel for #gpu' needs one assignment to the captured array at cell.index
            7:35 sema_err_field_readonly: field 'z' of 'GridIndex3' is read-only outside the type that declares it; [help] read it here, and write it from an 'impl GridIndex3' or through a public method
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        #raw """
            #main
            {
                var a, b, c, d, e, f, g: u64
                var result: [6] u64
                parallel for #cpu |ref result, a, b, c, d, e, f| at in Swag.grid2(3, 2)
                {
                    let low  = at.clampedIndex(Swag.S32.Min, Swag.S32.Min)
                    let high = at.clampedIndex(Swag.S32.Max, Swag.S32.Max)
                    result[at.index] = a + b + c + d + e + f + low + 100 * high + at.clampedIndex(-1, 1)
                }
                parallel for |ref result, a, b, c, d, e, g| at in Swag.grid3(1, 2, 3)
                {
                    result[at.index] += a + b + c + d + e + g + 10 * at.z
                }
                Swag.print(result[0], " ", result[2], " ", result[5], "\n")
            }
            """
    expectOutput(source, "503 514 524\n")
}

#test
{
    let source =
        #raw """
            #main
            {
                var input, output: [4] u32
                let shape = Swag.grid2(2, 2)
                expect parallel for #gpu |ref output, const input| at in shape
                {
                    output[at.index] = input[at.clampedIndex(-2, 1)]
                }
                expect parallel for #gpu |ref output, const input| at in shape
                {
                    output[at.index] = input[at.clampedIndex(cast(s32, at.x), 0)]
                }
                expect parallel for #gpu |ref output, const input| at in shape
                {
                    output[at.clampedIndex(1, 0)] = input[at.index]
                }
                var a, b, c, d, e, f, g: u64
                var extra = 1_u32
                parallel for |a, b, c, d, e, f, g, extra| at in shape { discard at }
            }
            """
    let expected =
        """
            7:34 sema_err_parallel_gpu: 'parallel for #gpu' needs literal clampedIndex offsets of -1, 0 or 1
            11:34 sema_err_parallel_gpu: 'parallel for #gpu' needs literal clampedIndex offsets of -1, 0 or 1
            14:5 sema_err_parallel_gpu: 'parallel for #gpu' needs one assignment to the captured array at cell.index
            19:40 sema_err_closure_capture_too_large: closure capture of type 'u32' exceeds the fixed capture buffer size of 64 bytes
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        #raw """
            impl Swag.GridIndex2 { public mtd const clampedIndex(_, _: s64)->u64 => 1 }
            #main
            {
                var input, output: [4] u32
                let shape = Swag.grid2(2, 2)
                expect parallel for #gpu |ref output, const input| at in shape
                {
                    output[at.index] = input[at.clampedIndex(-1_s64, 1_s64)]
                }
            }
            """
    let expected =
        """
            8:34 sema_err_parallel_gpu: 'parallel for #gpu' needs the GridIndex2.clampedIndex method on the loop cell
            """
    expectMessages(source, expected)
}
