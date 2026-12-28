#global private

// Exercise the exact slice and mask ABI without importing a GPU provider.
// The default vector is zeroed and the borrowed mask matches the CPU syntax.
#test
{
    let source =
        #raw """
            alias U32x4 = #simd [4] u32
            var calls, captures: u32
            func provider(kernel: *const Swag.ShaderCode, values: [..] U32x4, source: [..] const U32x4, first: u32, scalar: U32x4) fail
            {
                calls += 1
                Swag.require(first == 2 and values.count == 65 and source.count == 65)
                Swag.require(kernel.hasResourceInfo and kernel.resources.count == 2)
                if calls == 1
                {
                    Swag.require(kernel.constantSize == 16)
                    for i in 4 { Swag.require(scalar[i] == 0) }
                }
                else
                {
                    Swag.require(kernel.constantSize == 32)
                    Swag.require(scalar[0] == 1 and scalar[1] == 2 and scalar[2] == 4 and scalar[3] == 8)
                }
                values[0] = source[0] ^ scalar
            }

            func maskOf()->U32x4
            {
                captures += 1
                return [1, 2, 4, 8]
            }

            #main
            {
                var a, b: [69] U32x4
                a[2] = [8, 4, 2, 1]
                catch parallel for #gpu |ref b, const a| i in 1 { b[i] = a[i] }
                as e { Swag.require(e is Swag.ParallelComputeUnavailable) }
                Swag.registerParallelU32x4TransformProvider(ref provider)
                catch parallel for #gpu |ref b, const input = b| i in 1 { b[i] = input[i] }
                as e { Swag.require(e is Swag.ParallelComputeRangeError) }
                catch parallel for #gpu |ref b, const a| i in 69 to 70 { b[i] = a[i] }
                as e { Swag.require(e is Swag.ParallelComputeRangeError) }
                expect parallel for #gpu |ref b, const a| i in 3 until 3 { b[i] = a[i] }
                let bits: U32x4 = [1, 2, 4, 8]
                parallel for #cpu |ref b, const a, const bits| i in 2 to 66 { b[i] = a[i] ^ bits }
                Swag.require(b[2][0] == 9 and b[2][3] == 9 and calls == 0)
                parallel for |ref b, const a| i in 2 to 66 { b[i] = a[i] }
                Swag.require(b[2][0] == 8 and b[2][3] == 1 and calls == 0)
                expect parallel for #gpu |ref b, const a| i in 2 until 67 { b[i] = a[i] }
                Swag.print(b[2][0], " ", b[2][3], "\n")
                expect parallel for #gpu |mask = maskOf(), const a, ref b| i in 2 to 66
                {
                    let v = a[i] ^ mask
                    b[i] = (v & mask) | (v & a[i])
                }
                expect parallel for #gpu |ref b, const a, const bits| i in 2 to 66 { b[i] = a[i] ^ bits }
                Swag.require(a[2][0] == 8 and a[2][3] == 1 and bits[0] == 1 and bits[3] == 8)
                Swag.print(b[2][0], " ", b[2][3], " ", calls, " ", captures, "\n")
            }
            """
    var parsed  = ParsedSources.from([source])
    var program = lowerSources(parsed.sources.toSlice())
    Swag.require(program.errorCount == 0 and program.shaders.count == 7)
    for ref shader in program.shaders
    {
        requireValidSpirv(shader)
    }

    expectOutput(source, "8 1\n9 9 3 1\n")
}

// Scalar broadcasts, arithmetic, swizzles and adjacent reads are outside
// the four-lane transform contract, even when valid on a processor.
#test
{
    let source =
        #raw """
            alias U32x4 = #simd [4] u32
            #main
            {
                var a, b: [20] U32x4
                let mask: U32x4 = [1, 2, 4, 8]
                expect parallel for #gpu |ref b, const a, mask| i in 12 { b[i] = a[i] + mask }
                expect parallel for #gpu |ref b, const a| i in 12 { b[i] = a[i + 1] }
                expect parallel for #gpu |ref b, const a| i in 12 { b[i] = a[i] ^ cast(u32, i) }
                expect parallel for #gpu |ref b, const a| i in 12 { b[i] = a[i] ^ 3 }
                expect parallel for #gpu |ref b, const a| i in 12 { b[i] = a[i].wzyx }
                expect parallel for #gpu |ref b, const a, bits = 1_u32| i in 12 { b[i] = a[i] & bits }
                var x, y: [20] #simd [8] u32
                expect parallel for #gpu |ref x, const y| i in 12 { x[i] = y[i] }
                var pair: [20] #simd [2] u32
                expect parallel for #gpu |ref pair, const a| i in 12 { pair[i] = a[i] }
            }
            """
    let expected =
        """
            6:70 sema_err_parallel_gpu: 'parallel for #gpu' needs '#simd [4] u32' input elements, a captured mask and bitwise '&', '|' or '^'
            7:64 sema_err_parallel_gpu: 'parallel for #gpu' needs an access to the captured input at the loop index
            8:71 sema_err_parallel_gpu: 'parallel for #gpu' needs '#simd [4] u32' input elements, a captured mask and bitwise '&', '|' or '^'
            9:71 sema_err_parallel_gpu: 'parallel for #gpu' needs '#simd [4] u32' input elements, a captured mask and bitwise '&', '|' or '^'
            10:64 sema_err_parallel_gpu: 'parallel for #gpu' needs '#simd [4] u32' input elements, a captured mask and bitwise '&', '|' or '^'
            11:12 sema_err_parallel_gpu: 'parallel for #gpu' needs one 'ref' and one 'const' array of '#simd [4] u32' and optionally one mask of that type
            13:12 sema_err_parallel_gpu: 'parallel for #gpu' needs a two-, three- or four-lane vector of u32 or f32
            15:70 sema_err_cannot_cast: cannot cast from '#simd [4] u32' to '#simd [2] u32'
            15:12 sema_err_parallel_gpu: 'parallel for #gpu' needs one 'ref' and one 'const' array of '#simd [2] u32' and optionally one mask of that type
            """
    expectMessages(source, expected)
}

// Two lanes occupy one native word. Check the absent and present scalar,
// including a by-value capture, an alias and a source shorter than the target.
#test
{
    let source =
        #raw """
            #global #[Swag.StrictFloat]
            alias V = #simd [2] u32
            var calls: u32
            func provider(kernel: *const Swag.ShaderCode, values: [..] V, source: [..] const V, first: u32, scalar: V) fail
            {
                calls += 1
                Swag.require(#sizeof(V) == 8 and first == 3 and values.count == 65 and source.count == 65)
                Swag.require(kernel.hasResourceInfo and kernel.resources.count == 2)
                if calls == 1
                {
                    Swag.require(kernel.constantSize == 16 and scalar[0] == 0 and scalar[1] == 0)
                    return
                }

                Swag.require(kernel.constantSize == 24 and scalar[0] == 5 and scalar[1] == 11)
                values[0] = source[0] ^ scalar
            }
            #main
            {
                var a: [68] V
                var b, host: [72] V
                let operand: V = [5, 11]
                a[3] = [3, 7]
                catch parallel for #gpu |ref b, const a| i in 1 { b[i] = a[i] }
                as e { Swag.require(e is Swag.ParallelComputeUnavailable) }
                Swag.registerParallelU32x2TransformProvider(ref provider)
                catch parallel for #gpu |ref b, const input = b| i in 1 { b[i] = input[i] }
                as e { Swag.require(e is Swag.ParallelComputeRangeError) }
                catch parallel for #gpu |ref b, const a| i in 69 { b[i] = a[i] }
                as e { Swag.require(e is Swag.ParallelComputeRangeError) }
                parallel for #cpu |ref host, const a, operand| i in 3 to 67 { host[i] = a[i] ^ operand }
                expect parallel for #gpu |ref b, const a| i in 3 until 68 { b[i] = a[i] }
                expect parallel for #gpu |ref b, const a, operand| i in 3 to 67 { b[i] = a[i] ^ operand }
                expect parallel for #gpu |ref b, const a, const operand| i in 3 to 67 { b[i] = a[i] ^ operand }
                Swag.require(host[3][0] == b[3][0] and host[3][1] == b[3][1])
                Swag.print(calls, "\n")
            }
            """
    var parsed  = ParsedSources.from([source])
    var program = lowerSources(parsed.sources.toSlice())
    Swag.require(program.errorCount == 0 and program.shaders.count == 6)
    for ref shader in program.shaders
    {
        requireValidSpirv(shader)
    }

    expectOutput(source, "3\n")
}

// Reflection keeps a logical stride of 12. Storage must use words instead of
// an array of vec3, whose Vulkan array stride would have to be a multiple of 16.
internal func checkPackedTriple(shader: *const SpirvShader)
{
    let words = shader.words.toSlice()
    var arrays, stores: u32
    var at = 5_u64
    while at < words.count
    {
        let op     = words[at] & 0xFFFF
        let length = words[at] >> 16
        if op == cast(u32, SpvOp.Decorate) and length == 4 and words[at + 2] == cast(u32, SpvDecoration.ArrayStride)
        {
            Swag.require(words[at + 3] == 4)
            arrays += 1
        }
        else if op == cast(u32, SpvOp.Store)
        {
            stores += 1
        }
        at += length
    }

    Swag.require(arrays != 0 and stores == 3)
}

// Packed triples retain their native stride in the host manifest.
#test
{
    let source =
        #raw """
            alias V = #simd [3] u32
            var calls: u32
            func provider(kernel: *const Swag.ShaderCode, values: [..] V, source: [..] const V, first: u32, scalar: V) fail
            {
                calls += 1
                Swag.require(#sizeof(V) == 12 and #alignof(V) == 4 and first == 3 and values.count == 65 and source.count == 65)
                Swag.require(kernel.hasResourceInfo and kernel.resources.count == 2)
                for resource in kernel.resources { Swag.require(resource.stride == 12) }
                if calls == 1
                {
                    Swag.require(kernel.constantSize == 16 and scalar[0] == 0 and scalar[1] == 0 and scalar[2] == 0)
                    return
                }

                Swag.require(kernel.constantSize == 28 and scalar[0] == 5 and scalar[1] == 11 and scalar[2] == 17)
                values[0] = source[0] ^ scalar
            }
            #main
            {
                var a: [68] V
                var b, host: [72] V
                let operand: V = [5, 11, 17]
                a[3] = [3, 7, 9]
                catch parallel for #gpu |ref b, const a| i in 1 { b[i] = a[i] }
                as e { Swag.require(e is Swag.ParallelComputeUnavailable) }
                Swag.registerParallelU32x3TransformProvider(ref provider)
                catch parallel for #gpu |ref b, const input = b| i in 1 { b[i] = input[i] }
                as e { Swag.require(e is Swag.ParallelComputeRangeError) }
                catch parallel for #gpu |ref b, const a| i in 69 { b[i] = a[i] }
                as e { Swag.require(e is Swag.ParallelComputeRangeError) }
                parallel for #cpu |ref host, const a, operand| i in 3 to 67 { host[i] = a[i] ^ operand }
                expect parallel for #gpu |ref b, const a| i in 3 until 68 { b[i] = a[i] }
                expect parallel for #gpu |ref b, const a, operand| i in 3 to 67 { b[i] = a[i] ^ operand }
                expect parallel for #gpu |ref b, const a, const operand| i in 3 to 67 { b[i] = a[i] ^ operand }
                Swag.require(host[3][0] == b[3][0] and host[3][1] == b[3][1] and host[3][2] == b[3][2])
                Swag.print(calls, "\n")
            }
            """
    var parsed  = ParsedSources.from([source])
    var program = lowerSources(parsed.sources.toSlice())
    Swag.require(program.errorCount == 0 and program.shaders.count == 6)
    for ref shader in program.shaders
    {
        requireValidSpirv(shader)
        checkPackedTriple(shader)
    }

    expectOutput(source, "3\n")
}
