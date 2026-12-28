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
