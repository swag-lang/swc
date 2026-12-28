#global private

// Simulate successful publication and a failing device with no GPU module linked.
// Sentinels prove a successful publication skips the CPU closure.
#test
{
    let source =
        #raw """
            var calls, bounds, captures: u32
            func status(kernel: *const Swag.ShaderCode)->Swag.ParallelAutoFillState
            {
                Swag.require(kernel.words[0] == 0x07230203 and kernel.stage == .Compute)
                Swag.require(kernel.hasResourceInfo and kernel.resources.count == 2)
                return .PipelineReady
            }
            func provider(kernel: *const Swag.ShaderCode, values: [..] u32, input: [..] const u32, first, scalar: u32) fail
            {
                calls += 1
                if scalar == 13 { fail Swag.BaseError{"device"} }
                Swag.require(input.count == values.count and first == 2 and values.count == 65 and input[0] == 8)
                Swag.require(kernel.constantSize == (scalar == 0 ? 16 : 20))
                values[0] = 777 + scalar
            }
            func bound(value: u64)->u64
            {
                bounds += 1
                return value
            }
            func nextMask()->u32
            {
                captures += 1
                return captures == 1 ? 3 : 13
            }
            #main
            {
                var a, b: [80] u32
                a[2] = 8
                let profile = Swag.ComputeProfile{nativeUnitsPerMs: 1, gpuUnitsPerMs: 10000, uploadBytesPerMs: 10000, downloadBytesPerMs: 10000}
                Swag.setParallelComputeProfile(ref profile)
                parallel for |ref b, const a| i in 2 until 67 { b[i] = a[i] }
                Swag.require(b[2] == 8 and calls == 0)
                Swag.setParallelFillProfile(ref profile)
                Swag.registerParallelAutoTransformProvider(ref provider, ref status)
                parallel for |ref b, const a| i in 2 until 67 { b[i] = a[i] ^ 3 }
                Swag.require(b[2] == 11 and calls == 0)
                Swag.setParallelComputeProfile(ref profile)
                parallel for #cpu |ref b, const a| i in 2 until 67 { b[i] = a[i] }
                parallel for |ref b, const a| i in 2 until 2 { b[i] = a[i] }
                Swag.require(b[2] == 8 and calls == 0)
                parallel for |ref b, const input = b| i in 2 until 67 { b[i] = input[i] ^ 3 }
                Swag.require(b[2] == 11 and calls == 0)
                parallel for |ref b, const a| i in 2 until 67 { b[i] = a[i] }
                Swag.require(b[2] == 777 and calls == 1)
                parallel for |const a, mask = nextMask(), ref b| i in bound(2) to bound(66)
                {
                    let v = a[i]
                    let mapped: u32 = (v ^ mask) & 255_u32
                    b[i] = mapped | 1
                }
                Swag.print(calls, " ", bounds, " ", captures, " ", b[2], "\n")
                parallel for |const a, ref b, mask = nextMask()| i in bound(2) to bound(66) { b[i] = a[i] ^ mask }
                Swag.print(calls, " ", bounds, " ", captures, " ", b[2], " ", b[66], "\n")
                Swag.setParallelComputeProfile(null)
                parallel for |ref b, const a| i in 2 until 67 { b[i] = a[i] }
                Swag.require(b[2] == 8 and calls == 3)
            }
            """
    var parsed  = ParsedSources.from([source])
    var program = lowerSources(parsed.sources.toSlice())
    Swag.require(program.errorCount == 0 and program.shaders.count == 8)
    for ref shader in program.shaders
    {
        requireValidSpirv(shader)
    }

    expectCompiledOutput(source, "2 2 1 780\n3 4 2 5 13\n")
}

// No speculative shader or device diagnostic for otherwise valid host loops.
#test
{
    let source =
        #raw """
            func identity(value: u32)->u32 => value
            #main
            {
                var a, b: [16] u32
                parallel for #cpu |ref b, const a| i in 15 { b[i] = a[i] }
                parallel for |ref b, const a| i in 15 { b[i] = a[i] + 1 }
                parallel for |ref b, const a| i in 15 { b[i] = a[i + 1] }
                parallel for |ref b, const a| i in 15 { b[i] = identity(a[i]) }
                parallel for |ref b, const a| i in 15 { let v = a[i] + 1
                    b[i] = v ^ 3 }
                parallel for |ref b, const a| i in 15 { b[i] = a[i] ^ (2 | 4) }
            }
            """
    var parsed  = ParsedSources.from([source])
    let program = lowerSources(parsed.sources.toSlice())
    Swag.require(program.errorCount == 0 and program.shaders.count == 0)
}
