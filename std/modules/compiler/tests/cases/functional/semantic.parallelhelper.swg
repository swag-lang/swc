#global private

// Reading a parameter or a binding twice must not duplicate its computation.
// The callee's local mask is distinct from the captured mask.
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
            func mix(a, b: u32)->u32
            {
                let mask: u32 = a & 255
                let low = mask & b
                return mask + low
            }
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
    Swag.require(report.shaders.count == 1 and report.count(.BitwiseXor) == 1 and report.count(.BitwiseAnd) == 2)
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
            2:37 sema_err_parallel_gpu: 'parallel for #gpu' needs a helper that reads only its u32 parameters and earlier bindings
            5:5 sema_err_parallel_gpu: 'parallel for #gpu' needs only simple 'let' bindings before the helper return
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
            1:91 sema_err_parallel_gpu: 'parallel for #gpu' needs at most 32 expression nodes per helper
            16:16 sema_err_parallel_gpu: 'parallel for #gpu' needs at most 16 helper calls per kernel
            """
    expectMessages(source, expected)
}

// A read of an earlier binding preserves its proven range. A helper sees
// neither the caller's locals nor the caller's loop counter.
#test
{
    let source =
        #raw """
            var i: u32
            func other(x: u32)->u32 => x
            func state(x: u32)->u32
            {
                let value = x ^ i
                return value
            }
            func calls(x: u32)->u32
            {
                let value = other(x)
                return value
            }
            func branch(x: u32)->u32
            {
                if x < 42 { return x }
                return 0
            }
            func mutable(x: u32)->u32
            {
                var value = x
                value += 1
                return value
            }
            func wrongType(x: u32)->u32
            {
                let small: u8 = 7
                return x ^ small
            }
            func overflow(x: u32)->u32
            {
                let same = x
                return same + 1
            }
            func many(x: u32)->u32
            {
                let a = x
                let b = a
                let c = b
                let d = c
                let e = d
                let f = e
                let g = f
                let h = g
                let j = h
                return j
            }
            func wide(x: u32)->u32
            {
                let a = x ^ x ^ x ^ x ^ x ^ x ^ x ^ x ^ x
                let b = a ^ a ^ a ^ a ^ a ^ a ^ a ^ a
                return b
            }
            #main
            {
                var a, b: [20] u32
                expect parallel for #gpu |ref a, const b| i in 20 { a[i] = state(b[i]) }
                expect parallel for #gpu |ref a, const b| i in 20 { a[i] = calls(b[i]) }
                expect parallel for #gpu |ref a, const b| i in 20 { a[i] = branch(b[i]) }
                expect parallel for #gpu |ref a, const b| i in 20 { a[i] = mutable(b[i]) }
                expect parallel for #gpu |ref a, const b| i in 20 { a[i] = wrongType(b[i]) }
                expect parallel for #gpu |ref a, const b| i in 20 { a[i] = overflow(b[i]) }
                expect parallel for #gpu |ref a, const b| i in 20 { a[i] = many(b[i]) }
                expect parallel for #gpu |ref a, const b| i in 20 { a[i] = wide(b[i]) }
            }
            """
    let expected =
        #raw """
            5:21 sema_err_parallel_gpu: 'parallel for #gpu' needs a helper that reads only its u32 parameters and earlier bindings
            10:17 sema_err_parallel_gpu: 'parallel for #gpu' needs a helper expression without calls
            15:5 sema_err_parallel_gpu: 'parallel for #gpu' needs only simple 'let' bindings before the helper return
            20:9 sema_err_parallel_gpu: 'parallel for #gpu' needs only simple 'let' bindings before the helper return
            26:9 sema_err_parallel_gpu: 'parallel for #gpu' needs an initialized 'let' binding of type u32
            32:12 sema_err_parallel_gpu: 'parallel for #gpu' needs arithmetic that fits in u32 over the array, or an explicit '#wrap' on this operator
            62:64 sema_err_parallel_gpu: 'parallel for #gpu' needs at most 8 helper bindings before the return
            51:12 sema_err_parallel_gpu: 'parallel for #gpu' needs at most 32 expression nodes per helper
            """
    expectMessages(source, expected)
}
