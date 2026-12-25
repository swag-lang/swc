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

// Textures and images: the format says what can be read without being named in the capabilities.
#test
{
    let report = shaders("""
            alias F32x2 = #simd [2] f32
            alias S32x2 = #simd [2] s32

            #[Swag.Shader(.Compute), Swag.Workgroup(8, y: 8)]
            func images(push: Push)
            {
                let at      = cast(S32x2, Gpu.globalInvocationId().xy)
                let texture = Gpu.texture2D(0, 0, push.source)
                let linear  = Gpu.sampler(0, 1, push.count)
                let uv      = (cast(F32x2, at) + 0.5) / cast(F32x2, Gpu.extent(texture))
                var sum     = Gpu.sampleLevel(texture, linear, uv, 0) + Gpu.gather(texture, linear, uv, 2)
                sum += Gpu.fetch(texture, at) + Gpu.fetch(texture, at)
                let image = Gpu.image2D(0, 3, push.target, .Rgba16F)
                Gpu.store(image, at, sum + Gpu.load(image, at))
                Gpu.store(Gpu.image2D(0, 3, push.target + Gpu.localInvocationId().x, .Rg32F), at, sum)
            }
        """)

    // The same texel is read once.
    Swag.require(report.count(.ImageSampleExplicitLod) == 1 and
                 report.count(.ImageGather) == 1 and
                 report.count(.ImageFetch) == 1 and
                 report.count(.ImageQuerySizeLod) == 1)
    Swag.require(report.count(.ImageRead) == 1 and report.count(.ImageWrite) == 2)
    Swag.require(report.count(.TypeImage) == 3 and report.shaders[0].statistics.splitVectors == 0)
}

// A texture is read where the program does it, and not for a choice that does not need it.
#test
{
    let report = shaders("""
            #[Swag.Shader(.Compute)]
            func choose(push: Push)
            {
                let at      = cast(#simd [2] s32, Gpu.globalInvocationId().xy)
                let texture = Gpu.texture2D(0, 0, push.source)
                let value   = push.count == 0 ? push.scale : Gpu.fetch(texture, at).x
                Gpu.buffer!{f32}(0, 2, push.target)[at.x] = value
            }
        """)
    Swag.require(report.count(.SelectionMerge) == 1 and report.count(.ImageFetch) == 1)
}

// The reads of textures that do not wait for one another follow one another, whatever is computed between them.
#test
{
    let report = shaders("""
            #[Swag.Shader(.Compute)]
            func blur(push: Push)
            {
                let at      = cast(#simd [2] s32, Gpu.globalInvocationId().xy)
                let texture = Gpu.texture2D(0, 0, push.source)
                var sum     = Gpu.fetch(texture, at) * push.scale
                sum += Gpu.fetch(texture, [at.x + 1, at.y]) * 0.5
                sum += Gpu.fetch(texture, [at.x, at.y + 1]) * 0.25
                let last = Gpu.fetch(texture, [cast(s32, sum.x), at.y])
                Gpu.buffer!{F32x4}(0, 2, push.target)[at.x] = sum + last
            }
        """)

    // Each sum is a fused operation, and the last read needs them.
    let sums    = report.placesOf(.ExtInst)
    let fetches = report.placesOf(.ImageFetch)
    Swag.require(fetches.count == 4 and sums.count == 2)
    Swag.require(fetches[2] < sums[0] and sums[1] < fetches[3])
}

// The numbers that several invocations change, in a buffer and in the memory of the workgroup.
#test
{
    let report = shaders("""
            struct Count { total: u32; lowest: s32; parts: [4] u32 }
            groupshared var Shared: [8] u32
            groupshared var Seen: u32

            #[Swag.Shader(.Compute), Swag.Workgroup(32)]
            func count(push: Push)
            {
                let counts = Gpu.buffer!{Count}(0, 2, push.target)
                let index  = Gpu.localInvocationIndex()
                Gpu.atomicAdd(ref counts[0].total, 1)
                Gpu.atomicAdd(ref counts[0].total, 1)
                Gpu.atomicMin(ref counts[0].lowest, -cast(s32, index))
                Gpu.atomicMax(ref counts[index].parts[index & 3], 7)
                Shared[index & 7] = index
                Gpu.atomicOr(ref Seen, 1_u32 << (index & 31))
                Gpu.memoryBarrier(.Buffer | .Workgroup)
                Gpu.workgroupBarrier()
                let old = Gpu.atomicCompareExchange(ref counts[1].total, 3, Seen)
                counts[2].total = old + Shared[(index + 1) & 7] + Gpu.atomicExchange(ref counts[3].total, 4)
            }
        """)
    Swag.require(report.count(.AtomicIAdd) == 2 and
                 report.count(.AtomicSMin) == 1 and
                 report.count(.AtomicUMax) == 1 and
                 report.count(.AtomicOr) == 1 and
                 report.count(.AtomicCompareExchange) == 1 and
                 report.count(.AtomicExchange) == 1)
    Swag.require(report.count(.ControlBarrier) == 1 and report.count(.MemoryBarrier) == 1)
    Swag.require(report.shaders[0].statistics.wordAccesses == 0)
}

// A shift by a masked amount stays on 32 bits, although the literal makes it a wider one.
#test
{
    let report = shaders("""
            #[Swag.Shader(.Compute)]
            func shift(push: Push)
            {
                let index  = Gpu.globalInvocationId().x
                let target = Gpu.buffer!{u32}(0, 2, push.target)
                target[index] = 1 << (index & 31)
            }
        """)

    // The types are those of the numbers, of `f32` and of `void`: none has 64 bits.
    Swag.require(report.count(.UConvert) == 0)
}

// What a condition decides has one place: no test is made twice, and nothing leaves a choice early.
#test
{
    let report = shaders("""
            #[Swag.Shader(.Compute)]
            func decide(push: Push)
            {
                let index  = Gpu.globalInvocationId().x
                let source = Gpu.buffer!{u32}(0, 2, push.source)
                let target = Gpu.buffer!{u32}(0, 2, push.target)
                var result = 0_u32
                if source[index] < 4 and source[index + 1] > 5 { result = source[7]; }
                else { result = source[8] * 3; }
                if (source[index + 2] == 0 or source[index + 3] == 3) and source[index + 4] == 5 { result += source[9]; }
                while result < push.count and target[result] != 0 { result += 1; }
                target[index] = result
            }
        """)
    let cost   = report.shaders[0].statistics
    Swag.require(cost.earlyExits == 0 and cost.exitFlags == 0 and report.count(.Switch) == 0)
}

// `Swag.StrictFloat` rounds each operation on a number and on lanes, in a function, a block and what is copied in them.
#test
{
    let report = shaders("""
            #[Swag.StrictFloat]
            func exact(a, b: f32)->f32 => a * b + a
            func free(a, b: f32)->f32 => a * b + a
            #[Swag.StrictFloat]
            func around(a, b: f32)->f32 => free(b, a)

            #[Swag.Shader(.Compute)]
            func round(push: Push)
            {
                let index  = Gpu.globalInvocationId().x
                let target = Gpu.buffer!{F32x4}(0, 2, push.target)
                let value  = target[index]
                var result = value * value.x + value
                #[Swag.StrictFloat]
                {
                    result = result * value.y + value
                }

                target[index + 1] = [exact(value.x, value.y), free(value.z, value.x), around(value.w, value.y), 1]
                target[index]     = result
            }
        """)

    // A product and a sum for each of the three that are strict, and one operation for each of the other two.
    Swag.require(report.countDecorated(.NoContraction) == 6)
    Swag.require(report.count(.ExtInst) == 2)
}

// The members of a structure stay values beside an array that is read at an index known when it runs.
#test
{
    let report = shaders("""
            struct State { planes: [4] F32x4; count: u32; isOpen: bool; low: [3] f32 }

            #[Swag.Shader(.Compute)]
            func split(push: Push)
            {
                let index  = Gpu.globalInvocationId().x
                let target = Gpu.buffer!{F32x4}(0, 2, push.target)
                var state: State
                for i in 4_u32 { state.planes[i] = target[i]; }
                state.count  = push.count
                state.isOpen = push.count > 3
                state.low[0] = cast(f32, index)
                target[index] = state.isOpen ? state.planes[index & 3] * state.low[0] : state.planes[state.count & 3]
            }
        """)

    // The array alone has a variable.
    Swag.require(report.shaders[0].statistics.wordAccesses == 0)
    Swag.require(report.count(.Variable) == 4, Format.toString("%", report.count(.Variable)).toString())
}

// A program that ends in a choice has no scope to leave for that: Mesa makes a loop of each one.
#test
{
    let report = shaders("""
            #[Swag.Shader(.Compute)]
            func leave(push: Push)
            {
                let index  = Gpu.globalInvocationId().x
                let target = Gpu.buffer!{u32}(0, 2, push.target)
                if target[index] == 0 { return; }
                if push.count > 2
                {
                    target[index] = 3
                    if target[index + 1] == 4 { return; }
                    target[index + 1] = 5
                }

                target[index + 2] = 6
            }
        """)
    Swag.require(report.shaders[0].statistics.earlyExits == 0 and report.count(.Switch) == 0)
}

// A loop with few turns is written once for each, with the calls and the choices that it has.
#test
{
    let report = shaders("""
            #[Swag.Shader(.Compute)]
            func turns(push: Push)
            {
                let index  = Gpu.globalInvocationId().x
                let source = Gpu.buffer!{F32x4}(0, 2, push.source)
                let target = Gpu.buffer!{f32}(0, 2, push.target)
                var isIn   = true
                for i in 6_u32
                {
                    let plane = source[index + i]
                    if Swag.vecDot(plane, source[index]) < -Swag.abs(plane.w) { isIn = false; }
                }

                target[index] = isIn ? 1 : 0
            }
        """)
    Swag.require(report.count(.LoopMerge) == 0)
}

// The programs that the design measures compile, with every address followed.
#test
{
    let lights     = #include("../../../../../../docs/design/shaders/measures/lights.swg")
    let cull       = #include("../../../../../../docs/design/shaders/measures/cull.swg")
    let taa        = #include("../../../../../../docs/design/shaders/measures/taa.swg")
    let clustercut = #include("../../../../../../docs/design/shaders/measures/clustercut.swg")
    for text in [cast(string, lights), cast(string, cull), cast(string, taa), cast(string, clustercut)]
    {
        let report = compileShaders(text)
        for ref shader in report.shaders
        {
            Swag.require(shader.statistics.wordAccesses == 0)
        }
    }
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

    for it in [
        ("Gpu.store(Gpu.image2D(0, 3, 0, push.count == 0 ? Swag.Gpu.ImageFormat.R32F : .Rgba8), [1, 2], [1, 2, 3, 4])", "a shader cannot have an image whose format is not a constant"),
        ("Gpu.buffer!{F32x4}(0, 2, 0)[0] = Gpu.gather(Gpu.texture2D(0, 0, 0), Gpu.sampler(0, 1, 0), [0, 0], push.count)", "a channel that is not a constant"),
        ("Gpu.memoryBarrier(cast(Swag.Gpu.MemoryKind, push.count))", "a barrier whose memories are not a constant"),
        ("var x = 1_u32; Gpu.atomicAdd(ref x, push.count)", "an atomic on something else than a buffer or a 'groupshared' variable"),
        ("Local += 1", "a shader cannot have a 'tls' variable")]
    {
        let text   = Format.toString("%\ntls var Local: u32\n#[Swag.Shader(.Compute)] func f(push: Push) { %; }", Header, it.item0)
        let report = lowerShaderText(text.toString())
        let told   = report.shaders.isEmpty() ? report.message.toString() : report.shaders[0].failure.toString()
        Swag.require(told == it.item1, told)
    }

    let report = lowerShaderText("""
            struct Push { depth, target: u32 }
            func climb(depth: u32)->u32 => depth == 0 ? 1_u32 : climb(depth - 1) * depth + climb(depth / 2)
            #[Swag.Shader(.Compute)]
            func f(push: Push) { Swag.Gpu.buffer!{u32}(0, 2, push.target)[0] = climb(push.depth); }
        """)
    Swag.require(report.shaders[0].failure == "a call to a function that is not known when it is compiled, or that calls itself")
}
