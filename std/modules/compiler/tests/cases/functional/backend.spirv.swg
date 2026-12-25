// Shaders written in Swag, compiled to SPIR-V. `spirv-val` checks each module where it is installed.

using Core

// The arguments of a shader, a buffer to read and one to write.
private const Header =
    """
        using Swag
        alias F32x3 = #simd [3] f32
        alias F32x4 = #simd [4] f32
        alias U32x3 = #simd [3] u32
        struct Item { position: F32x3; size: f32; color: F32x3; kind: u32 }
        struct Push { matrix: [4] F32x4; count, source, target: u32; scale: f32 }
    """

private func shaders(text: string)->ShaderReport
{
    let source = Format.toString("%\n%", Header, text)
    return compileShaders(source.toString())
}

// A copied element is read at once, and a vector stays one value.
#test
{
    let report = shaders("""
            #[Swag.Shader(.Compute), Swag.Workgroup(8, y: 4)]
            func scale(push: Push)
            {
                let index = Gpu.globalInvocationId().x
                let item  = Gpu.buffer!{Item}(0, 2, push.source)[index]
                Gpu.buffer!{F32x4}(0, 2, push.target)[index] = [item.position * item.size + item.color, push.scale]
            }
        """)
    Swag.require(report.shaders.count == 1 and report.shaders[0].name == "scale")
    let cost = report.shaders[0].statistics
    Swag.require(cost.wordAccesses == 0 and
                 cost.splitVectors == 0 and
                 cost.earlyExits == 0 and
                 cost.exitFlags == 0)
    Swag.require(report.count(.ExtInst) == 1 and
                 report.count(.VectorTimesScalar) == 0 and
                 report.count(.FAdd) == 0 and
                 report.count(.Store) == 1)

    // The built-in value, three push constants and the element.
    Swag.require(report.count(.Load) == 5)
    Swag.require(report.count(.IMul) == 0 and report.count(.IAdd) == 0 and report.count(.Bitcast) == 0)
}

// Every shape of a loop and of an early return.
#test
{
    let report = shaders("""
            func firstOf(items: [*] const Item, count, kind: u32)->u32
            {
                for i in count
                {
                    if items[i].kind == kind { return i }
                }

                return count
            }

            func depthOf(value: f32, count: u32)->f32
            {
                var result = value
                for i in count
                {
                    for j in count
                    {
                        if result > 100 { return result }
                        if result < cast(f32, j) { continue }
                        if result == cast(f32, i) { break }
                        result = result * 1.5 + cast(f32, i * j)
                    }

                    result += 1
                }

                return result
            }

            func choose(kind: u32, value: f32)->f32
            {
                switch kind
                {
                case 0:    return value
                case 1, 2: return value * 2
                case 7:    return 0
                default:   break
                }

                var x = value
                while x > 1 and kind > 3 { x *= 0.5 }
                return x
            }

            #[Swag.Shader(.Compute), Swag.Workgroup(64)]
            func walk(push: Push)
            {
                let index = Gpu.globalInvocationId().x
                let items = Gpu.buffer!{Item}(0, 2, push.source)
                let first = firstOf(items, push.count, index)
                if first == push.count { return; }
                let value = depthOf(items[first].size, push.count) + choose(items[first].kind, push.scale)
                Gpu.buffer!{f32}(0, 2, push.target)[index] = value
            }
        """)
    Swag.require(report.count(.LoopMerge) == 4)
    Swag.require(report.count(.Return) >= 1)
}

// The numbers of a device: masks, conversions and functions.
#test
{
    let report = shaders("""
            #[Swag.Shader(.Compute)]
            func numbers(push: Push)
            {
                let index  = Gpu.globalInvocationId()
                let source = Gpu.buffer!{F32x3}(0, 2, push.source)
                let a      = source[index.x]
                let b      = source[index.y]
                let near   = Swag.vecSelect(a < b, a, b)
                var sum    = Swag.min(near, a) + Swag.max(near, b) + Swag.sqrt(Swag.abs(a))
                if Swag.vecAny(a > b) and not Swag.vecAll(a == b) { sum *= 2.0 }
                sum += cast(F32x3, cast(U32x3, b)) + Swag.vecCross(a, b)
                sum.x = Swag.pow(sum.y, 2.5_f32) + Swag.atan2(sum.z, 2.0_f32)
                let bits = Swag.countOnes(index.x) + Swag.trailingZeros(index.y) + Swag.leadingZeros(index.z)
                sum.z += cast(f32, bits) + cast(f32, cast(s32, index.x) >> 3)
                Gpu.buffer!{F32x3}(0, 2, push.target)[index.z * 2 + 1] = sum
            }
        """)
    Swag.require(report.count(.Any) == 1 and report.count(.All) == 1)
    Swag.require(report.shaders[0].statistics.wordAccesses == 0)
}

// An index into a table of constants, a local array and push constants.
#test
{
    let report = shaders("""
            const Weights: [4] f32 = [0.1, 0.2, 0.3, 0.4]

            #[Swag.Shader(.Compute)]
            func tables(push: Push)
            {
                let index = Gpu.localInvocationIndex()
                var values: [8] f32
                for i in 8_u32 { values[i] = Weights[i & 3] * push.scale }
                let row = push.matrix[index & 3]
                Gpu.buffer!{f32}(0, 2, push.target)[index] = values[index & 7] + row.w
            }
        """)
    Swag.require(report.shaders[0].statistics.wordAccesses == 0)
}

// Cheap tests are one truth value, a choice of numbers a selection and a choice of vectors one variable.
#test
{
    let report = shaders("""
            #[Swag.Shader(.Compute)]
            func choose(push: Push)
            {
                let index = Gpu.globalInvocationId()
                let limit = index.x < 8 ? index.y : index.z
                var color: F32x4
                if index.x == 4 or index.x == 5
                {
                    color = index.y > 3 ? [push.scale, 1, 2, push.scale] : [0, push.scale, push.scale, 1]
                }

                Gpu.buffer!{F32x4}(0, 2, push.target)[limit] = color
            }
        """)
    Swag.require(report.count(.LogicalOr) == 1 and report.count(.Select) == 1)
    Swag.require(report.count(.Switch) == 0 and report.count(.Variable) == 3)

    // Few vectors are made on the way.
    Swag.require(report.count(.CompositeConstruct) == 3 and report.shaders[0].statistics.splitVectors == 0)
}

// The turns of a short loop become values, and what does not change leaves the other ones.
#test
{
    let report = shaders("""
            #[Swag.Shader(.Compute)]
            func product(push: Push)
            {
                let index = Gpu.globalInvocationId().x
                var rows: [4] F32x4
                for i in 4 { rows[i] = push.matrix[i] * push.scale }

                var sum: F32x4
                for i in push.count { sum += rows[1] * cast(f32, i) + push.matrix[0] * push.scale }
                Gpu.buffer!{F32x4}(0, 2, push.target)[index] = sum + rows[0] + rows[3]
            }
        """)
    Swag.require(report.count(.LoopMerge) == 1 and
                 report.count(.VectorTimesScalar) == 2 and
                 report.count(.ExtInst) == 2)
}

// A buffer that nothing writes has a table of its own, and cannot be written.
#test
{
    let text   = """
            #[Swag.Shader(.Compute)]
            func copy(push: Push)
            {
                let index  = Gpu.globalInvocationId().x
                let source = Gpu.%!{F32x4}(0, 2, push.source)
                let target = Gpu.buffer!{F32x4}(0, 2, push.target)
                target[index] = source[index]
            }
        """
    let apart  = shaders(Format.toString(text, "readBuffer"))
    let shared = shaders(Format.toString(text, "buffer"))
    Swag.require(apart.count(.Variable) == 4 and shared.count(.Variable) == 3)

    // The offset of the array of each one, and what says that the first one is not written.
    Swag.require(apart.count(.MemberDecorate) == shared.count(.MemberDecorate) + 2)

    let wrong = lowerShaderText(Format.toString("%\n%", Header, """
            #[Swag.Shader(.Compute)]
            func write(push: Push)
            {
                let source = Gpu.readBuffer!{F32x4}(0, 2, push.source)
                cast #unconst([*] F32x4, source)[0] = [1, 2, 3, 4]
            }
        """))
    Swag.require(wrong.shaders[0].failure == "a write to a buffer that 'Gpu.readBuffer' gives", wrong.message)
}

// What a device cannot do is told, with its name.
#test
{
    for it in [
        ("#[Swag.Shader(.Compute)] func f()->u32 { return 1 }", "a shader cannot have a compute entry point that returns a value"),
        ("#[Swag.Shader(.Compute)] func f(x: u32) { discard x }", "a shader cannot have an entry point with another parameter than the structure of its push constants")]
    {
        let report = lowerShaderText(it.item0)
        Swag.require(report.message == it.item1, report.message.toString())
    }

    let report = lowerShaderText("""
            struct Push { depth, target: u32 }
            func climb(depth: u32)->u32 => depth == 0 ? 1_u32 : climb(depth - 1) * depth + climb(depth / 2)
            #[Swag.Shader(.Compute)]
            func f(push: Push) { Swag.Gpu.buffer!{u32}(0, 2, push.target)[0] = climb(push.depth); }
        """)
    Swag.require(report.shaders[0].failure == "a call to a function that is not known when it is compiled, or that calls itself")
}
