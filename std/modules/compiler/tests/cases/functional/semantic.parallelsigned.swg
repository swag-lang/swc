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
            7:70 sema_err_parallel_gpu: 'parallel for #gpu' needs s32 input elements, literals or a captured value, bitwise '&', '|' or '^', or wrapped '+', '-' or '*'
            8:64 sema_err_parallel_gpu: 'parallel for #gpu' needs s32 input elements, literals or a captured value, bitwise '&', '|' or '^', or wrapped '+', '-' or '*'
            9:64 sema_err_parallel_gpu: 'parallel for #gpu' needs s32 input elements, literals or a captured value, bitwise '&', '|' or '^', or wrapped '+', '-' or '*'
            10:64 sema_err_parallel_gpu: 'parallel for #gpu' needs an access to the captured input at the loop index
            11:74 sema_err_parallel_gpu: 'parallel for #gpu' needs an explicit '#wrap' on each s32 arithmetic operator
            12:12 sema_err_parallel_gpu: 'parallel for #gpu' needs one 'ref' s32 array and either two 'const' s32 inputs or one input and an optional s32 value
            """
    expectMessages(source, expected)
}

// No hidden capture or extra push word for a literal. Inspect the emitted
// OpConstant directly, including the minimum and negative values in several bases.
#test
{
    let source =
        #raw """
            var calls: u32
            func observe(code: *const Swag.ShaderCode, values: [..] s32, source: [..] const s32, first: u32, scalar: s32) fail
            {
                calls += 1
                Swag.require(code.constantSize == 16 and scalar == 0)
                Swag.require(first == 0 and values.count == 7 and source.count == 7)
            }
            #main
            {
                var a, d: [7] s32
                Swag.registerParallelSignedTransformProvider(ref observe)
                expect parallel for #gpu |ref d, const a| i in 7 { d[i] = a[i] ^ -2147483648_s32 }
                expect parallel for #gpu |ref d, const a| i in 7 { d[i] = a[i] + #wrap -7 }
                expect parallel for #gpu |ref d, const a| i in 7
                {
                    let factor = -3_s32
                    d[i] = a[i] * #wrap factor
                }
                expect parallel for #gpu |ref d, const a| i in 7
                {
                    let low: s32 = -2147483648
                    d[i] = low - #wrap a[i]
                }
                expect parallel for #gpu |ref d, const a| i in 7
                {
                    let mask = -0x8000_0000_s32
                    d[i] = a[i] ^ mask
                }
                expect parallel for #gpu |ref d, const a| i in 7
                {
                    let bits = -0b1011
                    d[i] = a[i] & bits
                }
                expect parallel for #gpu |ref d, const a| i in 7 { d[i] = 2147483647_s32 + #wrap a[i] }
                parallel for |ref d, const a| i in 7 { d[i] = a[i] ^ -2147483648_s32 }
                Swag.require(calls == 7 and d[0] == Swag.S32.Min)
            }
            """
    var parsed   = ParsedSources.from([source])
    var program  = lowerSources(parsed.sources.toSlice())
    let patterns = [0x8000_0000_u32, 0xFFFF_FFF9, 0xFFFF_FFFD, 0x8000_0000, 0x8000_0000, 0xFFFF_FFF5, 0x7FFF_FFFF]
    Swag.require(program.errorCount == 0 and program.shaders.count == patterns.count)
    for ref shader, i in program.shaders
    {
        requireValidSpirv(shader)
        let words = shader.words.toSlice()
        var at    = 5_u64
        var found = false
        while at < words.count
        {
            let op     = words[at] & 0xFFFF
            let length = words[at] >> 16
            if op == cast(u32, SpvOp.Constant) and length == 4 and words[at + 3] == patterns[i]
            {
                found = true
            }

            at += length
        }

        Swag.require(found)
    }

    expectOutput(source, "")
}

#test
{
    let source =
        #raw """
            #main
            {
                var a, d: [7] s32
                expect parallel for #gpu |ref d, const a| i in 7 { d[i] = a[i] + -3 }
                expect parallel for #gpu |ref d, const a| i in 7 { d[i] = a[i] + #wrap 2147483648 }
                expect parallel for #gpu |ref d, const a| i in 7 { d[i] = a[i] + #wrap -2147483649 }
                expect parallel for #gpu |ref d, const a| i in 7 { d[i] = a[i] + #wrap 1_s16 }
                expect parallel for #gpu |ref d, const a| i in 7 { d[i] = a[i] + #wrap 0xFFFF_FFFF_s32 }
                expect parallel for #gpu |ref d, const a| i in 7 { d[i] = -a[i] }
                expect parallel for #gpu |ref d, const a| i in 7 { d[i] = a[i] + #wrap cast(s32, i) }
                expect parallel for #gpu |ref d, const a| i in 7
                {
                    let c: s16 = -2
                    d[i] = a[i] + #wrap c
                }
            }
            """
    let expected =
        #raw """
            4:63 sema_err_parallel_gpu: 'parallel for #gpu' needs an explicit '#wrap' on each s32 arithmetic operator
            5:76 sema_err_literal_overflow: literal '2147483648' overflows type 's32'
            5:76 sema_err_parallel_gpu: 'parallel for #gpu' needs an integer literal in the s32 range with no suffix or an '_s32' suffix
            6:76 sema_err_literal_overflow: literal '-2147483649' overflows type 's32'
            6:76 sema_err_parallel_gpu: 'parallel for #gpu' needs an integer literal in the s32 range with no suffix or an '_s32' suffix
            7:76 sema_err_parallel_gpu: 'parallel for #gpu' needs an integer literal in the s32 range with no suffix or an '_s32' suffix
            8:76 sema_err_literal_overflow: literal '4294967295' overflows type 's32'
            8:76 sema_err_parallel_gpu: 'parallel for #gpu' needs an integer literal in the s32 range with no suffix or an '_s32' suffix
            9:63 sema_err_parallel_gpu: 'parallel for #gpu' needs an integer literal in the s32 range with no suffix or an '_s32' suffix
            10:76 sema_err_parallel_gpu: 'parallel for #gpu' needs s32 input elements, literals or a captured value, bitwise '&', '|' or '^', or wrapped '+', '-' or '*'
            13:13 sema_err_parallel_gpu: 'parallel for #gpu' needs an initialized 'let' binding of type s32
            """
    expectMessages(source, expected)
}
