#global private

// Read the actual device code. Even when the multiply and add share operands
// they must remain distinct and round after each step.
private func checkFloatVector(shader: *const SpirvShader)
{
    requireValidSpirv(shader)
    let words = shader.words.toSlice()
    var modes, rounded, adds, products: u32
    var at    = 5_u64
    while at < words.count
    {
        let op     = words[at] & 0xFFFF
        let length = words[at] >> 16
        if op == cast(u32, SpvOp.ExecutionMode) and length == 4 and words[at + 3] == 32
        {
            switch words[at + 2]
            {
            case 4459: modes |= 1
            case 4461: modes |= 2
            case 4462: modes |= 4
            }
        }
        else if op == cast(u32, SpvOp.Decorate) and words[at + 2] == cast(u32, SpvDecoration.NoContraction)
        {
            rounded += 1
        }
        else if op == cast(u32, SpvOp.FMul)
        {
            products += 1
        }
        else if op == cast(u32, SpvOp.FAdd)
        {
            adds += 1
        }

        at += length
    }

    let expected = shader.constantSize == 32 ? 1_u32 : 0_u32
    Swag.require(modes == 7 and adds == expected and products == expected and rounded == 2 * expected)
}

// Test the host ABI without a device, including a signed zero and the smallest
// positive subnormal in the copy. The first lane distinguishes a fused result.
#test
{
    let source =
        #raw """
            #global #[Swag.StrictFloat]
            alias F32x4 = #simd [4] f32
            var calls, captures: u32
            func provider(kernel: *const Swag.ShaderCode, values: [..] F32x4, source: [..] const F32x4, first: u32, scalar: F32x4) fail
            {
                calls += 1
                Swag.require(first == 2 and values.count == 65 and source.count == 65)
                Swag.require(kernel.hasResourceInfo and kernel.resources.count == 2)
                if calls == 1
                {
                    Swag.require(kernel.constantSize == 16)
                    for i in 4 { Swag.require(cast #bit (u32, scalar[i]) == 0) }
                    values[0] = source[0]
                    return
                }

                Swag.require(kernel.constantSize == 32)
                Swag.require(scalar[1] == 2 and scalar[2] == 4 and scalar[3] == 8)
                values[0] = source[0] * scalar + scalar
            }
            func factor()->F32x4
            {
                captures += 1
                return [cast #bit (f32, 0x3F7FFFFE_u32), 2, 4, 8]
            }
            #main
            {
                var a, b, host: [69] F32x4
                a[2] = [cast #bit (f32, 0xBF800001_u32), cast #bit (f32, 0x80000000_u32), cast #bit (f32, 1_u32), 1]
                Swag.registerParallelF32x4TransformProvider(ref provider)
                expect parallel for #gpu |ref b, const a| i in 2 until 67 { b[i] = a[i] }
                Swag.require(cast #bit (u32, b[2][1]) == 0x80000000 and cast #bit (u32, b[2][2]) == 1)
                parallel for |ref host, const a| i in 2 until 67 { host[i] = a[i] }
                Swag.require(cast #bit (u32, host[2][1]) == 0x80000000 and calls == 1)
                let scale = factor()
                parallel for #cpu |ref host, const a, scale| i in 2 to 66 { host[i] = a[i] * scale + scale }
                Swag.require(cast #bit (u32, host[2][0]) == 0xB4000000)
                expect parallel for #gpu |scale, const a, ref b| i in 2 to 66
                {
                    let v = a[i] * scale
                    b[i] = v + scale
                }
                for i in 4 { Swag.require(cast #bit (u32, b[2][i]) == cast #bit (u32, host[2][i])) }
                expect parallel for #gpu |ref b, const a, const scale| i in 2 to 66 { b[i] = a[i] * scale + scale }
                expect parallel for #gpu |ref b, const a, value = factor()| i in 2 to 66 { b[i] = a[i] * value + value }
                catch parallel for #gpu |ref b, const input = b| i in 2 until 67 { b[i] = input[i] }
                as e { Swag.require(e is Swag.ParallelComputeRangeError) }
                Swag.print(calls, " ", captures, " ", b[2][3] == 16, "\n")
            }
            """
    var parsed  = ParsedSources.from([source])
    var program = lowerSources(parsed.sources.toSlice())
    Swag.require(program.errorCount == 0 and program.shaders.count == 5)
    for ref shader in program.shaders
    {
        checkFloatVector(shader)
    }

    expectOutput(source, "4 2 true\n")
}

#test
{
    let source =
        #raw """
            alias F32x4 = #simd [4] f32
            #main
            {
                var a, b: [20] F32x4
                let scale: F32x4 = [1, 2, 4, 8]
                expect parallel for #gpu |ref b, const a, scale| i in 12 { b[i] = a[i] - scale }
                expect parallel for #gpu |ref b, const a, scale| i in 12 { b[i] = a[i] / scale }
                expect parallel for #gpu |ref b, const a| i in 12 { b[i] = a[i + 1] }
                expect parallel for #gpu |ref b, const a| i in 12 { b[i] = a[i] * 2.0 }
                expect parallel for #gpu |ref b, const a| i in 12 { b[i] = a[i].wzyx }
                expect parallel for #gpu |ref b, const a, value = 2.0_f32| i in 12 { b[i] = a[i] * value }
                var x, y: [20] #simd [3] f32
                expect parallel for #gpu |ref x, const y| i in 12 { x[i] = y[i] }
            }
            """
    let expected =
        """
            6:71 sema_err_parallel_gpu: 'parallel for #gpu' needs '#simd [4] f32' input elements, a captured vector, addition or multiplication
            7:71 sema_err_parallel_gpu: 'parallel for #gpu' needs '#simd [4] f32' input elements, a captured vector, addition or multiplication
            8:64 sema_err_parallel_gpu: 'parallel for #gpu' needs an access to the captured input at the loop index
            9:71 sema_err_parallel_gpu: 'parallel for #gpu' needs '#simd [4] f32' input elements, a captured vector, addition or multiplication
            10:64 sema_err_parallel_gpu: 'parallel for #gpu' needs '#simd [4] f32' input elements, a captured vector, addition or multiplication
            11:12 sema_err_parallel_gpu: 'parallel for #gpu' needs one 'ref' and one 'const' array of '#simd [4] f32' and optionally one vector of that type
            13:12 sema_err_parallel_gpu: 'parallel for #gpu' needs one 'ref' and one 'const' array of '#simd [4] f32' and optionally one vector of that type
            """
    expectMessages(source, expected)
}
