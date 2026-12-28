#global private

// When a strict map wins, skip the CPU closure. A failure retries exactly
// the original domain, with the original captured values and bounds.
#test
{
    let source =
        #raw """
            #global #[Swag.StrictFloat]
            var probes, calls, captures, bounds: u32
            func status(shader: *const Swag.ShaderCode)->Swag.ParallelAutoFillState
            {
                probes += 1
                Swag.require(shader.hasResourceInfo and shader.stage == .Compute)
                return .PipelineReady
            }
            func provider(shader: *const Swag.ShaderCode, values: [..] f32, src, other: [..] const f32, first: u32, scalar: f32) fail
            {
                calls += 1
                Swag.require(values.count == 65 and first == 3 and src[0] == 5)
                if other.count
                {
                    Swag.require(other.count == 65 and other[0] == 7 and shader.resources.count == 3)
                    fail Swag.BaseError{"rejected"}
                }
                Swag.require(shader.resources.count == 2 and scalar == 2)
                values[0] = 123
            }
            func bound(n: u64)->u64
            {
                bounds += 1
                return n
            }
            func factor()->f32
            {
                captures += 1
                return 2
            }
            #main
            {
                var a, b, d: [72] f32
                a[3] = 5
                b[3] = 7
                d[2] = 9
                d[68] = 10
                Swag.registerParallelAutoFloatTransformProvider(ref provider, ref status)
                parallel for |ref d, const a| i in 3 to 67 { d[i] = a[i] }
                Swag.require(d[3] == 5 and probes == 0)
                var profile = Swag.ComputeProfile{nativeUnitsPerMs: 1, gpuUnitsPerMs: 10000, uploadBytesPerMs: 10000, smallHostUnits: 8}
                Swag.setParallelComputeProfile(ref profile)
                parallel for |ref d, const a| i in 3 to 67 { d[i] = a[i] }
                profile.downloadBytesPerMs = 10000
                Swag.setParallelComputeProfile(ref profile)
                parallel for |ref d, const a| i in 3 to 10 { d[i] = a[i] }
                parallel for |ref d, const input = d| i in 3 to 67 { d[i] = input[i] }
                parallel for |ref d, const a, const second = d| i in 3 to 67 { d[i] = a[i] + second[i] }
                parallel for #cpu |ref d, const a| i in 3 to 67 { d[i] = a[i] }
                Swag.require(d[3] == 5 and probes == 0 and calls == 0)
                parallel for |scale = factor(), ref d, const a| i in bound(3) to bound(67)
                {
                    let v: f32 = a[i] * scale
                    d[i] = v + scale
                }
                Swag.require(d[3] == 123 and calls == 1 and captures == 1 and bounds == 2)
                parallel for |const a, ref d, const b| i in bound(3) until bound(68) { d[i] = b[i] - a[i] }
                Swag.require(d[2] == 9 and d[3] == 2 and d[68] == 10 and probes == 2 and calls == 2 and bounds == 4)
                Swag.print("ok")
            }
            """
    var parsed  = ParsedSources.from([source])
    var program = lowerSources(parsed.sources.toSlice())
    Swag.require(program.errorCount == 0 and program.shaders.count == 7)
    for ref shader in program.shaders
    {
        requireValidSpirv(shader)
    }

    expectCompiledOutput(source, "ok")
}

// A copy has no rounding requirement. Nonstrict arithmetic and operations
// outside the proof must not change native diagnostics or create a kernel.
#test
{
    let source =
        #raw """
            func f(x: f32)->f32 => x
            func shift()->s32 => -1
            #[Swag.StrictFloat]
            func strict()
            {
                var a, b, d: [16] f32
                parallel for |ref d, const a| i in 15 { d[i] = a[i] + 1.0_f32 }
                parallel for |ref d, const a| i in 15 { d[i] = f(a[i]) }
                parallel for |ref d, const a| i in 15 { d[i] = a[i + 1] }
                let grid = Swag.grid2(4, 4)
                parallel for |ref d, const a| at in grid { d[at.index] = a[at.wrappedIndex(-2, 0)] }
                parallel for |ref d, const a| at in grid { d[at.index] = at.sampleOr(a, -1, 0, f(0.0_f32)) }
                parallel for |ref d, const a| at in grid { d[at.index] = at.sampleOr(a, shift(), 0, 0.0_f32) }
                let border = -1.0_f32
                parallel for |ref d, const a, border| at in grid { d[at.index] = at.sampleOr(a, -1, 0, border) }
                parallel for |ref d, const a, const b| at in grid { d[at.index] = a[at.index] + b[at.wrappedIndex(-2, 0)] }
                parallel for |ref d, const a, const b| at in grid { d[at.index] = a[at.index] + at.sampleOr(b, 1, 2, 0.0_f32) }
                parallel for |ref d, const a, const b| i in 15 { d[i] = a[i] / b[i] }
            }
            #main
            {
                strict()
                var a, b, d: [16] f32
                parallel for |ref d, const a| at in Swag.grid2(4, 4) { d[at.index] = at.sampleOr(a, -1, 0, -0.0_f32) }
                parallel for |ref d, const a| at in Swag.grid2(4, 4) { d[at.index] = a[at.index] + a[at.index] }
                parallel for |ref d, const a, const b| at in Swag.grid2(4, 4) { d[at.index] = a[at.index] + b[at.index] }
                parallel for |ref d, const a| i in 15 { d[i] = a[i] }
                parallel for |ref d, const a, const b| i in 15 { d[i] = a[i] * b[i] }
                parallel for |ref d, const a| i in 15 { let t = a[i] + a[i]
                    d[i] = t }
            }
            """
    var parsed  = ParsedSources.from([source])
    var program = lowerSources(parsed.sources.toSlice())
    Swag.require(program.errorCount == 0 and program.shaders.count == 1)
    requireValidSpirv(ref program.shaders[0])
}

// No shader state probe for an absent profile, missing rates, a small grid,
// a zero extent, aliasing or #cpu. Retry with the original captured operands.
#test
{
    let source =
        #raw """
            #global #[Swag.StrictFloat]
            var probes, calls, extents, captures: u32
            func status(shader: *const Swag.ShaderCode)->Swag.ParallelAutoFillState
            {
                probes += 1
                Swag.require(shader.workgroup[0] == 8 and shader.workgroup[1] == 8)
                return .PipelineReady
            }
            func observe(shader: *const Swag.ShaderCode, values: [..] f32, src: [..] const f32, w, h: u32, scalar: f32) fail
            {
                calls += 1
                Swag.require(w == 17 and h == 13 and src.count == 221 and values.count == 221)
                Swag.require(shader.hasResourceInfo and shader.resources.count == 2 and src[0] == 5)
                if calls == 1
                {
                    Swag.require(shader.constantSize == 16 and scalar == 0)
                    values[0] = 123
                    return
                }
                if calls == 4
                {
                    Swag.require(shader.constantSize == 16 and scalar == 0)
                    fail Swag.BaseError{"rejected"}
                }
                Swag.require(shader.constantSize == 20 and scalar == 2)
                fail Swag.BaseError{"rejected"}
            }
            func binary(shader: *const Swag.ShaderCode, values: [..] f32, a, b: [..] const f32, w, h: u32) fail
            {
                calls += 1
                Swag.require(shader.constantSize == 20 and shader.hasResourceInfo and shader.resources.count == 3)
                Swag.require(w == 17 and h == 13 and values.count == 221 and a.count == 221 and b.count == 221)
                Swag.require(a[0] == 5 and b[0] == 5)
                fail Swag.BaseError{"rejected"}
            }
            func domain()->Swag.Grid2
            {
                extents += 1
                return Swag.grid2(17, 13)
            }
            func factor()->f32
            {
                captures += 1
                return 2
            }
            #main
            {
                var a, d: [225] f32
                a[0] = 5
                a[16] = 7
                a[17] = 11
                d[221] = 81
                let grid = Swag.grid2(17, 13)
                Swag.registerParallelAutoFloatGridProvider(ref observe, ref status)
                Swag.registerParallelAutoFloatBinaryGridProvider(ref binary, ref status)
                parallel for |ref d, const a, const b = a| at in grid { d[at.index] = a[at.index] + b[at.index] }
                Swag.require(d[0] == 10 and probes == 0)
                parallel for |ref d, const a| at in grid { d[at.index] = a[at.index] }
                Swag.require(d[0] == 5 and probes == 0)
                var profile = Swag.ComputeProfile{nativeUnitsPerMs: 1, gpuUnitsPerMs: 10000, uploadBytesPerMs: 10000, smallHostUnits: 8}
                Swag.setParallelComputeProfile(ref profile)
                parallel for |ref d, const a| at in grid { d[at.index] = a[at.index] }
                profile.downloadBytesPerMs = 10000
                Swag.setParallelComputeProfile(ref profile)
                parallel for |ref d, const a| at in Swag.grid2(4, 2) { d[at.index] = a[at.index] }
                parallel for |ref d, const a| at in Swag.grid2(0, 3) { d[at.index] = a[at.index] }
                parallel for |ref d, const a, const b = a| at in Swag.grid2(4, 2) { d[at.index] = a[at.index] + b[at.index] }
                parallel for |ref d, const a, const b = d| at in grid { d[at.index] = a[at.index] + b[at.index] }
                parallel for |ref d, const b = d, const a| at in grid { d[at.index] = a[at.index] + b[at.index] }
                parallel for |ref d, const other = d| at in grid { d[at.index] = other[at.index] }
                parallel for #cpu |ref d, const a| at in grid { d[at.index] = a[at.index] }
                Swag.require(probes == 0 and calls == 0 and d[0] == 5)
                parallel for |ref d, const a| at in grid { d[at.index] = a[at.index] }
                Swag.require(probes == 1 and calls == 1 and d[0] == 123)
                parallel for |scale = factor(), ref d, const a| at in domain()
                {
                    let pair: f32 = a[at.clampedIndex(-1, 0)] + a[at.wrappedIndex(-1, 0)]
                    d[at.index] = pair * scale - a[at.mirroredIndex(0, -1)]
                }
                Swag.require(probes == 2 and calls == 2 and captures == 1 and extents == 1)
                Swag.require(d[0] == 13 and d[221] == 81)
                parallel for |ref d, const a, const b = a| at in domain()
                {
                    d[at.index] = a[at.wrappedIndex(-1, 0)] * b[at.mirroredIndex(0, -1)] - a[at.index]
                }
                Swag.require(d[0] == 72 and d[221] == 81 and probes == 3 and calls == 3 and extents == 2)
                parallel for |ref d, const a| at in grid { d[at.index] = at.sampleOr(a, -1, 0, -0.0_f32) }
                Swag.require(cast #bit(u32, d[0]) == 0x8000_0000_u32 and d[1] == 5)
                parallel for |ref d, const a, const b = a| at in grid
                {
                    d[at.index] = at.sampleOr(a, -1, 0, -2.0_f32) * at.sampleOr(b, 0, -1, 3.0_f32)
                }
                Swag.require(d[0] == -6 and d[1] == 15 and d[221] == 81 and probes == 5 and calls == 5)
            }
            """
    var parsed  = ParsedSources.from([source])
    var program = lowerSources(parsed.sources.toSlice())
    Swag.require(program.errorCount == 0 and program.shaders.count == 14)
    for ref shader in program.shaders
    {
        requireValidSpirv(shader)
    }
    expectCompiledOutput(source, "")
}
