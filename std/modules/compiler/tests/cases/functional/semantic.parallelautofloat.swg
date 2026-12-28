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
            #[Swag.StrictFloat]
            func strict()
            {
                var a, b, d: [16] f32
                parallel for |ref d, const a| i in 15 { d[i] = a[i] + 1.0_f32 }
                parallel for |ref d, const a| i in 15 { d[i] = f(a[i]) }
                parallel for |ref d, const a| i in 15 { d[i] = a[i + 1] }
                parallel for |ref d, const a, const b| i in 15 { d[i] = a[i] / b[i] }
            }
            #main
            {
                strict()
                var a, b, d: [16] f32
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
