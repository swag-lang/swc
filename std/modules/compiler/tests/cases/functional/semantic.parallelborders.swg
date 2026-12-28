#global private

// A guarded rectangular transform with both signs on each axis. Check the
// actual generated module. The backend fixtures compare single rows and columns.
#test
{
    let source =
        #raw """
            #main
            {
                var input, output: [117] u32
                expect parallel for #gpu |ref output, const input| at in Swag.grid2(13, 9)
                {
                    let a = input[at.wrappedIndex(-1, 1)] ^ input[at.wrappedIndex(1, -1)]
                    let b = input[at.mirroredIndex(1, 1)] ^ input[at.mirroredIndex(-1, -1)]
                    output[at.index] = a ^ b ^ input[at.wrappedIndex(0, 0)]
                }
            }
            """
    var parsed  = ParsedSources.from([source])
    var program = lowerSources(parsed.sources.toSlice())
    Swag.require(program.errorCount == 0 and program.shaders.count == 1)
    requireValidSpirv(ref program.shaders[0])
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
                    output[at.index] = input[at.wrappedIndex(2, 0)]
                }
                expect parallel for #gpu |ref output, const input| at in shape
                {
                    output[at.index] = input[at.mirroredIndex(0, cast(s32, at.y))]
                }
                expect parallel for #gpu |ref output, const input| at in shape
                {
                    output[at.wrappedIndex(0, 1)] = input[at.index]
                }
                expect parallel for #gpu |ref output, const input| at in shape
                {
                    output[at.mirroredIndex(-1, 0)] = input[at.index]
                }
            }
            """
    let expected =
        """
            7:34 sema_err_parallel_gpu: 'parallel for #gpu' needs literal wrappedIndex offsets of -1, 0 or 1
            11:34 sema_err_parallel_gpu: 'parallel for #gpu' needs literal mirroredIndex offsets of -1, 0 or 1
            14:5 sema_err_parallel_gpu: 'parallel for #gpu' needs one assignment to the captured array at cell.index
            18:5 sema_err_parallel_gpu: 'parallel for #gpu' needs one assignment to the captured array at cell.index
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        #raw """
            impl Swag.GridIndex2
            {
                public mtd const wrappedIndex(_, _: s64)->u64 => 1
                public mtd const mirroredIndex(_, _: s64)->u64 => 1
            }
            #main
            {
                var input, output: [4] u32
                let shape = Swag.grid2(2, 2)
                expect parallel for #gpu |ref output, const input| at in shape
                {
                    output[at.index] = input[at.wrappedIndex(-1_s64, 1_s64)]
                }
                expect parallel for #gpu |ref output, const input| at in shape
                {
                    output[at.index] = input[at.mirroredIndex(1_s64, 0_s64)]
                }
            }
            """
    let expected =
        """
            12:34 sema_err_parallel_gpu: 'parallel for #gpu' needs the GridIndex2.wrappedIndex method on the loop cell
            16:34 sema_err_parallel_gpu: 'parallel for #gpu' needs the GridIndex2.mirroredIndex method on the loop cell
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        #raw """
            #main
            {
                var input, output: [117] u32
                let outside = 257_u32
                expect parallel for #gpu |ref output, const input, outside| at in Swag.grid2(13, 9)
                {
                    let a = at.sampleOr(input, -1, 1, outside)
                    let b = at.sampleOr(input, 1, 0, 0xFF_u32)
                    output[at.index] = a ^ b ^ at.sampleOr(input, 0, 0, 0)
                }
                expect parallel for #gpu |const input, ref output| at in Swag.grid2(1, 1)
                {
                    output[at.index] = at.sampleOr(input, 0, -1, 123)
                }
            }
            """
    var parsed  = ParsedSources.from([source])
    var program = lowerSources(parsed.sources.toSlice())
    Swag.require(program.errorCount == 0 and program.shaders.count == 2)
    for ref shader in program.shaders
    {
        requireValidSpirv(shader)
    }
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
                    output[at.index] = at.sampleOr(input, 1, -2, 8)
                }
                expect parallel for #gpu |ref output, const input| at in shape
                {
                    output[at.index] = at.sampleOr(input, 0, 1, input[at.index])
                }
                expect parallel for #gpu |ref output, const input| at in shape
                {
                    output[at.index] = at.sampleOr(output, -1, 0, 5) ^ input[at.index]
                }
            }
            """
    let expected =
        """
            7:28 sema_err_parallel_gpu: 'parallel for #gpu' needs literal sampleOr offsets of -1, 0 or 1
            11:28 sema_err_parallel_gpu: 'parallel for #gpu' needs a u32 literal or captured scalar for the sampleOr fallback
            15:28 sema_err_parallel_gpu: 'parallel for #gpu' needs the captured input as the first argument of sampleOr
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        #raw """
            impl Swag.GridIndex2
            {
                public mtd const sampleOr(_: [..] const u32, _, _: s64, _: u32)->u32 => 1
            }
            #main
            {
                var input, output: [4] u32
                expect parallel for #gpu |ref output, const input| at in Swag.grid2(2, 2)
                {
                    output[at.index] = at.sampleOr(input, -1_s64, 1_s64, 0)
                }
            }
            """
    let expected =
        """
            10:28 sema_err_parallel_gpu: 'parallel for #gpu' needs the GridIndex2.sampleOr method on the loop cell
            """
    expectMessages(source, expected)
}
