#global private

// Simulate placement with no device. A marker distinguishes publication from
// native fallback. The provider sees only the logical rectangle of each array.
#test
{
    let source =
        #raw """
            var calls, shapes, captures: u32
            func status(kernel: *const Swag.ShaderCode)->Swag.ParallelAutoFillState
            {
                Swag.require(kernel.workgroup[0] == 8 and kernel.workgroup[1] == 8)
                Swag.require(kernel.hasResourceInfo and kernel.resources.count == 2)
                return .PipelineReady
            }
            func provider(kernel: *const Swag.ShaderCode, values: [..] u32, input: [..] const u32, width, height, scalar: u32) fail
            {
                calls += 1
                Swag.require(input.count == values.count and width == 13 and height == 9 and input.count == 117)
                Swag.require(kernel.constantSize == (scalar == 0 ? 16 : 20))
                if scalar == 13 { fail Swag.BaseError{"device"} }
                values[0] = 777 + scalar
            }
            func shape()->Swag.Grid2
            {
                shapes += 1
                return Swag.grid2(13, 9)
            }
            func mask()->u32
            {
                captures += 1
                return captures == 1 ? 3 : 13
            }
            #main
            {
                var a, b: [120] u32
                a[0] = 8
                a[12] = 33
                b[117] = 99
                let grid = Swag.grid2(13, 9)
                let profile = Swag.ComputeProfile{nativeUnitsPerMs: 1, gpuUnitsPerMs: 10000, uploadBytesPerMs: 10000, downloadBytesPerMs: 10000}
                Swag.setParallelComputeProfile(ref profile)
                parallel for |ref b, const a| at in grid { b[at.index] = a[at.index] }
                Swag.require(b[0] == 8 and calls == 0)
                Swag.registerParallelAutoGridProvider(ref provider, ref status)
                Swag.setParallelFillProfile(ref profile)
                parallel for |ref b, const a| at in grid { b[at.index] = a[at.index] ^ 3 }
                Swag.require(b[0] == 11 and calls == 0)
                Swag.setParallelComputeProfile(ref profile)
                parallel for #cpu |ref b, const a| at in grid { b[at.index] = a[at.index] }
                parallel for |ref b, const a| at in Swag.grid2(0, 9) { b[at.index] = a[at.index] }
                Swag.require(b[0] == 8 and calls == 0)
                parallel for |ref b, const input = b| at in grid { b[at.index] = input[at.index] ^ 3 }
                Swag.require(b[0] == 11 and calls == 0)
                parallel for |ref b, const a| at in grid { b[at.index] = a[at.index] }
                Swag.require(b[0] == 777 and calls == 1)
                parallel for |const a, bits = mask(), ref b| at in shape()
                {
                    let v = a[at.clampedIndex(-1, 0)] ^ a[at.mirroredIndex(1, -1)]
                    b[at.index] = (v & bits) | a[at.wrappedIndex(-1, 1)]
                }
                Swag.print(calls, " ", shapes, " ", captures, " ", b[0], "\n")
                parallel for |const a, ref b, bits = mask()| at in shape()
                {
                    b[at.index] = a[at.wrappedIndex(-1, 0)] ^ bits
                }
                Swag.print(calls, " ", shapes, " ", captures, " ", b[0], " ", b[1], " ", b[117], "\n")
                Swag.setParallelComputeProfile(null)
                parallel for |const a, ref b| at in grid { b[at.index] = a[at.index] }
                Swag.require(b[0] == 8 and calls == 3)
            }
            """
    var parsed  = ParsedSources.from([source])
    var program = lowerSources(parsed.sources.toSlice())
    Swag.require(program.errorCount == 0 and program.shaders.count == 8)
    for ref shader in program.shaders
    {
        requireValidSpirv(shader)
    }

    expectCompiledOutput(source, "2 1 1 780\n3 2 2 44 5 99\n")
}

// Host-only cases must neither compile a shader nor report a device error.
// This includes a user method with the same spelling as a checked neighbor.
#test
{
    let source =
        #raw """
            impl Swag.GridIndex2 { public mtd const wrappedIndex(_, _: s64)->u64 => 1 }
            func host(v: u32)->u32 => v
            #main
            {
                var a, b: [20] u32
                let grid = Swag.grid2(5, 4)
                a[1] = 123
                parallel for #cpu |ref b, const a| at in grid { b[at.index] = a[at.index] }
                parallel for |ref b, const a| at in grid { b[at.index] = a[at.index] + 1 }
                parallel for |ref b, const a| at in grid { b[at.index] = a[at.x] }
                parallel for |ref b, const a| at in grid { b[at.index] = host(a[at.index]) }
                parallel for |ref b, const a| at in grid { b[at.index] = a[at.clampedIndex(-2, 0)] }
                parallel for |ref b, const a| at in grid { b[at.index] = a[at.mirroredIndex(cast(s32, at.y), 0)] }
                parallel for |ref b, const a| at in grid { b[at.index] = at.sampleOr(a, -1, 0, 3) }
                parallel for |ref b, const a| at in Swag.grid3(5, 2, 2) { b[at.index] = a[at.index] }
                parallel for |ref b, const a| at in grid { b[at.index] = a[at.wrappedIndex(-1_s64, 1_s64)] }
                Swag.print(b[0], " ", b[19], "\n")
            }
            """
    var parsed  = ParsedSources.from([source])
    let program = lowerSources(parsed.sources.toSlice())
    Swag.require(program.errorCount == 0 and program.shaders.count == 0)
    expectOutput(source, "123 123\n")
}
