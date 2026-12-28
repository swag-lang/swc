#global private

// Each probe sees a complete two-source manifest. Successful publication
// writes a marker. A failed attempt must run the original native closure
// with its captured domain, and leave the sentinel after the grid untouched.
#test
{
    let source =
        #raw """
            var probes, calls, shapes: u32
            func status(shader: *const Swag.ShaderCode)->Swag.ParallelAutoFillState
            {
                probes += 1
                Swag.require(shader.constantSize == 20 and shader.hasResourceInfo and shader.resources.count == 3)
                Swag.require(shader.workgroup[0] == 8 and shader.workgroup[1] == 8 and shader.workgroup[2] == 1)
                return .PipelineReady
            }
            func provider(shader: *const Swag.ShaderCode, values: [..] u32, left, right: [..] const u32, width, height: u32) fail
            {
                calls += 1
                Swag.require(shader.sourceLine != 0 and width == 13 and height == 9)
                Swag.require(values.count == 117 and left.count == values.count and right.count == values.count)
                Swag.print(left[0], " ", right[0], "\n")
                if calls == 3 { fail Swag.BaseError{"device"} }
                values[0] = 777
            }
            func domain()->Swag.Grid2
            {
                shapes += 1
                return Swag.grid2(13, 9)
            }
            #main
            {
                var a: [121] u32
                var b: [117] u32
                var dst: [125] u32
                a[0] = 8
                a[12] = 37
                b[0] = 33
                dst[117] = 99
                let grid = Swag.grid2(13, 9)
                let profile = Swag.ComputeProfile{nativeUnitsPerMs: 1, gpuUnitsPerMs: 10000, uploadBytesPerMs: 10000, downloadBytesPerMs: 10000}
                Swag.setParallelComputeProfile(ref profile)
                parallel for |ref dst, const a, const b| at in grid { dst[at.index] = a[at.index] ^ b[at.index] }
                Swag.require(dst[0] == 41 and calls == 0)
                Swag.registerParallelAutoBinaryGridProvider(ref provider, ref status)
                Swag.setParallelComputeProfile(null)
                parallel for |ref dst, const a, const b| at in grid { dst[at.index] = a[at.index] & b[at.index] }
                Swag.require(dst[0] == 0 and probes == 0)
                Swag.setParallelComputeProfile(ref profile)
                parallel for #cpu |ref dst, const a, const b| at in grid { dst[at.index] = a[at.index] | b[at.index] }
                parallel for |ref dst, const a, const b| at in Swag.grid2(0, 9) { dst[at.index] = a[at.index] & b[at.index] }
                Swag.require(dst[0] == 41 and probes == 0)
                parallel for |ref dst, const old = dst, const b| at in grid { dst[at.index] = old[at.index] ^ b[at.index] }
                Swag.require(dst[0] == 8 and probes == 0)
                parallel for |ref dst, const a, const old = dst| at in grid { dst[at.index] = a[at.index] ^ old[at.index] }
                Swag.require(dst[0] == 0 and probes == 0)
                parallel for |const b, ref dst, const a| at in domain()
                {
                    let x = a[at.wrappedIndex(-1, 0)] ^ b[at.mirroredIndex(0, 1)]
                    dst[at.index] = (x & 255) | a[at.clampedIndex(-1, -1)]
                }
                Swag.require(dst[0] == 777 and calls == 1 and shapes == 1)
                parallel for |const a, const other = a, ref dst| at in grid { dst[at.index] = a[at.index] ^ other[at.index] }
                Swag.require(dst[0] == 777 and calls == 2)
                parallel for |ref dst, const a, const b| at in domain()
                {
                    dst[at.index] = a[at.wrappedIndex(-1, 0)] ^ b[at.index]
                }
                Swag.require(calls == 3 and probes == 3 and shapes == 2)
                Swag.print(dst[0], " ", dst[1], " ", dst[117], "\n")
            }
            """
    var parsed  = ParsedSources.from([source])
    var program = lowerSources(parsed.sources.toSlice())
    Swag.require(program.errorCount == 0 and program.shaders.count == 8)
    for ref shader in program.shaders
    {
        requireValidSpirv(shader)
    }

    expectCompiledOutput(source, "33 8\n8 8\n8 33\n4 8 99\n")
}

// Host-only maps must not emit a speculative shader. Keep the two-input
// extension local to Grid2 and reject dynamic and user-defined index methods.
#test
{
    let source =
        #raw """
            impl Swag.GridIndex2 { public mtd const wrappedIndex(_, _: s64)->u64 => 1 }
            func host(v: u32)->u32 => v
            #main
            {
                var a, b, d: [20] u32
                a[0] = 1
                b[1] = 123
                let grid = Swag.grid2(5, 4)
                let bits = 1_u32
                parallel for #cpu |const a, const b, ref d| at in grid { d[at.index] = a[at.index] ^ b[at.index] }
                parallel for |const a, const b, ref d| i in 20 { d[i] = a[i] ^ b[i] }
                parallel for |const a, const b, ref d| at in Swag.grid3(5, 2, 2) { d[at.index] = a[at.index] ^ b[at.index] }
                parallel for |const a, const b, ref d, bits| at in grid { d[at.index] = a[at.index] ^ b[at.index] ^ bits }
                parallel for |const a, const b, ref d| at in grid { d[at.index] = a[at.index] + b[at.index] }
                parallel for |const a, const b, ref d| at in grid { d[at.index] = a[at.index] ^ host(b[at.index]) }
                parallel for |const a, const b, ref d| at in grid { d[at.index] = a[at.index] ^ b[at.x] }
                parallel for |const a, const b, ref d| at in grid { d[at.index] = a[at.index] ^ b[at.clampedIndex(0, 2)] }
                parallel for |const a, const b, ref d| at in grid { d[at.index] = a[at.index] ^ at.sampleOr(b, 1, 1, 0) }
                parallel for |const a, const b, ref d| at in grid { d[at.index] = a[at.index] ^ b[at.wrappedIndex(-1_s64, 1_s64)] }
                Swag.print(d[0], " ", d[19], "\n")
            }
            """
    var parsed  = ParsedSources.from([source])
    let program = lowerSources(parsed.sources.toSlice())
    Swag.require(program.errorCount == 0 and program.shaders.count == 0)
    expectOutput(source, "122 123\n")
}
