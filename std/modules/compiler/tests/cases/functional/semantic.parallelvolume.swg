#global private

// Exercise the volume ABI and error paths without a compute device. The mock
// provider observes the live descriptor offsets and only the logical volume.
#test
{
    let source =
        #raw """
            var calls, shapes, masks: u32
            func shape()->Swag.Grid3
            {
                shapes += 1
                return Swag.grid3(5, 3, 7)
            }
            func mask()->u32
            {
                masks += 1
                return 17
            }
            func observe(shader: *const Swag.ShaderCode, values: [..] u32, source: [..] const u32, width, height, depth, scalar: u32) fail
            {
                calls += 1
                Swag.require(shader.constantSize == (scalar == 0 ? 20 : 24))
                Swag.require(shader.workgroup[0] == 4 and shader.workgroup[1] == 4 and shader.workgroup[2] == 4)
                Swag.require(shader.hasResourceInfo and shader.resources.count == 2)
                for r in shader.resources
                {
                    Swag.require(r.set == 0 and r.binding == 2)
                    Swag.require(r.descriptorOffset == 0 ? (r.kind == .Buffer and r.access == .Write) : (r.descriptorOffset == 16 and r.kind == .ReadBuffer and r.access == .Read))
                }
                Swag.require(width == 5 and height == 3 and depth == 7 and values.count == 105 and source.count == 105)
                if scalar == 13 { fail Swag.BaseError{"device"} }
                for i in source.count
                {
                    let n = cast(u32, i)
                    let x = n % width
                    let y = n / width % height
                    let z = n / (width * height)
                    values[i] = scalar == 0 ? source[i] : source[i] ^ scalar ^ (x + 10 * y + 100 * z)
                }
            }
            #main
            {
                var a, b: [110] u32
                var small: [104] u32
                let grid = Swag.grid3(5, 3, 7)
                a[104] = 33
                b[105] = 99
                catch parallel for #gpu |ref b, const a| at in grid { b[at.index] = a[at.index] }
                as e { Swag.require(e is Swag.ParallelComputeUnavailable) }
                Swag.registerParallelVolumeTransformProvider(ref observe)
                expect parallel for #gpu |ref b, const a| at in Swag.grid3(Swag.U32.Max, Swag.U32.Max, 0) { b[at.index] = a[at.index] }
                catch parallel for #gpu |ref b, const input = b| at in grid { b[at.index] = input[at.index] }
                as e { Swag.require(e is Swag.ParallelComputeRangeError) }
                catch parallel for #gpu |ref b, const small| at in grid { b[at.index] = small[at.index] }
                as e { Swag.require(e is Swag.ParallelComputeRangeError) }
                catch parallel for #gpu |ref b, const a| at in Swag.grid3(Swag.U32.Max, Swag.U32.Max, 2) { b[at.index] = a[at.index] }
                as e { Swag.require(e is Swag.ParallelComputeRangeError) }
                Swag.require(calls == 0)
                expect parallel for #gpu |const a, ref b| at in grid { b[at.index] = a[at.index] }
                Swag.require(calls == 1 and b[104] == 33)
                expect parallel for #gpu |bits = mask(), ref b, const a| at in shape()
                {
                    let v = a[at.index] ^ bits
                    b[at.index] = v ^ (at.x + 10 * at.y + 100 * at.z)
                }
                catch parallel for #gpu |ref b, const a, bits = 13_u32| at in grid { b[at.index] = a[at.index] ^ bits }
                as e { Swag.require(e is Swag.BaseError) }
                Swag.print(calls, " ", shapes, " ", masks, " ", a[104], " ", b[104], " ", b[105], "\n")
            }
            """
    var parsed  = ParsedSources.from([source])
    var program = lowerSources(parsed.sources.toSlice())
    Swag.require(program.errorCount == 0 and program.shaders.count == 8)
    for ref shader in program.shaders
    {
        requireValidSpirv(shader)
    }

    expectOutput(source, "3 1 1 33 576 99\n")
}

#test
{
    let source =
        #raw """
            #main
            {
                var a, b: [32] u32
                let grid = Swag.grid3(3, 3, 3)
                expect parallel for #gpu |ref b, const a| at in grid { b[at.index] = a[at.z] }
                expect parallel for #gpu |ref b, const a| at in grid { b[at.index] = a[at.index + 1] }
                expect parallel for #gpu |ref b, const a| at in grid { b[at.index] = a[at.index] + 1 }
                expect parallel for #gpu |ref b, const a| at in grid { b[at.y] = a[at.index] }
            }
            """
    let expected =
        """
            5:74 sema_err_parallel_gpu: 'parallel for #gpu' needs an access to the captured input at cell.index
            6:74 sema_err_parallel_gpu: 'parallel for #gpu' needs an access to the captured input at cell.index
            7:74 sema_err_parallel_gpu: 'parallel for #gpu' needs arithmetic that fits in u32 over the array, or an explicit '#wrap' on this operator
            8:58 sema_err_parallel_gpu: 'parallel for #gpu' needs one assignment to the captured array at cell.index
            """
    expectMessages(source, expected)
}
