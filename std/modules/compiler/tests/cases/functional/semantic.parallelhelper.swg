#global private

// Reading a parameter twice must not duplicate the argument's computation.
// Native and automatic loops still execute the original checked helper.
#test
{
    let source =
        #raw """
            var calls: u32
            func nextMask()->u32
            {
                calls += 1
                return 17
            }
            func observe(kernel: *const Swag.ShaderCode, values: [..] u32, source: [..] const u32, first, scalar: u32) fail
            {
                Swag.require(kernel.constantSize == 20 and kernel.hasResourceInfo and kernel.resources.count == 2)
                Swag.require(values.count == source.count)
                Swag.print(first, " ", scalar, "\n")
            }
            func mix(a, b: u32)->u32 => (a & 255) + (a & b)
            #main
            {
                var a, b: [20] u32
                b[2] = 18
                Swag.registerParallelTransformProvider(ref observe)
                expect parallel for #gpu |ref a, const b, mask = nextMask()| i in 2 until 4
                {
                    a[i] = mix(b[i] ^ mask, 3)
                }
                parallel for |ref a, const b, mask = nextMask()| i in 2 until 4
                {
                    a[i] = mix(b[i] ^ mask, 3)
                }
                Swag.print(calls, " ", a[2], "\n")
            }
            """
    var parsed  = ParsedSources.from([source])
    var program = lowerSources(parsed.sources.toSlice())
    Swag.require(program.errorCount == 0)
    let report = ShaderReport{shaders: #move program.shaders}
    Swag.require(report.shaders.count == 1 and report.count(.BitwiseXor) == 1)
    requireValidSpirv(ref report.shaders[0])
    expectOutput(source, "2 17\n2 6\n")
}

// Only the checked call and its isolated parameters can enter the kernel.
#test
{
    let source =
        #raw """
            var secret: u32
            func globalRead(x: u32)->u32 => x ^ secret
            func globalWrite(x: u32)->u32
            {
                secret = x
                return x
            }
            func bump(x: u32)->u32 => x + 1
            func nested(x: u32)->u32 => bump(x)
            func fallback(x: u32, y = 9_u32)->u32 => x ^ y
            func blend(x, y: u32)->u32 => x ^ y
            func recur(x: u32)->u32 => recur(x)
            #main
            {
                var a, b: [20] u32
                expect parallel for #gpu |ref a, const b| i in 20 { a[i] = globalRead(b[i]) }
                expect parallel for #gpu |ref a, const b| i in 20 { a[i] = globalWrite(b[i]) }
                expect parallel for #gpu |ref a, const b| i in 20 { a[i] = bump(b[i]) }
                expect parallel for #gpu |ref a, const b| i in 20 { a[i] = nested(b[i]) }
                expect parallel for #gpu |ref a, const b| i in 20 { a[i] = fallback(b[i]) }
                expect parallel for #gpu |ref a, const b| i in 20 { a[i] = blend(y: b[i], x: 4) }
                expect parallel for #gpu |ref a, const b| i in 20 { a[i] = recur(b[i]) }
            }
            """
    let expected =
        #raw """
            2:37 sema_err_parallel_gpu: 'parallel for #gpu' needs a helper that reads only its u32 parameters
            17:64 sema_err_parallel_gpu: 'parallel for #gpu' needs a helper with a single return expression
            8:27 sema_err_parallel_gpu: 'parallel for #gpu' needs arithmetic that fits in u32 over the array, or an explicit '#wrap' on this operator
            9:29 sema_err_parallel_gpu: 'parallel for #gpu' needs a helper expression without calls
            20:64 sema_err_parallel_gpu: 'parallel for #gpu' needs a named helper in the same file with one or two positional u32 arguments and a u32 result
            21:64 sema_err_parallel_gpu: 'parallel for #gpu' needs a named helper in the same file with one or two positional u32 arguments and a u32 result
            12:28 sema_err_parallel_gpu: 'parallel for #gpu' needs a helper expression without calls
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        #raw """
            func wide(x: u32)->u32 => x ^ x ^ x ^ x ^ x ^ x ^ x ^ x ^ x ^ x ^ x ^ x ^ x ^ x ^ x ^ x ^ x
            func same(x: u32)->u32 => x
            #main
            {
                var a, b: [20] u32
                expect parallel for #gpu |ref a, const b| i in 20
                {
                    a[i] = wide(b[i])
                }
                expect parallel for #gpu |ref a, const b| i in 20
                {
                    let v = same(same(same(same(b[i]))))
                    let w = same(same(same(same(v))))
                    let x = same(same(same(same(w))))
                    let y = same(same(same(same(x))))
                    a[i] = same(y)
                }
            }
            """
    let expected =
        #raw """
            1:91 sema_err_parallel_gpu: 'parallel for #gpu' needs a helper expression of at most 32 nodes
            16:16 sema_err_parallel_gpu: 'parallel for #gpu' needs at most 16 helper calls per kernel
            """
    expectMessages(source, expected)
}
