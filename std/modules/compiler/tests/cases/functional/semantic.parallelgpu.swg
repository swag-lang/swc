#global #[Swag.StrictSafety]
#global private

// A synchronous test provider observes exactly what the device would receive. No GPU is required.
#test
{
    let source =
        #raw """
            var calls, bounds: u32
            func provider(values: [..] u32, start, base, factor: u32) fail
            {
                calls += 1
                for i in values.count { values[i] = base + factor * (start + cast(u32, i)) }
            }

            func bound(value: u64)->u64
            {
                bounds += 1
                return value
            }

            #main
            {
                var a: [70] u32
                catch parallel for #gpu |ref a| i in 1 { a[i] = 100 + 3 * cast(u32, i) }
                as e { Swag.require(e is Swag.ParallelComputeUnavailable)
                    Swag.print("unavailable ") }
                Swag.require(a[0] == 0)
                Swag.registerParallelFillProvider(ref provider)
                expect parallel for #gpu |ref a| i in bound(2) to bound(66) { a[i] = 100 + 3 * cast(u32, i) }
                Swag.require(bounds == 2 and calls == 1)
                Swag.require(a[1] == 0 and a[2] == 106 and a[66] == 298 and a[67] == 0)
                expect parallel for #gpu |ref a| i in 1 until 1 { a[i] = 100 + 3 * cast(u32, i) }
                expect parallel for #gpu |ref a| i in 8 to 7 { a[i] = 100 + 3 * cast(u32, i) }
                expect parallel for #gpu |ref a| i in 1 { a[i] = 47 + 4 * cast(u32, i) }
                Swag.require(calls == 2 and a[0] == 47)
                catch parallel for #gpu |ref a| i in 0 to Swag.U64.Max { a[i] = 1 + 3 * cast(u32, i) }
                as e { Swag.require(e is Swag.ParallelComputeRangeError)
                    Swag.print("range ") }
                catch parallel for #gpu |ref a| i in 3 { a[i] = 4294967295 + 2 * cast(u32, i) }
                as e { Swag.require(e is Swag.ParallelComputeRangeError)
                    Swag.print("range ") }
                Swag.require(calls == 2)
                Swag.print("ok\n")
            }
            """
    expectOutput(source, "unavailable range range ok\n")
}

// An unsupported forced target must never silently become a CPU loop.
#test
{
    let source =
        """
            #main
            {
                var a: [10] u32
                var b: [10] u64
                parallel for #gpu |ref a| i in 1 { a[i] = 100 + 3 * cast(u32, i) }
                expect parallel for #gpu |ref b| i in 1 { b[i] = i }
                expect parallel for #gpu |ref a| i in 1 { a[0] = 100 + 3 * cast(u32, i) }
                expect parallel for #gpu |ref a| i in 1 { a[i] = a[i] + 3 * cast(u32, i) }
                expect parallel for #gpu |ref a| i in 1 { a[i] = 2 + 3 * cast(u32, i)
                    Swag.print(i) }
                expect parallel for #gpu |ref a| i in 1 { a[i] = cast(u32, i) * 4294967295 }
                expect parallel for #gpu |ref a| i in 1 { a[i] = cast(u32, i) - 1 }
                expect parallel for #gpu |ref a| i in 1 { a[i] = cast(u32, i) / cast(u32, i) }
                expect parallel for #gpu |ref a, ref b| i in 1 { a[i] = cast(u32, b[i]) }
            }
            """
    let expected =
        """
            5:5 sema_err_fallible_call_requires_handler: call to fallible function 'parallel for #gpu' needs 'try', 'catch', 'expect', or 'assume'; [help] use 'try' to propagate from a 'fail' function, 'catch' to recover locally, or 'expect' to stop on error
            6:12 sema_err_parallel_gpu: 'parallel for #gpu' needs one 'ref' u32 array, optionally one or two 'const' u32 inputs or one input and one u32 value
            7:45 sema_err_parallel_gpu: 'parallel for #gpu' needs one assignment to the captured array at the loop index
            8:54 sema_err_parallel_gpu: 'parallel for #gpu' needs a u32 literal, the loop index cast to u32 or a supported arithmetic expression
            9:45 sema_err_parallel_gpu: 'parallel for #gpu' needs one assignment to the captured array at the loop index
            11:54 sema_err_parallel_gpu: 'parallel for #gpu' needs arithmetic that fits in u32 over the array, or an explicit '#wrap' on this operator
            12:54 sema_err_parallel_gpu: 'parallel for #gpu' needs arithmetic that fits in u32 over the array, or an explicit '#wrap' on this operator
            13:54 sema_err_parallel_gpu: 'parallel for #gpu' needs a positive literal divisor
            14:12 sema_err_parallel_gpu: 'parallel for #gpu' needs one 'ref' u32 array, optionally one or two 'const' u32 inputs or one input and one u32 value
            """
    expectMessages(source, expected)
}

// The generated record reaches the same provider in interpreted and compiled programs.
#test
{
    let source =
        #raw """
            func observe(kernel: *const Swag.ShaderCode, values: [..] u32, first: u32) fail
            {
                Swag.require(kernel.words[0] == 0x07230203 and kernel.stage == .Compute)
                Swag.require(kernel.workgroup[0] == 64 and kernel.constantSize == 12)
                Swag.require(kernel.hasResourceInfo and kernel.resources.count == 1)
                let buffer = kernel.resources[0]
                Swag.require(buffer.kind == .Buffer and buffer.access == .Write and buffer.stride == 4)
                Swag.require(buffer.set == 0 and buffer.binding == 2 and buffer.descriptorOffset == 0)
                Swag.print(first, " ", values.count, "\n")
            }

            #main
            {
                var a: [70] u32
                expect parallel for #gpu |ref a| i in 0 { a[i] = cast(u32, i) }
                catch parallel for #gpu |ref a| i in 1 { a[i] = cast(u32, i) }
                as e { Swag.require(e is Swag.ParallelComputeUnavailable)
                    Swag.print("unavailable ") }
                Swag.registerParallelKernelProvider(ref observe)
                expect parallel for #gpu |ref a| i in 2 to 66 { a[i] = cast(u32, i) * cast(u32, i) }
            }
            """
    expectOutput(source, "unavailable 2 65\n")
}

// Both orders describe the same input and output. A shorter source and an alias of
// the destination fail before the provider is called.
#test
{
    let source =
        #raw """
            func observe(kernel: *const Swag.ShaderCode, values: [..] u32, source: [..] const u32, first, scalar: u32) fail
            {
                Swag.require(scalar == 0 and kernel.constantSize == 16 and kernel.hasResourceInfo and kernel.resources.count == 2)
                for r in kernel.resources
                {
                    Swag.require(r.set == 0 and r.binding == 2)
                    Swag.require(r.descriptorOffset == 0 ? (r.kind == .Buffer and r.access == .Write) : (r.descriptorOffset == 12 and r.kind == .ReadBuffer and r.access == .Read))
                }
                Swag.require(values.count == source.count)
                Swag.print(first, " ", values.count, " ", source[0], "\n")
            }

            #main
            {
                let top = 8_u32
                let mask = func|bits = (3 | top)|()->u32 => bits
                Swag.require(mask() == 11)
                var a: [12] u32
                var b: [10] u32
                b[2] = 23
                Swag.registerParallelTransformProvider(ref observe)
                expect parallel for #gpu |ref a, const b| i in 2 until 9 { a[i] = b[i] ^ cast(u32, i) }
                expect parallel for #gpu |const b, ref a| i in 2 to 9 { a[i] = (b[i] & 15) + cast(u32, i) }
                catch parallel for #gpu |ref a, const input = a| i in 2 to 9 { a[i] = input[i] ^ 7 }
                as e { Swag.require(e is Swag.ParallelComputeRangeError)
                    Swag.print("overlap\n") }
                catch parallel for #gpu |ref a, const b| i in 2 to 10 { a[i] = b[i] }
                as e { Swag.require(e is Swag.ParallelComputeRangeError)
                    Swag.print("bounds\n") }
            }
            """
    expectOutput(source, "2 7 23\n2 8 23\noverlap\nbounds\n")
}

#test
{
    let source =
        #raw """
            #main
            {
                var total = 0_u64
                let low   = 2_u64
                let high  = 4_u64

                parallel for #cpu |ref total, step = (low | high)| (3)
                {
                    discard Swag.atomicAdd(ref total, step)
                }

                Swag.require(total == 18)
                parallel for #cpu |ref total, step = low| _ in high | 3
                {
                    discard Swag.atomicAdd(ref total, step)
                }

                Swag.require(total == 32)
                parallel for #cpu |ref total, step = low| (high | 3)
                {
                    discard Swag.atomicAdd(ref total, step)
                }

                Swag.require(total == 46)
                parallel for #cpu |step = low, ref total| high | 3
                {
                    discard Swag.atomicAdd(ref total, step)
                }

                Swag.require(total == 60)
            }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #main
            {
                var a, b: [20] u32
                expect parallel for #gpu |ref a, const b| i in 1 until 20 { a[i] = b[i - 1] }
                expect parallel for #gpu |ref a, const b| i in 1 until 20 { a[i] = a[i] ^ b[i] }
                expect parallel for #gpu |ref a, const b| i in 1 until 20 { a[i] = b[i] + 1 }
            }
            """
    let expected =
        """
            4:72 sema_err_parallel_gpu: 'parallel for #gpu' needs an access to the captured input at the loop index
            5:72 sema_err_parallel_gpu: 'parallel for #gpu' needs an access to the captured input at the loop index
            6:72 sema_err_parallel_gpu: 'parallel for #gpu' needs arithmetic that fits in u32 over the array, or an explicit '#wrap' on this operator
            """
    expectMessages(source, expected)
}

// A by-value parameter and a named initializer are both passed once, after the two descriptors.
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

            #main
            {
                var a, b: [20] u32
                let mask = 8_u32
                Swag.registerParallelTransformProvider(ref observe)
                expect parallel for #gpu |ref a, const b, mask| i in 1 until 4 { a[i] = b[i] ^ mask }
                expect parallel for #gpu |const b, ref a, factor = nextMask()| i in 2 until 4 { a[i] = b[i] * #wrap factor }
                Swag.print(calls, "\n")
            }
            """
    expectOutput(source, "1 8\n2 17\n1\n")
}

#test
{
    let source =
        """
            #main
            {
                var a, b: [20] u32
                var mask = 1_u32
                expect parallel for #gpu |ref a, const b, mask| i in 5 { a[i] = b[i] + mask }
                expect parallel for #gpu |ref a, const b, ref mask| i in 5 { a[i] = b[i] ^ mask }
            }
            """
    let expected =
        """
            5:69 sema_err_parallel_gpu: 'parallel for #gpu' needs arithmetic that fits in u32 over the array, or an explicit '#wrap' on this operator
            6:12 sema_err_parallel_gpu: 'parallel for #gpu' needs one 'ref' u32 array, optionally one or two 'const' u32 inputs or one input and one u32 value
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        #raw """
            union Shared { total: u32, values: [2] u32 }
            var calls, bounds: u32
            func provider(input: [..] const u32)->u64 fail
            {
                calls += 1
                if input.count == 1 { fail Swag.BaseError{"provider"} }
                var subtotal: u64
                for value in input { subtotal += cast(u64, value) }
                return subtotal
            }
            func bound(value: u64)->u64
            {
                bounds += 1
                return value
            }
            #main
            {
                var a: [70] u32
                for i in a.count { a[i] = cast(u32, i) }
                var total = 7_u32
                expect parallel for #gpu |const a, reduce total with +| i in 0 { total += a[i] }
                catch parallel for #gpu |reduce total with +, const a| i in 1 { total += a[i] }
                as e { Swag.require(e is Swag.ParallelComputeUnavailable)
                    Swag.print("unavailable ") }
                Swag.require(total == 7)
                Swag.registerParallelSumProvider(ref provider)
                expect parallel for #gpu |const a, reduce total with +| i in bound(2) to bound(66) { total += a[i] }
                Swag.require(bounds == 2 and calls == 1 and total == 2217)
                expect parallel for #gpu |reduce total with +, const a| i in 67 until 70 { total += a[i] }
                Swag.require(total == 2421 and calls == 2)
                a[1] = Swag.U32.Max
                catch parallel for #gpu |const a, reduce total with +| i in 2 { total += a[i] }
                as e { Swag.require(e is Swag.ParallelComputeRangeError)
                    Swag.print("overflow ") }
                Swag.require(total == 2421 and calls == 3)
                catch parallel for #gpu |const a, reduce total with +| i in 1 { total += a[i] }
                as e { Swag.require(e is Swag.BaseError)
                    Swag.print("failure ") }
                Swag.require(total == 2421 and calls == 4)
                var shared: Shared
                shared.total = 42
                catch parallel for #gpu |const shared.values, reduce shared.total with +| i in 2 { total += values[i] }
                as e { Swag.require(e is Swag.ParallelComputeRangeError)
                    Swag.print("overlap ") }
                Swag.require(shared.total == 42 and calls == 4)
                Swag.print(total, "\n")
            }
            """
    expectOutput(source, "unavailable overflow failure overlap 2421\n")
}

#test
{
    let source =
        #raw """
            #main
            {
                var a: [5] u32
                var total: u32
                var wide: u64
                expect parallel for #gpu |const a, reduce total with +| i in 5 { total += a[i % 5] }
                expect parallel for #gpu |const a, reduce total with +| i in 5 { total += a[i]
                    Swag.print(i) }
                expect parallel for #gpu |const a, reduce total with +| i in 5 { total += #wrap a[i] }
                expect parallel for #gpu |const a, reduce total with ^| i in 5 { total ^= a[i] }
                expect parallel for #gpu |const a, reduce wide with +| i in 5 { wide += cast(u64, a[i]) }
                expect parallel for #gpu |reduce total with +| i in 5 { total += cast(u32, i) }
            }
            """
    let expected =
        """
            6:68 sema_err_parallel_gpu: 'parallel for #gpu' needs one checked 'sum += input[i]' using the loop index
            7:68 sema_err_parallel_gpu: 'parallel for #gpu' needs one checked 'sum += input[i]' using the loop index
            9:68 sema_err_parallel_gpu: 'parallel for #gpu' needs one checked 'sum += input[i]' using the loop index
            10:12 sema_err_parallel_gpu: 'parallel for #gpu' needs a numeric range, one u32 reduction with '+', 'min' or 'max' and one 'const' u32 array
            11:12 sema_err_parallel_gpu: 'parallel for #gpu' needs a numeric range, one u32 reduction with '+', 'min' or 'max' and one 'const' u32 array
            12:12 sema_err_parallel_gpu: 'parallel for #gpu' needs a numeric range, one u32 reduction with '+', 'min' or 'max' and one 'const' u32 array
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        #raw """
            func observe(shader: *const Swag.ShaderCode, values: [..] u32, first: u32) fail
            {
                Swag.print(shader.constantSize, " ", first, " ", values.count, "\n")
            }
            #main
            {
                Swag.registerParallelKernelProvider(ref observe)
                var a: [80] u32
                expect parallel for #gpu |ref a| i in 1 until 75
                {
                    let x = cast(u32, i)
                    let bias: u32 = 3
                    let factor = 7_u32
                    let mapped = x * factor + bias
                    a[i] = mapped * mapped
                }
            }
            """
    expectOutput(source, "12 1 74\n")
}

#test
{
    let source =
        #raw """
            func host()->u32 => 5
            #main
            {
                var a, input: [50] u32
                expect parallel for #gpu |ref a| i in 50 { var x = cast(u32, i)
                    a[i] = x }
                expect parallel for #gpu |ref a| i in 50 { let x = host()
                    a[i] = x }
                expect parallel for #gpu |ref a| i in 50 { if i > 1 { continue }
                    a[i] = 2 }
                expect parallel for #gpu |ref a| i in 50 { let x: u64 = i
                    a[i] = cast(u32, x) }
                expect parallel for #gpu |ref a, const input| i in 50 { let x = input[i]
                    a[i] = x + 1 }
                expect parallel for #gpu |ref a| i in 50 { a[i] = 0
                    a[i] = 1 }
                expect parallel for #gpu |ref a| i in 50 { let x = 1
                    a[i] = cast(u32, x) }
            }
            """
    let expected =
        """
            5:52 sema_err_parallel_gpu: 'parallel for #gpu' needs only simple 'let' bindings before the final assignment
            7:56 sema_err_parallel_gpu: 'parallel for #gpu' needs a named helper in the same file with one or two positional u32 arguments and a u32 result
            9:48 sema_err_parallel_gpu: 'parallel for #gpu' needs only simple 'let' bindings before the final assignment
            11:52 sema_err_parallel_gpu: 'parallel for #gpu' needs an initialized 'let' binding of type u32
            14:16 sema_err_parallel_gpu: 'parallel for #gpu' needs arithmetic that fits in u32 over the array, or an explicit '#wrap' on this operator
            15:48 sema_err_parallel_gpu: 'parallel for #gpu' needs only simple 'let' bindings before the final assignment
            17:56 sema_err_parallel_gpu: 'parallel for #gpu' needs a '_u32' suffix or a 'u32' annotation for a literal binding
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        #raw """
            #global #[Swag.StrictSafety]
            #main
            {
                var a: [5] u32
                parallel for |ref a| i in 1 to 3 { a[i] = 2 + 3 * cast(u32, i) }
                Swag.print(a[0], " ", a[1], " ", a[3], " ", a[4], "\n")
            }
            """
    expectOutput(source, "0 5 11 0\n")
}

#test
{
    let source =
        #raw """
            var calls, bounds: u32
            func provider(values: [..] u32, start, base, factor: u32) fail
            {
                calls += 1
                if base == 99
                {
                    values[0] = 777
                    return
                }
                if base == 13 { fail Swag.BaseError{"device"} }
                for i in values.count { values[i] = base + factor * (start + cast(u32, i)) }
            }

            func bound(value: u64)->u64
            {
                bounds += 1
                return value
            }
            #main
            {
                var a: [80] u32
                let profile = Swag.ComputeProfile{nativeUnitsPerMs: 1, gpuUnitsPerMs: 10000, downloadBytesPerMs: 10000}
                Swag.setParallelFillProfile(ref profile)
                parallel for |ref a| i in 1 until 5 { a[i] = 100 + 3 * cast(u32, i) }
                Swag.require(a[4] == 112)
                Swag.setParallelFillProfile(null)
                Swag.registerParallelFillProvider(ref provider)
                parallel for |ref a| i in 5 until 10 { a[i] = 100 + 3 * cast(u32, i) }
                Swag.require(a[9] == 127 and calls == 0)
                Swag.setParallelFillProfile(ref profile)
                parallel for #cpu |ref a| i in 10 until 15 { a[i] = 100 + 3 * cast(u32, i) }
                parallel for |ref a| i in 15 until 20 { a[i] = cast(u32, i) * 2 }
                parallel for |ref a| i in 4 until 4 { a[i] = 100 + 3 * cast(u32, i) }
                Swag.require(a[14] == 142 and a[19] == 38 and calls == 0)
                parallel for |ref a| i in bound(20) to bound(59) { a[i] = 100 + 3 * cast(u32, i) }
                Swag.print(calls, " ", bounds, " ", a[20], " ", a[59], " ", a[60], "\n")
                expect parallel for |ref a| i in 60 until 70 { a[i] = 13 + 2 * cast(u32, i) }
                Swag.print(calls, " ", a[60], " ", a[69], " ", a[70], "\n")
                parallel for |ref a| i in 1 { a[i] = 99 + 3 * cast(u32, i) }
                Swag.require(calls == 3 and a[0] == 777)
                Swag.setParallelFillProfile(null)
                parallel for |ref a| i in 1 { a[i] = 99 + 3 * cast(u32, i) }
                Swag.require(calls == 3 and a[0] == 99)
            }
            """

    // Auto never probes hardware under the interpreter. In compiled modes the sentinel
    // verifies that the native closure does not run again after successful publication.
    expectCompiledOutput(source, "1 2 160 277 0\n2 133 151 0\n")
}

#test
{
    let source =
        #raw """
            #global #[Swag.StrictSafety]
            #main
            {
                var a: [133] u32
                for i in a.count { a[i] = cast(u32, i) * 413 + 57 }
                var lo = Swag.U32.Max
                var hi = 0_u32
                parallel for |const a, reduce lo with min, reduce hi with max| i in 1 until 127
                {
                    lo = Swag.min(lo, a[i])
                    hi = Swag.max(hi, a[i])
                }
                Swag.print(lo, " ", hi, "\n")
            }
            """
    expectOutput(source, "470 52095\n")
}

#test
{
    let source =
        #raw """
            var calls: u32
            func provider(input: [..] const u32, isMax: bool)->u32 fail
            {
                calls += 1
                if input.count == 1 { fail Swag.BaseError{"provider"} }
                var result = input[0]
                for value in input
                {
                    result = isMax ? Swag.max(result, value) : Swag.min(result, value)
                }
                return result
            }
            #main
            {
                var a: [8] u32 = [0, 7, 4, 8, 8, 6, 4, 99]
                var lo = 22_u32
                var hi = 1_u32
                expect parallel for #gpu |const a, reduce lo with min| i in 0 { lo = Swag.min(lo, a[i]) }
                catch parallel for #gpu |const a, reduce hi with max| i in 8 { hi = Swag.max(hi, a[i]) }
                as e { Swag.require(e is Swag.ParallelComputeUnavailable)
                    Swag.print("unavailable\n") }
                Swag.require(lo == 22 and hi == 1)
                Swag.registerParallelExtremeProvider(ref provider)
                expect parallel for #gpu |const a, reduce lo with min| i in 1 to 6 { lo = Swag.min(lo, a[i]) }
                expect parallel for #gpu |reduce hi with max, const a| i in 1 until 7 { hi = Swag.max(hi, a[i]) }
                Swag.print(lo, " ", hi, "\n")
                hi = 33
                expect parallel for #gpu |const a, reduce hi with max| i in 1 until 7 { hi = Swag.max(hi, a[i]) }
                catch parallel for #gpu |const a, reduce lo with min| i in 1 { lo = Swag.min(lo, a[i]) }
                as e { Swag.require(e is Swag.BaseError)
                    Swag.print("failure\n") }
                Swag.print(calls, " ", lo, " ", hi, "\n")
            }
            """
    expectOutput(source, "unavailable\n4 8\nfailure\n4 4 33\n")
}

#test
{
    let source =
        #raw """
            func min(x, y: u32)->u32 => x + y
            #main
            {
                var a: [5] u32
                var best: u32
                var wide: u64
                parallel for |reduce wide with min| i in 5 { wide = Swag.min(wide, i) }
                parallel for |const a, reduce best with max| i in 5 { best = Swag.min(best, a[i]) }
                parallel for |const a, reduce best with min| i in 5 { best = min(best, a[i]) }
                parallel for |const a, reduce best with min| i in 5 { best = Swag.min(best, a[i] ^ best) }
                expect parallel for #gpu |const a, reduce best with max| i in 5 { best = Swag.max(best, a[i % 5]) }
            }
            """
    let expected =
        """
            7:19 sema_err_reduction_invalid: the 'min' reduction needs a u32 variable
            8:59 sema_err_reduction_read: this can only be 'best = Swag.max(best, value)' in the loop; [help] read 'best' after the loop
            8:75 sema_err_reduction_read: this can only be 'best = Swag.max(best, value)' in the loop; [help] read 'best' after the loop
            9:59 sema_err_reduction_read: this can only be 'best = Swag.min(best, value)' in the loop; [help] read 'best' after the loop
            9:70 sema_err_reduction_read: this can only be 'best = Swag.min(best, value)' in the loop; [help] read 'best' after the loop
            10:88 sema_err_reduction_read: this can only be 'best = Swag.min(best, value)' in the loop; [help] read 'best' after the loop
            11:69 sema_err_parallel_gpu: 'parallel for #gpu' needs one 'total = Swag.max(total, input[i])' using the loop index
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        #raw """
            #global #[Swag.StrictFloat]
            var calls: u32
            func provider(shader: *const Swag.ShaderCode, values: [..] f32, source: [..] const f32, first: u32, scalar: f32) fail
            {
                calls += 1
                Swag.require(shader.hasResourceInfo and shader.resources.count == 2)
                Swag.require(values.count == source.count and source[0] == -2.0)
                if shader.constantSize == 20
                {
                    let words = shader.words
                    var modes, rounded: u32
                    var at = 5_u64
                    while at < words.count
                    {
                        let opcode = words[at] & 0xFFFF
                        let length = words[at] >> 16
                        if opcode == 16 and length == 4 and words[at + 3] == 32
                        {
                            switch words[at + 2]
                            {
                            case 4459: modes |= 1
                            case 4461: modes |= 2
                            case 4462: modes |= 4
                            }
                        }
                        if opcode == 71 and length == 3 and words[at + 2] == 42 { rounded += 1 }
                        at += length
                    }
                    Swag.require(modes == 7 and rounded == 2)
                }
                Swag.print(shader.constantSize, " ", first, " ", values.count, " ", cast #bit (u32, scalar), "\n")
            }
            #main
            {
                var a, input: [72] f32
                input[2] = -2.0
                let scale = 2.0_f32
                expect parallel for #gpu |ref a, const input| i in 0 { a[i] = input[i] }
                catch parallel for #gpu |ref a, const input| i in 1 { a[i] = input[i] + 1.0 }
                as error { Swag.require(error is Swag.ParallelComputeUnavailable)
                    Swag.print("unavailable\n") }
                Swag.registerParallelFloatTransformProvider(ref provider)
                expect parallel for #gpu |const input, ref a| i in 2 until 67 { a[i] = input[i] * 0.5_f32 }
                expect parallel for #gpu |scale, ref a, const input| i in 2 to 66
                {
                    let v = input[i]
                    let product: f32 = v * scale
                    a[i] = product + 1.0
                }
                catch parallel for #gpu |ref a, const src = a| i in 1 { a[i] = src[i] }
                as error { Swag.require(error is Swag.ParallelComputeRangeError)
                    Swag.print("overlap\n") }
                Swag.require(calls == 2)
            }
            """
    expectOutput(source, "unavailable\n16 2 65 0\n20 2 65 1073741824\noverlap\n")
}

#test
{
    let source =
        #raw """
            #global #[Swag.StrictFloat]
            #main
            {
                var input, output: [4] f32
                input[1] = cast #bit (f32, 0xBF800001_u32)
                let scale = cast #bit (f32, 0x3F7FFFFE_u32)
                parallel for #cpu |ref output, const input, scale| i in 4
                {
                    let v = input[i] * scale
                    output[i] = v + 1.0
                }

                Swag.print(cast #bit (u32, output[1]), "\n")
            }
            """
    expectOutput(source, "0\n")
}

#test
{
    let source =
        #raw """
            #main
            {
                var a, input: [8] f32
                expect parallel for #gpu |ref a| i in 8 { a[i] = 2.0 }
                expect parallel for #gpu |ref a, const input| i in 8 { a[i] = input[i] / 2.0 }
                expect parallel for #gpu |ref a, const input| i in 8 { a[i] = input[i % 4] }
                expect parallel for #gpu |ref a, const input| i in 8 { let n = 1.0
                    a[i] = input[i] + cast(f32, n) }
                expect parallel for #gpu |ref a, const input| i in 8 { a[i] = Swag.sqrt(input[i]) }
            }
            """
    let expected =
        """
            4:12 sema_err_parallel_gpu: 'parallel for #gpu' needs one 'ref' f32 array and either two 'const' f32 inputs or one input and an optional f32 value
            5:67 sema_err_parallel_gpu: 'parallel for #gpu' needs f32 input elements, scalar values, addition, subtraction or multiplication
            6:67 sema_err_parallel_gpu: 'parallel for #gpu' needs an access to the captured input at the loop index
            7:68 sema_err_parallel_gpu: 'parallel for #gpu' needs an '_f32' suffix or a 'f32' annotation for a literal binding
            9:72 sema_err_parallel_gpu: 'parallel for #gpu' needs f32 input elements, scalar values, addition, subtraction or multiplication
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        #raw """
            var calls, bounds: u32
            func bound(n: u64)->u64
            {
                bounds += 1
                return n
            }
            func observe(shader: *const Swag.ShaderCode, values: [..] u32, left, right: [..] const u32, first: u32) fail
            {
                calls += 1
                Swag.require(shader.constantSize == 20 and shader.hasResourceInfo and shader.resources.count == 3)
                Swag.require(left.count == values.count and right.count == values.count)
                var seen: u32
                for r in shader.resources
                {
                    Swag.require(r.set == 0 and r.binding == 2 and r.stride == 4)
                    switch r.descriptorOffset
                    {
                    case 0:  Swag.require(r.access == .Write)
                        seen |= 1
                    case 12: Swag.require(r.access == .Read)
                        seen |= 2
                    case 16: Swag.require(r.access == .Read)
                        seen |= 4
                    }
                }
                Swag.require(seen == 7)
                Swag.print(first, " ", values.count, " ", left[0], " ", right[0], "\n")
            }
            #main
            {
                var a, b: [75] u32
                var c: [70] u32
                b[3] = 17
                c[3] = 99
                expect parallel for #gpu |ref a, const b, const c| i in 0 { a[i] = b[i] ^ c[i] }
                catch parallel for #gpu |ref a, const b, const c| i in 1 { a[i] = b[i] ^ c[i] }
                as error { Swag.require(error is Swag.ParallelComputeUnavailable)
                    Swag.print("unavailable\n") }
                Swag.registerParallelBinaryTransformProvider(ref observe)
                expect parallel for #gpu |const c, ref a, const b| i in bound(3) to bound(67)
                {
                    let v = b[i] * #wrap 3
                    a[i] = v ^ c[i]
                }
                expect parallel for #gpu |const b, const second = b, ref a| i in 3 until 7 { a[i] = b[i] ^ second[i] }
                catch parallel for #gpu |const b, ref a, const other = a| i in 3 until 7 { a[i] = b[i] ^ other[i] }
                as error { Swag.require(error is Swag.ParallelComputeRangeError)
                    Swag.print("overlap\n") }
                catch parallel for #gpu |ref a, const b, const c| i in 71 { a[i] = b[i] ^ c[i] }
                as error { Swag.require(error is Swag.ParallelComputeRangeError)
                    Swag.print("bounds\n") }
                Swag.require(calls == 2 and bounds == 2)
            }
            """
    expectOutput(source, "unavailable\n3 65 99 17\n3 4 17 17\noverlap\nbounds\n")
}

#test
{
    let source =
        #raw """
            #global #[Swag.StrictSafety]
            #main
            {
                var a: [8] u32
                var b: [8] u32
                b[3] = 4
                catch parallel for #gpu |const b, const other = b, ref a| i in 2 until 7
                {
                    let v = b[i] * #wrap 3
                    a[i] = v ^ other[i]
                }
                as error
                {
                    Swag.require(error is Swag.ParallelComputeUnavailable)
                    parallel for #cpu |const b, const other = b, ref a| i in 2 until 7
                    {
                        let v = b[i] * #wrap 3
                        a[i] = v ^ other[i]
                    }
                }

                Swag.print(a[3], "\n")
            }
            """
    expectOutput(source, "8\n")
}

#test
{
    let source =
        #raw """
            #main
            {
                var a, b, c: [70] u32
                expect parallel for #gpu |ref a, const b, const c| i in 70 { a[i] = b[i] ^ c[i % 4] }
                expect parallel for #gpu |ref a, const b, const c| i in 70 { a[i] = b[i] + c[i] }
                let mask = 255_u32
                expect parallel for #gpu |ref a, const b, const c, mask| i in 70 { a[i] = b[i] ^ c[i] ^ mask }
            }
            """
    let expected =
        """
            4:80 sema_err_parallel_gpu: 'parallel for #gpu' needs an access to the captured input at the loop index
            5:73 sema_err_parallel_gpu: 'parallel for #gpu' needs arithmetic that fits in u32 over the array, or an explicit '#wrap' on this operator
            7:12 sema_err_parallel_gpu: 'parallel for #gpu' needs one 'ref' u32 array, optionally one or two 'const' u32 inputs or one input and one u32 value
            """
    expectMessages(source, expected)
}
