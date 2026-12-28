#global private

// Read-only sources are bound in capture order, independent of their order
// in the expression. Observe the actual manifest and host arguments without
// a GPU. All generated shaders go through the portable SPIR-V validator.
#test
{
    let source =
        #raw """
            var calls, domains: u32
            func domain()->Swag.Grid2
            {
                domains += 1
                return Swag.grid2(13, 9)
            }
            func observe(shader: *const Swag.ShaderCode, values: [..] u32, left, right: [..] const u32, width, height: u32) fail
            {
                calls += 1
                Swag.require(width == 13 and height == 9 and values.count == 117)
                Swag.require(left.count == values.count and right.count == values.count)
                Swag.require(shader.constantSize == 20 and shader.hasResourceInfo and shader.resources.count == 3)
                Swag.require(shader.workgroup[0] == 8 and shader.workgroup[1] == 8 and shader.workgroup[2] == 1)
                Swag.require(shader.sourceLine != 0 and shader.sourceColumn != 0)
                var seen: u32
                for r in shader.resources
                {
                    Swag.require(r.set == 0 and r.binding == 2 and r.stride == 4)
                    switch r.descriptorOffset
                    {
                    case 0:  Swag.require(r.access == .Write)
                        seen |= 1
                    case 12: Swag.require(r.access == .Read)
                        seen |= 2
                    case 16: Swag.require(r.access == .Read)
                        seen |= 4
                    }
                }
                Swag.require(seen == 7)
                Swag.print(left[0], " ", right[0], "\n")
            }
            #main
            {
                var a: [121] u32
                var b: [117] u32
                var dst: [125] u32
                a[0] = 17
                b[0] = 99
                dst[0] = 33
                let shape = Swag.grid2(13, 9)
                expect parallel for #gpu |ref dst, const a, const b| at in Swag.grid2(13, 0)
                {
                    dst[at.index] = a[at.index] ^ b[at.index]
                }
                catch parallel for #gpu |ref dst, const a, const b| at in shape
                {
                    dst[at.index] = a[at.index] ^ b[at.index]
                }
                as error { Swag.require(error is Swag.ParallelComputeUnavailable) }
                Swag.registerParallelBinaryGridTransformProvider(ref observe)
                expect parallel for #gpu |const b, ref dst, const a| at in domain()
                {
                    let x = a[at.clampedIndex(-1, 0)] * #wrap 3
                    let y = b[at.wrappedIndex(-1, 1)] ^ a[at.mirroredIndex(0, -1)]
                    dst[at.index] = x + #wrap y
                }
                expect parallel for #gpu |const a, const other = a, ref dst| at in shape
                {
                    dst[at.index] = at.sampleOr(a, -1, 0, 17) ^ at.sampleOr(other, 0, 1, 4)
                }
                catch parallel for #gpu |const a, ref dst, const second = dst| at in shape
                {
                    dst[at.index] = a[at.index] ^ second[at.index]
                }
                as error { Swag.require(error is Swag.ParallelComputeRangeError) }
                catch parallel for #gpu |const first = dst, ref dst, const b| at in shape
                {
                    dst[at.index] = first[at.index] ^ b[at.index]
                }
                as error { Swag.require(error is Swag.ParallelComputeRangeError) }
                catch parallel for #gpu |const a, const b, ref dst| at in Swag.grid2(12, 10)
                {
                    dst[at.index] = a[at.index] ^ b[at.index]
                }
                as error { Swag.require(error is Swag.ParallelComputeRangeError) }
                Swag.require(calls == 2 and domains == 1 and dst[0] == 33)
                parallel for |ref dst, const a, const b| at in shape
                {
                    dst[at.index] = a[at.index] ^ b[at.index]
                }
                Swag.require(calls == 2 and dst[0] == (17 ^ 99))
            }
            """
    var parsed  = ParsedSources.from([source])
    var program = lowerSources(parsed.sources.toSlice())
    Swag.require(program.errorCount == 0 and program.shaders.count == 7)
    for ref shader in program.shaders
    {
        requireValidSpirv(shader)
    }

    expectOutput(source, "99 17\n17 17\n")
}

#test
{
    let source =
        #raw """
            #main
            {
                var a, b, d: [117] u32
                let grid = Swag.grid2(13, 9)
                expect parallel for #gpu |const a, const b, ref d| at in grid
                {
                    d[at.index] = a[at.index] + b[at.index]
                }
                expect parallel for #gpu |const a, const b, ref d| at in grid
                {
                    d[at.index] = a[at.index] ^ b[at.mirroredIndex(2, 0)]
                }
                expect parallel for #gpu |const a, const b, ref d| at in grid
                {
                    d[at.index] = a[at.index] ^ b[at.index] ^ d[at.index]
                }
                expect parallel for #gpu |const a, const b, ref d| at in grid
                {
                    d[at.index] = a[at.index] ^ at.sampleOr(d, 1, 0, 2) ^ b[at.index]
                }
                expect parallel for #gpu |const a, const b, ref d| at in grid
                {
                    d[at.index] = b[at.clampedIndex(1, 0)]
                }
            }
            """
    let expected =
        """
            7:23 sema_err_parallel_gpu: 'parallel for #gpu' needs arithmetic that fits in u32 over the array, or an explicit '#wrap' on this operator
            11:39 sema_err_parallel_gpu: 'parallel for #gpu' needs literal mirroredIndex offsets of -1, 0 or 1
            15:51 sema_err_parallel_gpu: 'parallel for #gpu' needs an access to the captured input at cell.index
            19:37 sema_err_parallel_gpu: 'parallel for #gpu' needs the captured input as the first argument of sampleOr
            21:37 sema_err_unused_capture: unused closure capture 'a'; [help] remove it from the capture list
            23:23 sema_err_parallel_gpu: 'parallel for #gpu' needs a read from each captured grid input
            """
    expectMessages(source, expected)
}
