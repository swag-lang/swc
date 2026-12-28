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
                as e { Swag.require(e is Swag.ParallelComputeUnavailable); Swag.print("unavailable ") }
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
                as e { Swag.require(e is Swag.ParallelComputeRangeError); Swag.print("range ") }
                catch parallel for #gpu |ref a| i in 3 { a[i] = 4294967295 + 2 * cast(u32, i) }
                as e { Swag.require(e is Swag.ParallelComputeRangeError); Swag.print("range ") }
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
                expect parallel for #gpu |ref a| i in 1 { a[i] = 2 + 3 * cast(u32, i); Swag.print(i) }
                expect parallel for #gpu |ref a| i in 1 { a[i] = cast(u32, i) * 4294967295 }
                expect parallel for #gpu |ref a| i in 1 { a[i] = cast(u32, i) - 1 }
                expect parallel for #gpu |ref a| i in 1 { a[i] = cast(u32, i) / cast(u32, i) }
                expect parallel for #gpu |ref a, ref b| i in 1 { a[i] = cast(u32, b[i]) }
            }
            """
    let expected =
        """
            5:5 sema_err_fallible_call_requires_handler: call to fallible function 'parallel for #gpu' needs 'try', 'catch', 'expect', or 'assume'; [help] use 'try' to propagate from a 'fail' function, 'catch' to recover locally, or 'expect' to stop on error
            6:12 sema_err_parallel_gpu: 'parallel for #gpu' needs one mutable u32 array captured by reference
            7:45 sema_err_parallel_gpu: 'parallel for #gpu' needs one assignment to the captured array at the loop index
            8:54 sema_err_parallel_gpu: 'parallel for #gpu' needs a u32 literal, the loop index cast to u32 or a supported arithmetic expression
            9:45 sema_err_parallel_gpu: 'parallel for #gpu' needs one assignment to the captured array at the loop index
            10:54 sema_err_parallel_gpu: 'parallel for #gpu' needs arithmetic that fits in u32 over the array, or an explicit '#wrap' on this operator
            11:54 sema_err_parallel_gpu: 'parallel for #gpu' needs arithmetic that fits in u32 over the array, or an explicit '#wrap' on this operator
            12:54 sema_err_parallel_gpu: 'parallel for #gpu' needs a positive literal divisor
            13:12 sema_err_parallel_gpu: 'parallel for #gpu' needs one mutable u32 array captured by reference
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
                as e { Swag.require(e is Swag.ParallelComputeUnavailable); Swag.print("unavailable ") }
                Swag.registerParallelKernelProvider(ref observe)
                expect parallel for #gpu |ref a| i in 2 to 66 { a[i] = cast(u32, i) * cast(u32, i) }
            }
            """
    expectOutput(source, "unavailable 2 65\n")
}
