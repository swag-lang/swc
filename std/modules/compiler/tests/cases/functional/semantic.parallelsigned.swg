#global private

// Signed words share the same descriptors, but never rely on unsigned bounds.
#test
{
    let source =
        #raw """
            var probes, captures: u32
            func maskOf()->s32
            {
                captures += 1
                return -7
            }
            func observe(shader: *const Swag.ShaderCode, values: [..] s32, source: [..] const s32, first: u32, scalar: s32) fail
            {
                probes += 1
                Swag.require(first == 3 and values.count == 65 and source.count == 65 and source[0] == -5)
                Swag.require(shader.hasResourceInfo and shader.resources.count == 2)
                if probes == 1
                {
                    Swag.require(scalar == 0 and shader.constantSize == 16)
                    return
                }
                Swag.require(scalar == -7 and shader.constantSize == 20)
            }
            func pair(shader: *const Swag.ShaderCode, values: [..] s32, left, right: [..] const s32, first: u32) fail
            {
                probes += 1
                Swag.require(first == 3 and values.count == 65 and left[0] == 11 and right[0] == -5)
                Swag.require(shader.hasResourceInfo and shader.resources.count == 3 and shader.constantSize == 20)
                for r in shader.resources { Swag.require(r.stride == 4) }
            }
            #main
            {
                var a, d: [72] s32
                var b: [68] s32
                a[3] = -5
                b[3] = 11
                expect parallel for #gpu |ref d, const a| i in 3 until 3 { d[i] = a[i] }
                catch parallel for #gpu |ref d, const a| i in 3 to 67 { d[i] = a[i] }
                as e { Swag.require(e is Swag.ParallelComputeUnavailable) }
                catch parallel for #gpu |ref d, const x = d| i in 3 to 67 { d[i] = x[i] }
                as e { Swag.require(e is Swag.ParallelComputeRangeError) }
                catch parallel for #gpu |ref d, const a, const x = d| i in 3 to 67 { d[i] = a[i] ^ x[i] }
                as e { Swag.require(e is Swag.ParallelComputeRangeError) }
                catch parallel for #gpu |ref d, const a, const b| i in 3 to 68 { d[i] = a[i] ^ b[i] }
                as e { Swag.require(e is Swag.ParallelComputeRangeError) }
                Swag.registerParallelSignedTransformProvider(ref observe)
                Swag.registerParallelSignedBinaryTransformProvider(ref pair)
                expect parallel for #gpu |ref d, const a| i in 3 to 67 { d[i] = a[i] }
                expect parallel for #gpu |mask = maskOf(), const a, ref d| i in 3 to 67
                {
                    let v: s32 = a[i] * #wrap mask
                    d[i] = (v + #wrap a[i]) ^ mask
                }
                expect parallel for #gpu |const b, ref d, const a| i in 3 until 68 { d[i] = b[i] - #wrap a[i] }
                Swag.require(probes == 3 and captures == 1 and d[3] == 0)
                parallel for |const b, ref d, const a| i in 3 until 68 { d[i] = b[i] - #wrap a[i] }
                Swag.require(probes == 3 and d[3] == 16)
            }
            """
    var parsed  = ParsedSources.from([source])
    var program = lowerSources(parsed.sources.toSlice())
    Swag.require(program.errorCount == 0 and program.shaders.count == 8)
    for ref shader in program.shaders
    {
        requireValidSpirv(shader)
    }

    expectOutput(source, "")
}

#test
{
    let source =
        #raw """
            func id(x: s32)->s32 => x
            #main
            {
                var a, b, d: [32] s32
                let mask = -7_s32
                expect parallel for #gpu |ref d, const a, mask| i in 12 { d[i] = a[i] + mask }
                expect parallel for #gpu |ref d, const a, mask| i in 12 { d[i] = a[i] / mask }
                expect parallel for #gpu |ref d, const a| i in 12 { d[i] = a[i] >> 2 }
                expect parallel for #gpu |ref d, const a| i in 12 { d[i] = id(a[i]) }
                expect parallel for #gpu |ref d, const a| i in 12 { d[i] = a[i+1] }
                expect parallel for #gpu |ref d, const a, const b| i in 12 { d[i] = (a[i] * b[i]) + #wrap a[i] }
                expect parallel for #gpu |ref d, const a, const b, mask| i in 12 { d[i] = a[i] ^ b[i] ^ mask }
            }
            """
    let expected =
        #raw """
            6:70 sema_err_parallel_gpu: 'parallel for #gpu' needs an explicit '#wrap' on each s32 arithmetic operator
            7:70 sema_err_parallel_gpu: 'parallel for #gpu' needs s32 input elements, a captured s32 value, bitwise '&', '|' or '^', or wrapped '+', '-' or '*'
            8:64 sema_err_parallel_gpu: 'parallel for #gpu' needs s32 input elements, a captured s32 value, bitwise '&', '|' or '^', or wrapped '+', '-' or '*'
            9:64 sema_err_parallel_gpu: 'parallel for #gpu' needs s32 input elements, a captured s32 value, bitwise '&', '|' or '^', or wrapped '+', '-' or '*'
            10:64 sema_err_parallel_gpu: 'parallel for #gpu' needs an access to the captured input at the loop index
            11:74 sema_err_parallel_gpu: 'parallel for #gpu' needs an explicit '#wrap' on each s32 arithmetic operator
            12:12 sema_err_parallel_gpu: 'parallel for #gpu' needs one 'ref' s32 array and either two 'const' s32 inputs or one input and an optional s32 value
            """
    expectMessages(source, expected)
}
