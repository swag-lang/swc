#global private

// Read the actual device code. Even when two operations share operands
// they must remain distinct and round after each step.
private func checkFloatOps(shader: *const SpirvShader, expectedAdds, expectedProducts: u32, expectedSubs: u32 = 0)
{
    requireValidSpirv(shader)
    let words = shader.words.toSlice()
    var modes, rounded, adds, products, subs: u32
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
        else if op == cast(u32, SpvOp.FSub)
        {
            subs += 1
        }
        else if op == cast(u32, SpvOp.FAdd)
        {
            adds += 1
        }

        at += length
    }

    Swag.require(modes == 7 and
                 adds == expectedAdds and
                 products == expectedProducts and
                 subs == expectedSubs and
                 rounded == expectedAdds + expectedProducts + expectedSubs)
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
        let expected = shader.constantSize == 32 ? 1_u32 : 0_u32
        checkFloatOps(shader, expected, expected)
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
                expect parallel for #gpu |ref b, const a, scale| i in 12 { b[i] = -a[i] + scale }
                expect parallel for #gpu |ref b, const a, scale| i in 12 { b[i] = a[i] / scale }
                expect parallel for #gpu |ref b, const a| i in 12 { b[i] = a[i + 1] }
                expect parallel for #gpu |ref b, const a| i in 12 { b[i] = a[i] * 2.0 }
                expect parallel for #gpu |ref b, const a| i in 12 { b[i] = a[i].wzyx }
                expect parallel for #gpu |ref b, const a, value = 2.0_f32| i in 12 { b[i] = a[i] * value }
                var x, y: [20] #simd [8] f32
                expect parallel for #gpu |ref x, const y| i in 12 { x[i] = y[i] }
            }
            """
    let expected =
        """
            6:71 sema_err_parallel_gpu: 'parallel for #gpu' needs '#simd [4] f32' input elements, a captured vector, addition, subtraction or multiplication
            7:71 sema_err_parallel_gpu: 'parallel for #gpu' needs '#simd [4] f32' input elements, a captured vector, addition, subtraction or multiplication
            8:64 sema_err_parallel_gpu: 'parallel for #gpu' needs an access to the captured input at the loop index
            9:71 sema_err_parallel_gpu: 'parallel for #gpu' needs '#simd [4] f32' input elements, a captured vector, addition, subtraction or multiplication
            10:64 sema_err_parallel_gpu: 'parallel for #gpu' needs '#simd [4] f32' input elements, a captured vector, addition, subtraction or multiplication
            11:12 sema_err_parallel_gpu: 'parallel for #gpu' needs one 'ref' and one 'const' array of '#simd [4] f32' and optionally one vector of that type
            13:12 sema_err_parallel_gpu: 'parallel for #gpu' needs a two-, three- or four-lane vector of u32 or f32
            """
    expectMessages(source, expected)
}

// Guard a partial 8x8 workgroup and load all three border modes as f32.
// Without an Auto profile the unqualified copy still runs its native closure.
#test
{
    let source =
        #raw """
            #global #[Swag.StrictFloat]
            var calls: u32
            func provider(kernel: *const Swag.ShaderCode, values: [..] f32, source: [..] const f32, width, height: u32, scalar: f32) fail
            {
                calls += 1
                Swag.require(width == 13 and height == 9 and source.count == 117 and values.count == 117)
                Swag.require(kernel.hasResourceInfo and kernel.resources.count == 2)
                Swag.require(kernel.workgroup[0] == 8 and kernel.workgroup[1] == 8 and kernel.workgroup[2] == 1)
                if calls == 1
                {
                    Swag.require(kernel.constantSize == 16 and scalar == 0)
                    values[0] = source[0]
                    return
                }

                Swag.require(kernel.constantSize == 20 and scalar == 0.25)
                values[0] = (source[0] + source[12]) * scalar + source[13]
            }
            #main
            {
                var a, b, host: [117] f32
                a[0] = 4
                a[12] = 8
                a[13] = 16
                let grid = Swag.grid2(13, 9)
                let scale = 0.25_f32
                Swag.registerParallelFloatGridTransformProvider(ref provider)
                expect parallel for #gpu |ref b, const a| at in grid { b[at.index] = a[at.index] }
                Swag.require(b[0] == 4)
                parallel for |ref host, const a| at in grid { host[at.index] = a[at.index] }
                Swag.require(host[0] == 4 and calls == 1)
                parallel for #cpu |scale, const a, ref host| at in grid
                {
                    let pair = a[at.clampedIndex(-1, 0)] + a[at.wrappedIndex(-1, 0)]
                    host[at.index] = pair * scale + a[at.mirroredIndex(0, -1)]
                }
                expect parallel for #gpu |scale, const a, ref b| at in grid
                {
                    let pair = a[at.clampedIndex(-1, 0)] + a[at.wrappedIndex(-1, 0)]
                    b[at.index] = pair * scale + a[at.mirroredIndex(0, -1)]
                }
                Swag.print(calls, b[0] == 19 and host[0] == b[0])
            }
            """
    var parsed  = ParsedSources.from([source])
    var program = lowerSources(parsed.sources.toSlice())
    Swag.require(program.errorCount == 0 and program.shaders.count == 3)
    for ref shader in program.shaders
    {
        let mapped = shader.constantSize == 20
        checkFloatOps(shader, mapped ? 2 : 0, mapped ? 1 : 0)
    }

    expectOutput(source, "2true")
}

#test
{
    let source =
        #raw """
            #main
            {
                var a, b: [20] f32
                let grid = Swag.grid2(4, 5)
                expect parallel for #gpu |ref b, const a| at in grid
                {
                    b[at.index] = a[at.index] / 2.0
                }
                expect parallel for #gpu |ref b, const a| at in grid
                {
                    b[at.index] = a[at.wrappedIndex(-2, 0)]
                }
                expect parallel for #gpu |ref b, const a, const second = a| at in Swag.grid3(2, 2, 5)
                {
                    b[at.index] = a[at.index] + second[at.x]
                }
                expect parallel for #gpu |ref b, const a| at in Swag.grid3(2, 2, 5)
                {
                    b[at.index] = a[at.z]
                }
            }
            """
    let expected =
        """
            7:23 sema_err_parallel_gpu: 'parallel for #gpu' needs f32 input elements, scalar values, addition, subtraction or multiplication
            11:25 sema_err_parallel_gpu: 'parallel for #gpu' needs literal wrappedIndex offsets of -1, 0 or 1
            15:37 sema_err_parallel_gpu: 'parallel for #gpu' needs an access to the captured input at cell.index
            19:23 sema_err_parallel_gpu: 'parallel for #gpu' needs an access to the captured input at cell.index
            """
    expectMessages(source, expected)
}

// A product adjacent to a difference must not become a fused multiply-subtract.
// Exercise both operand orders and the same strict controls for every layout.
#test
{
    let source =
        #raw """
            #global #[Swag.StrictFloat]
            alias V = #simd [4] f32
            #main
            {
                var a, b: [17] f32
                let scale = 1.25_f32
                expect parallel for #gpu |const a, ref b, scale| i in 17
                {
                    b[i] = a[i] * scale - a[i]
                }
                expect parallel for #gpu |const a, ref b, scale| at in Swag.grid2(3, 5)
                {
                    b[at.index] = a[at.wrappedIndex(-1, 0)] - a[at.index] * scale
                }
                var x, y: [17] V
                let factors: V = [1, 2, 3, 4]
                expect parallel for #gpu |const x, ref y, factors| i in 17
                {
                    y[i] = x[i] * factors - x[i]
                }
            }
            """
    var parsed  = ParsedSources.from([source])
    var program = lowerSources(parsed.sources.toSlice())
    Swag.require(program.errorCount == 0 and program.shaders.count == 3)
    for ref shader in program.shaders
    {
        checkFloatOps(shader, 0, 1, 1)
    }
}

// A helper argument used twice still emits just one multiply and subtract.
// The ordinary relaxed loop remains native and requires no provider.
#test
{
    let source =
        #raw """
            #[Swag.StrictFloat]
            func twice(x: f32)->f32 => x + x
            #[Swag.StrictFloat]
            func adjust(x, factor: f32)->f32
            {
                let scale: f32 = multiply(x, factor)
                return scale - 1.0_f32
            }
            func copy(x: f32)->f32
            {
                let v = x
                return v
            }
            #[Swag.StrictFloat]
            func multiply(x, y: f32)->f32 => x * y
            func relaxed(x: f32)->f32 => x * 2.0_f32
            #main
            {
                var a, b: [20] f32
                let scale = 0.5_f32
                a[0] = 3
                catch parallel for #gpu |ref b, const a, scale| i in 20
                {
                    b[i] = twice(adjust(a[i], scale))
                }
                as error { Swag.require(error is Swag.ParallelComputeUnavailable) }
                catch parallel for #gpu |ref b, const a, scale| cell in Swag.grid2(5, 4)
                {
                    let v = copy(a[cell.clampedIndex(-1, 0)])
                    b[cell.index] = adjust(twice(v), scale)
                }
                as error { Swag.require(error is Swag.ParallelComputeUnavailable) }
                Swag.require(b[0] == 0)
                parallel for |ref b, const a| i in 20 { b[i] = relaxed(a[i]) }
                Swag.require(b[0] == 6)
            }
            """
    var parsed  = ParsedSources.from([source])
    var program = lowerSources(parsed.sources.toSlice())
    Swag.require(program.errorCount == 0 and program.shaders.count == 2)
    for ref shader in program.shaders
    {
        checkFloatOps(shader, 1, 1, 1)
    }

    expectOutput(source, "")
}

// A strict caller cannot turn a relaxed callee into a strict one.
#test
{
    let source =
        #raw """
            var sharedValue: f32
            func contract(a, b: f32)->f32 => a * b - 1.0_f32
            #[Swag.StrictFloat]
            func divide(a: f32)->f32 => a / 2.0_f32
            #[Swag.StrictFloat]
            func read(a: f32)->f32 => a + sharedValue
            #[Swag.StrictFloat]
            func recurse(a: f32)->f32 => recurse(a)
            #[Swag.StrictFloat]
            func write(a: f32)->f32
            {
                sharedValue = a
                return a
            }
            #[Swag.StrictFloat]
            func defaulted(a: f32, b = 1.0_f32)->f32 => a + b
            #[Swag.StrictFloat]
            func add(a, b: f32)->f32 => a + b
            #[Swag.StrictFloat]
            func test()
            {
                var a, b: [17] f32
                expect parallel for #gpu |ref b, const a| i in 17 { b[i] = contract(a[i], 0.5_f32) }
                expect parallel for #gpu |ref b, const a| i in 17 { b[i] = divide(a[i]) }
                expect parallel for #gpu |ref b, const a| i in 17 { b[i] = read(a[i]) }
                expect parallel for #gpu |ref b, const a| i in 17 { b[i] = recurse(a[i]) }
                expect parallel for #gpu |ref b, const a| i in 17 { b[i] = write(a[i]) }
                expect parallel for #gpu |ref b, const a| i in 17 { b[i] = defaulted(a[i]) }
                expect parallel for #gpu |ref b, const a| i in 17 { b[i] = add(b: a[i], a: 2.0_f32) }
            }
            func relaxed(x: f32)->f32
            {
                let product = x * x
                return product
            }
            #main
            {
                test()
                var a, b: [17] f32
                expect parallel for #gpu |ref b, const a| i in 17 { b[i] = relaxed(a[i]) }
            }
            """
    let expected =
        #raw """
            2:34 sema_err_parallel_gpu: 'parallel for #gpu' needs '#[Swag.StrictFloat]' on a helper that performs f32 arithmetic
            4:29 sema_err_parallel_gpu: 'parallel for #gpu' needs f32 input elements, scalar values, addition, subtraction or multiplication
            6:31 sema_err_parallel_gpu: 'parallel for #gpu' needs a helper that reads only its f32 parameters and earlier bindings
            8:30 sema_err_parallel_gpu: 'parallel for #gpu' needs a helper call chain without recursion
            12:5 sema_err_parallel_gpu: 'parallel for #gpu' needs only simple 'let' bindings before the helper return
            28:64 sema_err_parallel_gpu: 'parallel for #gpu' needs a named helper in the same file with one or two positional f32 arguments and an f32 result
            29:64 sema_err_parallel_gpu: 'parallel for #gpu' needs a named helper in the same file with one or two positional f32 arguments and an f32 result
            33:19 sema_err_parallel_gpu: 'parallel for #gpu' needs '#[Swag.StrictFloat]' on a helper that performs f32 arithmetic
            """
    expectMessages(source, expected)
}

// An ambiguous host call must never select a device helper by name.
#test
{
    let source =
        #raw """
            #[Swag.StrictFloat]
            func blend(value: f32, bias = 1.0_f32)->f32 => value + bias
            #[Swag.StrictFloat]
            func blend(value: f32, bias = 1_u32)->f32 => value + cast(f32, bias)
            #main
            {
                var a, b: [17] f32
                expect parallel for #gpu |ref b, const a| i in 17 { b[i] = blend(a[i]) }
            }
            """
    let expected =
        #raw """
            8:64 sema_err_ambiguous_symbol: ambiguous function name 'blend'
            2:6 sema_note_could_be: could refer to a function 'blend'
            4:6 sema_note_could_be: could refer to a function 'blend'
            8:64 sema_err_parallel_gpu: 'parallel for #gpu' needs a named helper in the same file with one or two positional f32 arguments and an f32 result
            """
    expectMessages(source, expected)
}

// Both forms of sampleOr keep the normal strict float modes, even for
// a single cell. An ordinary loop continues to use the native method.
#test
{
    let source =
        #raw """
            #main
            {
                var input, output: [117] f32
                let outside = 0.125_f32
                expect parallel for #gpu |const input, ref output, outside| at in Swag.grid2(13, 9)
                {
                    let a = at.sampleOr(input, -1, 0, outside)
                    let b = at.sampleOr(input, 0, 1, -2.0_f32)
                    output[at.index] = a + b
                }
                expect parallel for #gpu |const input, ref output| at in Swag.grid2(1, 1)
                {
                    output[at.index] = at.sampleOr(input, 1, -1, -0.0_f32)
                }
                parallel for |const input, ref output| at in Swag.grid2(1, 1)
                {
                    output[at.index] = at.sampleOr(input, 2, -3, -0.0_f32)
                }
            }
            """
    var parsed  = ParsedSources.from([source])
    var program = lowerSources(parsed.sources.toSlice())
    Swag.require(program.errorCount == 0 and program.shaders.count == 2)
    checkFloatOps(ref program.shaders[0], 1, 0)
    checkFloatOps(ref program.shaders[1], 0, 0)
}

#test
{
    let source =
        #raw """
            impl Swag.GridIndex2
            {
                public mtd const sampleOr(_: [..] const f32, _, _: s64, _: f64)->f32 => 1
            }
            #main
            {
                var input, output: [4] f32
                let shape = Swag.grid2(2, 2)
                expect parallel for #gpu |ref output, const input| at in shape
                {
                    output[at.index] = at.sampleOr(input, 1, -2, 8.0_f32)
                }
                expect parallel for #gpu |ref output, const input| at in shape
                {
                    output[at.index] = at.sampleOr(input, 0, 1, input[at.index])
                }
                expect parallel for #gpu |ref output, const input| at in shape
                {
                    output[at.index] = at.sampleOr(output, -1, 0, 5.0_f32) + input[at.index]
                }
                expect parallel for #gpu |ref output, const input| at in shape
                {
                    output[at.index] = at.sampleOr(input, 1_s64, 0_s64, 7.0_f64)
                }
            }
            """
    let expected =
        """
            11:28 sema_err_parallel_gpu: 'parallel for #gpu' needs literal sampleOr offsets of -1, 0 or 1
            15:28 sema_err_parallel_gpu: 'parallel for #gpu' needs an f32 literal or captured scalar for the sampleOr fallback
            19:28 sema_err_parallel_gpu: 'parallel for #gpu' needs the captured input as the first argument of sampleOr
            23:28 sema_err_parallel_gpu: 'parallel for #gpu' needs the GridIndex2.sampleOr method on the loop cell
            """
    expectMessages(source, expected)
}

// A second descriptor occupies the scalar slot. Check the real argument
// order and reject both overlap directions and short arrays before probing.
#test
{
    let source =
        #raw """
            var probes: u32
            func observe(shader: *const Swag.ShaderCode, values: [..] f32, left, right: [..] const f32, width, height: u32) fail
            {
                probes += 1
                Swag.require(width == 13 and height == 9 and values.count == 117)
                Swag.require(left.count == values.count and right.count == values.count)
                Swag.require(left[0] == 99 and right[0] == 17)
                Swag.require(shader.constantSize == 20 and shader.hasResourceInfo and shader.resources.count == 3)
                Swag.require(shader.workgroup[0] == 8 and shader.workgroup[1] == 8)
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
            }
            #[Swag.StrictFloat]
            func product(x, y: f32)->f32
            {
                let value = x * y
                return value
            }
            #main
            {
                var a, dst: [125] f32
                var b: [117] f32
                a[0] = 17
                b[0] = 99
                dst[0] = 33
                let grid = Swag.grid2(13, 9)
                catch parallel for #gpu |ref dst, const a, const b| at in grid
                {
                    dst[at.index] = a[at.index] * b[at.index]
                }
                as error { Swag.require(error is Swag.ParallelComputeUnavailable) }
                Swag.registerParallelFloatBinaryGridTransformProvider(ref observe)
                expect parallel for #gpu |ref dst, const a, const b| at in Swag.grid2(0, 9)
                {
                    dst[at.index] = a[at.index] * b[at.index]
                }
                catch parallel for #gpu |const a, ref dst, const other = dst| at in grid
                {
                    dst[at.index] = a[at.index] * other[at.index]
                }
                as error { Swag.require(error is Swag.ParallelComputeRangeError) }
                catch parallel for #gpu |const first = dst, ref dst, const b| at in grid
                {
                    dst[at.index] = first[at.index] * b[at.index]
                }
                as error { Swag.require(error is Swag.ParallelComputeRangeError) }
                catch parallel for #gpu |const a, const b, ref dst| at in Swag.grid2(12, 10)
                {
                    dst[at.index] = a[at.index] * b[at.index]
                }
                as error { Swag.require(error is Swag.ParallelComputeRangeError) }
                expect parallel for #gpu |const b, ref dst, const a| at in grid
                {
                    let x = at.sampleOr(a, -1, 0, -0.0_f32)
                    dst[at.index] = product(x, b[at.wrappedIndex(1, -1)])
                }
                Swag.require(probes == 1 and dst[0] == 33)
                parallel for |ref dst, const a, const b| at in grid
                {
                    dst[at.index] = a[at.index] * b[at.index]
                }
                Swag.require(probes == 1 and dst[0] == 1683)
            }
            """
    var parsed  = ParsedSources.from([source])
    var program = lowerSources(parsed.sources.toSlice())
    Swag.require(program.errorCount == 0 and program.shaders.count == 6)
    for ref shader in program.shaders
    {
        checkFloatOps(shader, 0, 1)
    }
    expectOutput(source, "")
}

#test
{
    let source =
        #raw """
            #main
            {
                var a, b, d: [117] f32
                let grid = Swag.grid2(13, 9)
                let outside = 0.125_f32
                expect parallel for #gpu |const a, const b, ref d, outside| at in grid
                {
                    d[at.index] = a[at.index] + at.sampleOr(b, 1, 0, outside)
                }
                expect parallel for #gpu |const a, const b, ref d| at in grid
                {
                    d[at.index] = a[at.index] + b[at.mirroredIndex(2, 0)]
                }
                expect parallel for #gpu |const a, const b, ref d| at in grid
                {
                    d[at.index] = a[at.index] + b[at.index] + d[at.index]
                }
                expect parallel for #gpu |const a, const b, ref d| at in grid
                {
                    d[at.index] = b[at.clampedIndex(1, 0)]
                }
                expect parallel for #gpu |const a, const b, ref d| i in 117
                {
                    d[i] = a[i] / b[i]
                }
            }
            """
    let expected =
        #raw """
            6:12 sema_err_parallel_gpu: 'parallel for #gpu' needs one 'ref' f32 grid and either two 'const' f32 inputs or one input and an optional f32 value
            12:39 sema_err_parallel_gpu: 'parallel for #gpu' needs literal mirroredIndex offsets of -1, 0 or 1
            16:51 sema_err_parallel_gpu: 'parallel for #gpu' needs an access to the captured input at cell.index
            18:37 sema_err_unused_capture: unused closure capture 'a'; [help] remove it from the capture list
            20:23 sema_err_parallel_gpu: 'parallel for #gpu' needs a read from each captured grid input
            24:16 sema_err_parallel_gpu: 'parallel for #gpu' needs f32 input elements, scalar values, addition, subtraction or multiplication
            """
    expectMessages(source, expected)
}

// Strictness belongs to the selected callee, not its caller.
#test
{
    let source =
        #raw """
            func relaxed(x: f32)->f32 => x * 2.0_f32
            #[Swag.StrictFloat]
            func outer(x: f32)->f32 => relaxed(x)
            #main
            {
                var a, b: [17] f32
                expect parallel for #gpu |ref b, const a| i in 17 { b[i] = outer(a[i]) }
            }
            """
    let expected =
        #raw """
            1:30 sema_err_parallel_gpu: 'parallel for #gpu' needs '#[Swag.StrictFloat]' on a helper that performs f32 arithmetic
            """
    expectMessages(source, expected)
}

// A volume moves the source descriptor to byte 16 and its scalar to byte
// 20. A missing provider and bad domains must not touch the destination.
#test
{
    let source =
        #raw """
            #global #[Swag.StrictFloat]
            var probes, captures: u32
            func factor()->f32
            {
                captures += 1
                return 0.5_f32
            }
            func observe(kernel: *const Swag.ShaderCode, values: [..] f32, source: [..] const f32,
                         width, height, depth: u32, scalar: f32) fail
            {
                probes += 1
                Swag.require(width == 5 and height == 3 and depth == 7)
                Swag.require(values.count == 105 and source.count == 105)
                Swag.require(kernel.hasResourceInfo and kernel.resources.count == 2)
                Swag.require(kernel.workgroup[0] == 4 and kernel.workgroup[1] == 4 and kernel.workgroup[2] == 4)
                for r in kernel.resources
                {
                    Swag.require(r.set == 0 and r.binding == 2 and r.stride == 4)
                    Swag.require(r.access == .Write ? r.descriptorOffset == 0 : r.access == .Read and r.descriptorOffset == 16)
                }
                if probes == 1
                {
                    Swag.require(kernel.constantSize == 20 and scalar == 0)
                    return
                }
                Swag.require(kernel.constantSize == 24 and scalar == 0.5_f32)
            }
            #main
            {
                var a, b: [109] f32
                var small: [104] f32
                a[104] = 3
                b[104] = 77
                let grid = Swag.grid3(5, 3, 7)
                catch parallel for #gpu |ref b, const a| v in grid { b[v.index] = a[v.index] }
                as e { Swag.require(e is Swag.ParallelComputeUnavailable) }
                Swag.registerParallelFloatVolumeTransformProvider(ref observe)
                expect parallel for #gpu |ref b, const a| v in Swag.grid3(Swag.U32.Max, Swag.U32.Max, 0) { b[v.index] = a[v.index] }
                catch parallel for #gpu |ref b, const input = b| v in grid { b[v.index] = input[v.index] }
                as e { Swag.require(e is Swag.ParallelComputeRangeError) }
                catch parallel for #gpu |ref b, const small| v in grid { b[v.index] = small[v.index] }
                as e { Swag.require(e is Swag.ParallelComputeRangeError) }
                catch parallel for #gpu |ref small, const a| v in grid { small[v.index] = a[v.index] }
                as e { Swag.require(e is Swag.ParallelComputeRangeError) }
                catch parallel for #gpu |ref b, const a| v in Swag.grid3(Swag.U32.Max, Swag.U32.Max, 2) { b[v.index] = a[v.index] }
                as e { Swag.require(e is Swag.ParallelComputeRangeError) }
                Swag.require(probes == 0 and b[104] == 77)
                expect parallel for #gpu |ref b, const a| v in grid { b[v.index] = a[v.index] }
                expect parallel for #gpu |scale = factor(), ref b, const a| v in grid
                {
                    let scaled = a[v.index] * scale
                    b[v.index] = scaled - 1.0_f32
                }
                parallel for |ref b, const a| v in grid { b[v.index] = a[v.index] }
                Swag.require(probes == 2 and captures == 1 and b[104] == 3)
            }
            """
    var parsed  = ParsedSources.from([source])
    var program = lowerSources(parsed.sources.toSlice())
    Swag.require(program.errorCount == 0 and program.shaders.count == 8)
    for ref shader, i in program.shaders
    {
        let ops = i == 7 ? 1_u32 : 0_u32
        checkFloatOps(shader, 0, ops, ops)
    }
    expectOutput(source, "")
}

// Two lanes occupy one native word. Check the absent and present scalar,
// including a by-value capture, an alias and a source shorter than the target.
#test
{
    let source =
        #raw """
            #global #[Swag.StrictFloat]
            alias V = #simd [2] f32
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
                values[0] = source[0] * scalar
            }
            #main
            {
                var a: [68] V
                var b, host: [72] V
                let operand: V = [5, 11]
                a[3] = [3, 7]
                catch parallel for #gpu |ref b, const a| i in 1 { b[i] = a[i] }
                as e { Swag.require(e is Swag.ParallelComputeUnavailable) }
                Swag.registerParallelF32x2TransformProvider(ref provider)
                catch parallel for #gpu |ref b, const input = b| i in 1 { b[i] = input[i] }
                as e { Swag.require(e is Swag.ParallelComputeRangeError) }
                catch parallel for #gpu |ref b, const a| i in 69 { b[i] = a[i] }
                as e { Swag.require(e is Swag.ParallelComputeRangeError) }
                parallel for #cpu |ref host, const a, operand| i in 3 to 67 { host[i] = a[i] * operand }
                expect parallel for #gpu |ref b, const a| i in 3 until 68 { b[i] = a[i] }
                expect parallel for #gpu |ref b, const a, operand| i in 3 to 67 { b[i] = a[i] * operand }
                expect parallel for #gpu |ref b, const a, const operand| i in 3 to 67 { b[i] = a[i] * operand }
                Swag.require(host[3][0] == b[3][0] and host[3][1] == b[3][1])
                Swag.print(calls, "\n")
            }
            """
    var parsed  = ParsedSources.from([source])
    var program = lowerSources(parsed.sources.toSlice())
    Swag.require(program.errorCount == 0 and program.shaders.count == 6)
    for ref shader in program.shaders
    {
        checkFloatOps(shader, 0, shader.constantSize == 24 ? 1_u32 : 0_u32)
    }

    expectOutput(source, "3\n")
}

// A copy and a strict scalar operand use distinct physical push sizes.
#test
{
    let source =
        #raw """
            alias V = #simd [3] f32
            #main
            {
                var a, b: [69] V
                let factor: V = [1, 2, 4]
                expect parallel for #gpu |ref b, const a| i in 3 to 67 { b[i] = a[i] }
                expect parallel for #gpu |ref b, const a, const factor| i in 3 to 67 { b[i] = a[i] * factor }
            }
            """
    var parsed  = ParsedSources.from([source])
    var program = lowerSources(parsed.sources.toSlice())
    Swag.require(program.errorCount == 0 and program.shaders.count == 2)
    for ref shader in program.shaders
    {
        Swag.require(shader.constantSize == 16 or shader.constantSize == 28)
        checkFloatOps(shader, 0, shader.constantSize == 28 ? 1_u32 : 0_u32)
        checkPackedTriple(shader)
    }
}

// A strict binary 1D map carries two descriptors after count and first.
// Bounds and alias failures must precede even a missing provider.
#test
{
    let source =
        #raw """
            var probes: u32
            func observe(shader: *const Swag.ShaderCode, values: [..] f32, left, right: [..] const f32, first: u32) fail
            {
                probes += 1
                Swag.require(first == 3 and values.count == 65 and left.count == 65 and right.count == 65)
                Swag.require(left[0] == 99 and right[0] == 17)
                Swag.require(shader.constantSize == 20 and shader.hasResourceInfo and shader.resources.count == 3)
                Swag.require(shader.workgroup[0] == 64 and shader.workgroup[1] == 1)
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
            }
            #[Swag.StrictFloat]
            func product(x, y: f32)->f32 { return x * y }
            #main
            {
                var a, dst: [73] f32
                var b: [68] f32
                a[3] = 17
                b[3] = 99
                dst[3] = 33
                expect parallel for #gpu |ref dst, const a, const b| i in 4 until 4 { dst[i] = a[i] * b[i] }
                catch parallel for #gpu |const a, ref dst, const other = dst| i in 1 { dst[i] = a[i] * other[i] }
                as e { Swag.require(e is Swag.ParallelComputeRangeError) }
                catch parallel for #gpu |const first = dst, ref dst, const b| i in 1 { dst[i] = first[i] * b[i] }
                as e { Swag.require(e is Swag.ParallelComputeRangeError) }
                catch parallel for #gpu |ref dst, const a, const b| i in 3 to 68 { dst[i] = a[i] * b[i] }
                as e { Swag.require(e is Swag.ParallelComputeRangeError) }
                catch parallel for #gpu |ref dst, const a, const b| i in 3 to 67 { dst[i] = a[i] * b[i] }
                as e { Swag.require(e is Swag.ParallelComputeUnavailable) }
                Swag.registerParallelFloatBinaryTransformProvider(ref observe)
                expect parallel for #gpu |const b, ref dst, const a| i in 3 until 68 { dst[i] = product(a[i], b[i]) }
                Swag.require(probes == 1 and dst[3] == 33)
                let profile = Swag.ComputeProfile{nativeUnitsPerMs: 1, gpuUnitsPerMs: 10000, uploadBytesPerMs: 10000, downloadBytesPerMs: 10000}
                Swag.setParallelComputeProfile(ref profile)
                parallel for |ref dst, const a, const b| i in 3 to 67 { dst[i] = product(a[i], b[i]) }
                Swag.require(probes == 1 and dst[3] == 1683)
            }
            """
    var parsed  = ParsedSources.from([source])
    var program = lowerSources(parsed.sources.toSlice())
    Swag.require(program.errorCount == 0 and program.shaders.count == 6)
    for ref shader in program.shaders
    {
        checkFloatOps(shader, 0, 1)
    }
    expectOutput(source, "")
}

// Grid3 has two source descriptors after the dimensions. Both immutable
// inputs must cover the whole volume before a provider can be selected.
#test
{
    let source =
        #raw """
            var probes: u32
            func observe(code: *const Swag.ShaderCode, values: [..] f32, left, right: [..] const f32, w, h, d: u32) fail
            {
                probes += 1
                Swag.require(w == 5 and h == 7 and d == 9)
                Swag.require(left.count == 315 and right.count == 315 and values.count == 315)
                Swag.require(left[314] == 5 and right[314] == 3)
                Swag.require(code.constantSize == 24 and code.hasResourceInfo and code.resources.count == 3)
                for n in code.workgroup { Swag.require(n == 4) }
                var seen: u32
                for r in code.resources
                {
                    Swag.require(r.stride == 4 and r.set == 0 and r.binding == 2)
                    switch r.descriptorOffset
                    {
                    case 0:  Swag.require(r.access == .Write)
                        seen |= 1
                    case 16: Swag.require(r.access == .Read)
                        seen |= 2
                    case 20: Swag.require(r.access == .Read)
                        seen |= 4
                    }
                }
                Swag.require(seen == 7)
            }
            #main
            {
                var a, b, d: [317] f32
                var small: [314] f32
                a[314] = 3
                b[314] = 5
                d[314] = 77
                let grid = Swag.grid3(5, 7, 9)
                expect parallel for #gpu |ref d, const a, const b| v in Swag.grid3(Swag.U32.Max, Swag.U32.Max, 0) { d[v.index] = a[v.index] + b[v.index] }
                catch parallel for #gpu |ref d, const a, const b| v in grid { d[v.index] = a[v.index] + b[v.index] }
                as e { Swag.require(e is Swag.ParallelComputeUnavailable) }
                catch parallel for #gpu |ref d, const a, const small| v in grid { d[v.index] = a[v.index] + small[v.index] }
                as e { Swag.require(e is Swag.ParallelComputeRangeError) }
                catch parallel for #gpu |ref d, const small, const b| v in grid { d[v.index] = small[v.index] + b[v.index] }
                as e { Swag.require(e is Swag.ParallelComputeRangeError) }
                catch parallel for #gpu |ref small, const a, const b| v in grid { small[v.index] = a[v.index] + b[v.index] }
                as e { Swag.require(e is Swag.ParallelComputeRangeError) }
                catch parallel for #gpu |ref d, const a, const x = d| v in grid { d[v.index] = a[v.index] + x[v.index] }
                as e { Swag.require(e is Swag.ParallelComputeRangeError) }
                catch parallel for #gpu |ref d, const x = d, const b| v in grid { d[v.index] = x[v.index] + b[v.index] }
                as e { Swag.require(e is Swag.ParallelComputeRangeError) }
                catch parallel for #gpu |ref d, const a, const b| v in Swag.grid3(Swag.U32.Max, Swag.U32.Max, 2) { d[v.index] = a[v.index] + b[v.index] }
                as e { Swag.require(e is Swag.ParallelComputeRangeError) }
                Swag.registerParallelFloatBinaryVolumeTransformProvider(ref observe)
                expect parallel for #gpu |const b, ref d, const a| v in grid { d[v.index] = a[v.index] + b[v.index] }
                Swag.require(probes == 1 and d[314] == 77)
                parallel for |const a, const b, ref d| v in grid { d[v.index] = a[v.index] + b[v.index] }
                Swag.require(probes == 1 and d[314] == 8)
            }
            """
    var parsed  = ParsedSources.from([source])
    var program = lowerSources(parsed.sources.toSlice())
    Swag.require(program.errorCount == 0 and program.shaders.count == 9)
    for ref shader in program.shaders
    {
        checkFloatOps(shader, 1, 0)
    }
    expectOutput(source, "")
}
