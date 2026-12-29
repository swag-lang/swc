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
                let low = cut(mask, b)
                return join(mask, low)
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
            func cut(x, y: f32)->f32 => x * y
            func cut(x, y: u32)->u32 => x & y
            func join(x, y: u32)->u32 => x + y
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
            20:64 sema_err_parallel_gpu: 'parallel for #gpu' needs a named helper in the same file with one or two positional u32 arguments and a u32 result
            21:64 sema_err_parallel_gpu: 'parallel for #gpu' needs a named helper in the same file with one or two positional u32 arguments and a u32 result
            12:28 sema_err_parallel_gpu: 'parallel for #gpu' needs a helper call chain without recursion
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
            var other: func(u32)->u32 = ref identity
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
            func identity(x: u32)->u32 => x
            """
    let expected =
        #raw """
            5:21 sema_err_parallel_gpu: 'parallel for #gpu' needs a helper that reads only its u32 parameters and earlier bindings
            10:17 sema_err_parallel_gpu: 'parallel for #gpu' needs a named helper in the same file with one or two positional u32 arguments and a u32 result
            15:5 sema_err_parallel_gpu: 'parallel for #gpu' needs only simple 'let' bindings before the helper return
            20:9 sema_err_parallel_gpu: 'parallel for #gpu' needs only simple 'let' bindings before the helper return
            26:9 sema_err_parallel_gpu: 'parallel for #gpu' needs an initialized 'let' binding of type u32
            32:12 sema_err_parallel_gpu: 'parallel for #gpu' needs arithmetic that fits in u32 over the array, or an explicit '#wrap' on this operator
            62:64 sema_err_parallel_gpu: 'parallel for #gpu' needs at most 8 helper bindings before the return
            51:12 sema_err_parallel_gpu: 'parallel for #gpu' needs at most 32 expression nodes per helper
            """
    expectMessages(source, expected)
}

// Forward calls keep their own parameter maps. Four active helpers are
// legal, as are repeated calls to the same function in argument position.
#test
{
    let source =
        #raw """
            #main
            {
                var a, b: [20] u32
                b[0] = 3
                catch parallel for #gpu |ref a, const b| i in 20
                {
                    a[i] = outer(b[i])
                }
                as error { Swag.require(error is Swag.ParallelComputeUnavailable) }
                parallel for #cpu |ref a, const b| i in 20 { a[i] = outer(b[i]) }
                Swag.require(a[0] == 6)
            }
            func outer(x: u32)->u32 => first(x ^ 9)
            func first(x: u32)->u32 => combine(x & 7, 4)
            func combine(x, y: u32)->u32 => flip(flip(x)) + #wrap y
            func flip(x: u32)->u32 => x ^ 42
            """
    var parsed  = ParsedSources.from([source])
    var program = lowerSources(parsed.sources.toSlice())
    Swag.require(program.errorCount == 0 and program.shaders.count == 1)
    requireValidSpirv(ref program.shaders[0])
    expectOutput(source, "")
}

// The budget is global to one kernel. The second fan call crosses the
// limit even though none of its individual helper bodies is too large.
#test
{
    let source =
        #raw """
            var state: u32
            func cycleA(x: u32)->u32 => cycleB(x)
            func cycleB(x: u32)->u32 => cycleA(x)
            func leaf(x: u32)->u32 => x ^ 12
            func d(x: u32)->u32 => leaf(x)
            func c(x: u32)->u32 => d(x)
            func b(x: u32)->u32 => c(x)
            func a(x: u32)->u32 => b(x)
            func fan(x: u32)->u32 => leaf(x) ^ leaf(x) ^ leaf(x) ^ leaf(x) ^ leaf(x) ^ leaf(x) ^ leaf(x) ^ leaf(x)
            func read(x: u32)->u32 => x ^ state
            func captured(x: u32)->u32 => read(x)
            func bump(x: u32)->u32 => x + 1
            func overflow(x: u32)->u32 => bump(x)
            func apply(x: u32, mask = 3_u32)->u32 => x ^ mask
            func defaulted(x: u32)->u32 => apply(x)
            #main
            {
                var dst, src: [20] u32
                expect parallel for #gpu |ref dst, const src| i in 20 { dst[i] = cycleA(src[i]) }
                expect parallel for #gpu |ref dst, const src| i in 20 { dst[i] = a(src[i]) }
                expect parallel for #gpu |ref dst, const src| i in 20 { dst[i] = fan(src[i]) ^ fan(src[i]) }
                expect parallel for #gpu |ref dst, const src| i in 20 { dst[i] = captured(src[i]) }
                expect parallel for #gpu |ref dst, const src| i in 20 { dst[i] = overflow(src[i]) }
                expect parallel for #gpu |ref dst, const src| i in 20 { dst[i] = defaulted(src[i]) }
                expect parallel for #gpu |ref dst, const src| i in 20 { dst[i] = writeState(src[i]) }
            }
            func writeState(x: u32)->u32 => change(x)
            func change(x: u32)->u32
            {
                state = x
                return x
            }
            """
    let expected =
        #raw """
            3:29 sema_err_parallel_gpu: 'parallel for #gpu' needs a helper call chain without recursion
            5:24 sema_err_parallel_gpu: 'parallel for #gpu' needs at most 4 active helpers on a call path
            9:86 sema_err_parallel_gpu: 'parallel for #gpu' needs at most 16 helper calls per kernel
            10:31 sema_err_parallel_gpu: 'parallel for #gpu' needs a helper that reads only its u32 parameters and earlier bindings
            12:27 sema_err_parallel_gpu: 'parallel for #gpu' needs arithmetic that fits in u32 over the array, or an explicit '#wrap' on this operator
            15:32 sema_err_parallel_gpu: 'parallel for #gpu' needs a named helper in the same file with one or two positional u32 arguments and a u32 result
            30:5 sema_err_parallel_gpu: 'parallel for #gpu' needs only simple 'let' bindings before the helper return
            """
    expectMessages(source, expected)
}

// Even a valid external signature is not proof of a local pure body.
#test
{
    let source =
        #raw """
            func nested(x: u32)->u32 => external(x)
            #main
            {
                var src, dst: [9] u32
                expect parallel for #gpu |ref dst, const src| i in 9 { dst[i] = nested(src[i]) }
            }
            """
    var parsed = ParsedSources.from([source, "public func external(x: u32)->u32 => x ^ 3"])
    let program = lowerSources(parsed.sources.toSlice())
    Swag.require(program.errorCount == 1 and program.shaders.count == 0)
    Swag.require(parsed.units[0].diagnostics.items[0].id == .SemaErrParallelGpu)
}
