#global #[Swag.StrictSafety]
// Shaders written in Swag, compiled to SPIR-V. `spirv-val` checks each module where it is installed.

using Core

// The arguments of a shader, a buffer to read and one to write.
private const Header =
    """
        using Swag
        alias F32x3 = #simd [3] f32
        alias F32x4 = #simd [4] f32
        alias U32x3 = #simd [3] u32
        struct Item { position: F32x3, size: f32, color: F32x3, kind: u32 }
        struct Push { matrix: [4] F32x4, count, source, target: u32, scale: f32 }
    """

private func shaders(text: string)->ShaderReport
{
    let source = Format.toString("%\n%", Header, text)
    return compileShaders(source.toString())
}

// Returns the number that each decoration of a kind gives, in ascending order.
private func numbersOf(shader: *const SpirvShader, decoration: SpvDecoration)->Array!{u32}
{
    var result: #returntype
    var at = 5_u64
    while at < shader.words.count
    {
        let words = shader.words.toSlice()[at until shader.words.count]
        if words[0] & 0xFFFF == cast(u32, SpvOp.Decorate) and words[2] == cast(u32, decoration)
        {
            result.add(words[3])
        }

        at += words[0] >> 16
    }

    result.sort()
    return result
}

// Two ways write a vector whose lanes a loop then reads: both have the address of its variable, which stays an address after them.
#test
{
    let report = shaders("""
            #[Swag.Shader.Compute]
            func choose(push: Push)
            {
                let index        = Shader.globalInvocationId().x
                let value: F32x3 = [cast(f32, index), push.scale, 1]
                let weights      = push.scale == 0 ? cast(F32x3, [0, 1, 0]) : value / push.scale
                var sum          = 0_f32
                for lane in push.count where weights[lane] > 0
                {
                    sum += weights[lane]
                }

                Shader.buffer!{f32}(0, 2, push.target)[index] = sum
            }
        """)
    Swag.require(report.shaders.count == 1 and report.shaders[0].name == "choose")
}

// A copied element is read at once, and a vector stays one value.
#test
{
    let report = shaders("""
            #[Swag.Shader.Compute(8, y: 4)]
            func scale(push: Push)
            {
                let index = Shader.globalInvocationId().x
                let item  = Shader.buffer!{Item}(0, 2, push.source)[index]
                Shader.buffer!{F32x4}(0, 2, push.target)[index] = [item.position * item.size + item.color, push.scale]
            }
        """)
    Swag.require(report.shaders.count == 1 and report.shaders[0].name == "scale")
    let cost = report.shaders[0].statistics
    Swag.require(cost.wordAccesses == 0 and
                 cost.splitVectors == 0 and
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

            #[Swag.Shader.Compute(64)]
            func walk(push: Push)
            {
                let index = Shader.globalInvocationId().x
                let items = Shader.buffer!{Item}(0, 2, push.source)
                let first = firstOf(items, push.count, index)
                if first == push.count
                {
                    return
                }
                let value = depthOf(items[first].size, push.count) + choose(items[first].kind, push.scale)
                Shader.buffer!{f32}(0, 2, push.target)[index] = value
            }
        """)
    Swag.require(report.count(.LoopMerge) == 4)
    Swag.require(report.count(.Return) >= 1)
}

// The numbers of a device: masks, conversions and functions.
#test
{
    let report = shaders("""
            #[Swag.Shader.Compute]
            func numbers(push: Push)
            {
                let index  = Shader.globalInvocationId()
                let source = Shader.buffer!{F32x3}(0, 2, push.source)
                let a      = source[index.x]
                let b      = source[index.y]
                let near   = Swag.vecSelect(a < b, a, b)
                var sum    = Swag.min(near, a) + Swag.max(near, b) + Swag.sqrt(Swag.abs(a))
                if Swag.vecAny(a > b) and not Swag.vecAll(a == b) { sum *= 2.0 }
                sum += cast(F32x3, cast(U32x3, b)) + Swag.vecCross(a, b)
                sum.x = Swag.pow(sum.y, 2.5_f32) + Swag.atan2(sum.z, 2.0_f32)
                let bits = Swag.countOnes(index.x) + Swag.trailingZeros(index.y) + Swag.leadingZeros(index.z)
                sum.z += cast(f32, bits) + cast(f32, cast(s32, index.x) >> 3)
                Shader.buffer!{F32x3}(0, 2, push.target)[index.z * 2 + 1] = sum
            }
        """)
    Swag.require(report.count(.Any) == 1 and report.count(.All) == 1)
    Swag.require(report.shaders[0].statistics.wordAccesses != 0)
    let strides = numbersOf(ref report.shaders[0], .ArrayStride)
    for stride in strides
    {
        Swag.require(stride != 12)
    }
}

// An index into a table of constants, a local array and push constants.
#test
{
    let report = shaders("""
            const Weights: [4] f32 = [0.1, 0.2, 0.3, 0.4]

            #[Swag.Shader.Compute]
            func tables(push: Push)
            {
                let index = Shader.localInvocationIndex()
                var values: [8] f32
                for i in 8_u32 { values[i] = Weights[i & 3] * push.scale }
                let row = push.matrix[index & 3]
                Shader.buffer!{f32}(0, 2, push.target)[index] = values[index & 7] + row.w
            }
        """)
    Swag.require(report.shaders[0].statistics.wordAccesses == 0)
}

// Cheap tests are one truth value, a choice of numbers a selection and a choice of vectors one variable.
#test
{
    let report = shaders("""
            #[Swag.Shader.Compute]
            func choose(push: Push)
            {
                let index = Shader.globalInvocationId()
                let limit = index.x < 8 ? index.y : index.z
                var color: F32x4
                if index.x == 4 or index.x == 5
                {
                    color = index.y > 3 ? [push.scale, 1, 2, push.scale] : [0, push.scale, push.scale, 1]
                }

                Shader.buffer!{F32x4}(0, 2, push.target)[limit] = color
            }
        """)
    Swag.require(report.count(.LogicalOr) == 1 and report.count(.Select) == 1)
    Swag.require(report.count(.Variable) == 3)

    // Few vectors are made on the way.
    Swag.require(report.count(.CompositeConstruct) == 3 and report.shaders[0].statistics.splitVectors == 0)
}

// The turns of a short loop become values, and what does not change leaves the other ones.
#test
{
    let report = shaders("""
            #[Swag.Shader.Compute]
            func product(push: Push)
            {
                let index = Shader.globalInvocationId().x
                var rows: [4] F32x4
                for i in 4 { rows[i] = push.matrix[i] * push.scale }

                var sum: F32x4
                for i in push.count { sum += rows[1] * cast(f32, i) + push.matrix[0] * push.scale }
                Shader.buffer!{F32x4}(0, 2, push.target)[index] = sum + rows[0] + rows[3]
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
            #[Swag.Shader.Compute]
            func copy(push: Push)
            {
                let index  = Shader.globalInvocationId().x
                let source = Shader.%!{F32x4}(0, 2, push.source)
                let target = Shader.buffer!{F32x4}(0, 2, push.target)
                target[index] = source[index]
            }
        """
    let apart  = shaders(Format.toString(text, "readBuffer"))
    let shared = shaders(Format.toString(text, "buffer"))
    Swag.require(apart.count(.Variable) == 4 and shared.count(.Variable) == 3)

    // The offset of the array of each one, and what says that the first one is not written.
    Swag.require(apart.count(.MemberDecorate) == shared.count(.MemberDecorate) + 2)

    let wrong = lowerShaderText(Format.toString("%\n%", Header, """
            #[Swag.Shader.Compute]
            func write(push: Push)
            {
                let source = Shader.readBuffer!{F32x4}(0, 2, push.source)
                cast #unconst([*] F32x4, source)[0] = [1, 2, 3, 4]
            }
        """))
    Swag.require(wrong.shaders[0].failure == "a write to a buffer that 'Shader.readBuffer' gives", wrong.message)
}

// A buffer where each invocation sees what the others write says so, whether the shader writes it or not.
#test
{
    let text   = """
            #[Swag.Shader.Compute]
            func claim(push: Push)
            {
                let index  = Shader.globalInvocationId().x
                let source = Shader.%!{u32}(0, 2, push.source)
                let target = Shader.buffer!{F32x4}(0, 2, push.target)
                if Shader.atomicExchange(ref source[index], 1) == 0
                {
                    target[index] = [1, 2, 3, 4]
                }
            }
        """
    let alone  = shaders(Format.toString(text, "buffer"))
    let shared = shaders(Format.toString(text, "coherentBuffer"))
    Swag.require(shared.count(.MemberDecorate) == alone.count(.MemberDecorate) + 1)
}

// The number of a texture that a buffer holds is the same for every invocation only when none of them can change it meanwhile.
#test
{
    let text = """
            #[Swag.Shader.Compute]
            func read(push: Push)
            {
                let number = Shader.%!{u32}(0, 2, push.source)[0]
                let index  = Shader.globalInvocationId().x
                let target = Shader.buffer!{F32x4}(0, 2, push.target)
                target[index] = Shader.fetch(Shader.texture2D(0, 0, number), [0, 0])
            }
        """
    Swag.require(numbersOf(ref shaders(Format.toString(text, "readBuffer")).shaders[0], .NonUniform).isEmpty())
    for kind in ["buffer", "coherentBuffer"]
    {
        Swag.require(numbersOf(ref shaders(Format.toString(text, kind)).shaders[0], .NonUniform).count != 0, kind)
    }
}

// Textures and images: the format says what can be read without being named in the capabilities.
#test
{
    let report = shaders("""
            alias F32x2 = #simd [2] f32
            alias S32x2 = #simd [2] s32

            #[Swag.Shader.Compute(8, y: 8)]
            func images(push: Push)
            {
                let at      = cast(S32x2, Shader.globalInvocationId().xy)
                let texture = Shader.texture2D(0, 0, push.source)
                let linear  = Shader.sampler(0, 1, push.count)
                let uv      = (cast(F32x2, at) + 0.5) / cast(F32x2, Shader.extent(texture))
                var sum     = Shader.sampleLevel(texture, linear, uv, 0) + Shader.gather(texture, linear, uv, 2)
                sum += Shader.fetch(texture, at) + Shader.fetch(texture, at)
                let image = Shader.image2D(0, 3, push.target, .Rgba16F)
                Shader.store(image, at, sum + Shader.load(image, at))
                Shader.store(Shader.image2D(0, 3, push.target + Shader.localInvocationId().x, .Rg32F), at, sum)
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

// A storage image with array layers has a three-component coordinate but a two-dimensional image type.
#test
{
    let report = shaders("""
            #[Swag.Shader.Compute]
            func layers(push: Push)
            {
                let src = Shader.image2DArray(0, 3, push.source, .R32F)
                let dst = Shader.image2DArray(0, 3, push.target, .R32F)
                Shader.store(dst, Shader.extent(src) - 1, Shader.load(src, [0, 0, 0]))
            }
        """)
    Swag.require(report.count(.TypeImage) == 1 and report.count(.ImageQuerySize) == 1)
    Swag.require(report.count(.ImageRead) == 1 and report.count(.ImageWrite) == 1)
    let words = report.shaders[0].words.toSlice()
    var at = 5_u64
    while at < words.count
    {
        if words[at] & 0xFFFF == cast(u32, SpvOp.TypeImage)
        {
            // Dim 2D, no depth, arrayed, single sample, storage, R32f.
            Swag.require(words[at + 3] == 1 and words[at + 4] == 0 and words[at + 5] == 1)
            Swag.require(words[at + 6] == 0 and words[at + 7] == 2 and words[at + 8] == 3)
        }
        at += words[at] >> 16
    }
}

// A texture is read where the program does it, and not for a choice that does not need it.
#test
{
    let report = shaders("""
            #[Swag.Shader.Compute]
            func choose(push: Push)
            {
                let at      = cast(#simd [2] s32, Shader.globalInvocationId().xy)
                let texture = Shader.texture2D(0, 0, push.source)
                let value   = push.count == 0 ? push.scale : Shader.fetch(texture, at).x
                Shader.buffer!{f32}(0, 2, push.target)[at.x] = value
            }
        """)
    Swag.require(report.count(.SelectionMerge) == 1 and report.count(.ImageFetch) == 1)
}

// A few computations run without a branch, on vectors too, and many of them keep it.
#test
{
    for turns in [1_u32, 8]
    {
        var text = String.from("#[Swag.Shader.Compute] func add(push: Push)\n{\n")
        text += "let items = Shader.buffer!{F32x4}(0, 2, push.source)\nlet more = items[1]\nvar sum = items[0]\nif sum.w < push.scale\n{\n"
        for _ in turns
        {
            text += "sum = sum * sum + more\n"
        }

        text += "}\nShader.buffer!{F32x4}(0, 2, push.target)[0] = sum\n}\n"
        let report = shaders(text)
        Swag.require(report.count(.SelectionMerge) == (turns == 1 ? 0 : 1) and report.count(.Select) == (turns == 1 ? 1 : 0))
    }
}

// The reads of textures that do not wait for one another follow one another, whatever is computed between them.
#test
{
    let report = shaders("""
            #[Swag.Shader.Compute]
            func blur(push: Push)
            {
                let at      = cast(#simd [2] s32, Shader.globalInvocationId().xy)
                let texture = Shader.texture2D(0, 0, push.source)
                var sum     = Shader.fetch(texture, at) * push.scale
                sum += Shader.fetch(texture, [at.x + 1, at.y]) * 0.5
                sum += Shader.fetch(texture, [at.x, at.y + 1]) * 0.25
                let last = Shader.fetch(texture, [cast(s32, sum.x), at.y])
                Shader.buffer!{F32x4}(0, 2, push.target)[at.x] = sum + last
            }
        """)

    // The last read needs the first two sums. The driver chooses which products to fuse, since nothing else is added.
    let sums    = report.placesOf(.FAdd)
    let fetches = report.placesOf(.ImageFetch)
    Swag.require(fetches.count == 4 and sums.count == 3)
    Swag.require(fetches[2] < sums[0] and sums[1] < fetches[3])
}

// A group holds a few of them: a device lacks registers for the results of many.
#test
{
    let report = shaders("""
            #[Swag.Shader.Compute]
            func total(push: Push)
            {
                let at      = cast(#simd [2] s32, Shader.globalInvocationId().xy)
                let texture = Shader.texture2D(0, 0, push.source)
                var sum: F32x4
                for i in 8_u32
                {
                    sum += Shader.fetch(texture, [at.x + cast(s32, i), at.y])
                }

                Shader.buffer!{F32x4}(0, 2, push.target)[at.x] = sum
            }
        """)

    let sums    = report.placesOf(.FAdd)
    let fetches = report.placesOf(.ImageFetch)
    Swag.require(fetches.count == 8 and sums.count >= 7)
    Swag.require(fetches[3] < sums[0] and sums[2] < fetches[4])
}

// The driver repeats the turns of a large loop when it has the registers.
#test
{
    for steps in [4_u32, 64]
    {
        var text = String.from("#[Swag.Shader.Compute] func repeat(push: Push)\n{\n")
        text += "let out = Shader.buffer!{F32x4}(0, 2, push.target)\nvar value = push.scale\nfor i in 4_u32\n{\n"
        for step in steps
        {
            text += Format.toString("value = value * out[i * 64 + %].x + out[i * 64 + %].y\n", step, step)
        }

        text += "}\nout[0].x = value\n}\n"
        Swag.require(shaders(text).count(.LoopMerge) == (steps == 64 ? 1 : 0))
    }
}

// Each kind of texture is read by its coordinates, and what does not depend on a lane goes with its number.
#test
{
    let report = shaders("""
            #[Swag.Shader.Compute]
            func shapes(push: Push)
            {
                let out                    = Shader.buffer!{F32x4}(0, 2, push.target)
                let linear                 = Shader.sampler(0, 1, push.count)
                let at: #simd [3] f32      = [push.scale, 0.5, 2]
                let texel: #simd [2] s32   = [3, 4]
                let samples                = Shader.texture2DMultisampled(0, 0, push.source)
                out[0]   = Shader.sampleLevel(Shader.texture3D(0, 0, push.source), linear, at, 1)
                out[1]   = Shader.sampleLevel(Shader.textureCube(0, 0, push.source), linear, at, 1)
                out[2]   = Shader.sampleLevel(Shader.texture2DArray(0, 0, push.source), linear, at, 1)
                out[3]   = Shader.sampleGradient(Shader.texture2D(0, 0, push.source), linear, at.xy, at.yz, at.zy)
                out[4].x = Shader.sampleCompare(Shader.texture2D(0, 0, push.source), linear, at.xy, at.z)
                out[5]   = Shader.fetch(samples, texel, cast(s32, Shader.sampleCount(samples)) - 1)
                out[6].x = cast(f32, Shader.fetch(Shader.texture2DInteger(0, 0, push.source), texel).y)
                let volume = Shader.image3D(0, 3, push.source, .Rgba16F)
                Shader.store(volume, Shader.extent(volume) - 1, out[7])
            }
        """)
    Swag.require(report.count(.ImageSampleExplicitLod) == 4 and report.count(.ImageSampleDrefExplicitLod) == 1)
    Swag.require(report.count(.ImageFetch) == 2 and report.count(.ImageQuerySamples) == 1)
    Swag.require(report.count(.ImageQuerySize) == 1 and report.count(.ImageWrite) == 1)

    // The plane, the volume, the cube, the array, the samples, the integers, and the image.
    Swag.require(report.count(.TypeImage) == 7)
}

// A number of 64 bits changes in one operation, and packed numbers take one each.
#test
{
    let report = shaders("""
            struct Nearest { word: u32, pad: u32, nearest: u64 }

            #[Swag.Shader.Compute]
            func pack(push: Push)
            {
                let items = Shader.buffer!{Nearest}(0, 2, push.target)
                let index = Shader.globalInvocationId().x
                Shader.atomicMin(ref items[0].nearest, cast(u64, push.count) << 32 | index)
                items[index].word = Shader.packHalf2x16(Shader.unpackSnorm2x16(push.count)) ^ Shader.reverseBits(index)
            }
        """)
    Swag.require(report.count(.AtomicUMin) == 1 and
                 report.count(.ExtInst) == 2 and
                 report.count(.BitReverse) == 1)
}

// A vector that a loop fills again at each turn goes out of the loop when its lanes do, and one that keeps a lane of the
// turn before stays there.
#test
{
    for isWhole in [true, false]
    {
        let text   = Format.toString("""
                #[Swag.Shader.Compute]
                func fill(push: Push)
                {
                    let out         = Shader.buffer!{F32x4}(0, 2, push.target)
                    let edge        = Swag.sqrt(push.scale)
                    var line: F32x4 = [1, 2, 3, 4]
                    for i in push.count
                    {
                        line.x = edge
                        line.y = %
                        line.z = edge * 2
                        line.w = edge * 3
                        out[i] = line
                    }
                }
            """, isWhole ? "edge * 4" : "line.y + 1")
        let report = shaders(text.toString())
        let loops  = report.placesOf(.LoopMerge)
        let builds = report.placesOf(.CompositeConstruct)
        Swag.require(loops.count == 1 and builds.count == (isWhole ? 1_u64 : 2))
        Swag.require((builds[builds.count - 1] < loops[0]) == isWhole)
    }
}

// The numbers that several invocations change, in a buffer and in the memory of the workgroup.
#test
{
    let report = shaders("""
            struct Count { total: u32, lowest: s32, parts: [4] u32 }
            groupshared var Shared: [8] u32
            groupshared var Seen: u32

            #[Swag.Shader.Compute(32)]
            func count(push: Push)
            {
                let counts = Shader.buffer!{Count}(0, 2, push.target)
                let index  = Shader.localInvocationIndex()
                Shader.atomicAdd(ref counts[0].total, 1)
                Shader.atomicAdd(ref counts[0].total, 1)
                Shader.atomicMin(ref counts[0].lowest, -cast(s32, index))
                Shader.atomicMax(ref counts[index].parts[index & 3], 7)
                Shared[index & 7] = index
                Shader.atomicOr(ref Seen, 1_u32 << (index & 31))
                Shader.memoryBarrier(.Buffer | .Workgroup)
                Shader.workgroupBarrier()
                let old = Shader.atomicCompareExchange(ref counts[1].total, 3, Seen)
                counts[2].total = old + Shared[(index + 1) & 7] + Shader.atomicExchange(ref counts[3].total, 4)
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
            #[Swag.Shader.Compute]
            func shift(push: Push)
            {
                let index  = Shader.globalInvocationId().x
                let target = Shader.buffer!{u32}(0, 2, push.target)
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
            #[Swag.Shader.Compute]
            func decide(push: Push)
            {
                let index  = Shader.globalInvocationId().x
                let source = Shader.buffer!{u32}(0, 2, push.source)
                let target = Shader.buffer!{u32}(0, 2, push.target)
                var result = 0_u32
                if source[index] < 4 and source[index + 1] > 5 { result = source[7] }
                else { result = source[8] * 3 }
                if (source[index + 2] == 0 or source[index + 3] == 3) and source[index + 4] == 5 { result += source[9] }
                while result < push.count and target[result] != 0 { result += 1 }
                target[index] = result
            }
        """)
    let cost   = report.shaders[0].statistics
    Swag.require(cost.exitFlags == 0)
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

            #[Swag.Shader.Compute]
            func round(push: Push)
            {
                let index  = Shader.globalInvocationId().x
                let target = Shader.buffer!{F32x4}(0, 2, push.target)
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
            struct State { planes: [4] F32x4, count: u32, isOpen: bool, low: [3] f32 }

            #[Swag.Shader.Compute]
            func split(push: Push)
            {
                let index  = Shader.globalInvocationId().x
                let target = Shader.buffer!{F32x4}(0, 2, push.target)
                var state: State
                for i in 4_u32 { state.planes[i] = target[i] }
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

// What an early return skips goes to the other side of its choice.
#test
{
    let report = shaders("""
            #[Swag.Shader.Compute]
            func leave(push: Push)
            {
                let index  = Shader.globalInvocationId().x
                let target = Shader.buffer!{u32}(0, 2, push.target)
                if target[index] == 0
                {
                    return
                }
                if push.count > 2
                {
                    target[index] = 3
                    if target[index + 1] == 4
                    {
                        return
                    }
                    target[index + 1] = 5
                }

                target[index + 2] = 6
            }
        """)
    Swag.require(report.shaders[0].statistics.exitFlags == 0 and report.count(.LoopMerge) == 0)
}

// A copied function that returns from its loop, and before it, adds no loop. One flag tells how the loop was left, and
// the other one whether the choice around it did.
#test
{
    let report = shaders("""
            func search(items: [*] const u32, count, wanted: u32)->u32
            {
                if count == 0 { return 7 }
                var sum = 0_u32
                for i in count
                {
                    if items[i] == wanted { return sum }
                    if items[i] == 1 { continue }
                    sum += items[i] * i
                }

                return sum ^ wanted
            }

            #[Swag.Shader.Compute]
            func find(push: Push)
            {
                let index  = Shader.globalInvocationId().x
                let source = Shader.buffer!{u32}(0, 2, push.source)
                let target = Shader.buffer!{u32}(0, 2, push.target)
                target[index] = search(source, push.count, index)
            }
        """)
    Swag.require(report.count(.LoopMerge) == 1 and report.shaders[0].statistics.exitFlags <= 2)
}

// The exits of two copied functions and of a loop can cross the same choice, each with its own flag.
#test
{
    let report = shaders("""
            func inner(a, b: u32)->u32
            {
                var x = a
                for i in b & 3
                {
                    if x & 7 == i { return x + 1 }
                    if x & 1 == 0
                    {
                        if x & 4 == 0 { return x }
                        x += 3
                    }
                    else if x & 2 == 0 { break }

                    x = x * 5 + i
                }

                return x ^ b
            }

            func outer(a, b: u32)->u32
            {
                var y = b
                if a & 1 == 0
                {
                    y = inner(a, y)
                    if y & 3 == 1 { return y }
                    y += inner(y, a)
                }
                else if a & 6 == 2 { y += 9 }

                y *= 3
                if y & 5 == 0 { return y ^ a }
                return y + inner(y, b)
            }

            #[Swag.Shader.Compute]
            func cross(push: Push)
            {
                let index  = Shader.globalInvocationId().x
                let target = Shader.buffer!{u32}(0, 2, push.target)
                target[index] = outer(index, push.count)
            }
        """)
    Swag.require(report.shaders[0].failure.count == 0 and report.shaders[0].statistics.exitFlags != 0)
}

// A loop with few turns is written once for each, with the calls and the choices that it has.
#test
{
    let report = shaders("""
            #[Swag.Shader.Compute]
            func turns(push: Push)
            {
                let index  = Shader.globalInvocationId().x
                let source = Shader.buffer!{F32x4}(0, 2, push.source)
                let target = Shader.buffer!{f32}(0, 2, push.target)
                var isIn   = true
                for i in 6_u32
                {
                    let plane = source[index + i]
                    if Swag.vecDot(plane, source[index]) < -Swag.abs(plane.w) { isIn = false }
                }

                target[index] = isIn ? 1 : 0
            }
        """)
    Swag.require(report.count(.LoopMerge) == 0)
}

// Each field that goes from a stage to the next one is a variable of its own, with what the device must know of it.
#test
{
    let report = shaders("""
            struct Vertex { position: F32x3, #[Swag.Shader.Smooth(5)] weights: [2] f32, kind: u32 }
            struct Varyings
            {
                #[Swag.Shader.StrictPosition]
                position: F32x4
                ray:      F32x3
                #[Swag.Shader.Linear]
                shade:    f32
                #[Swag.Shader.Sample]
                edge:     f32
                kind:     u32
            }

            #[Swag.Shader.Vertex]
            func place(#[Swag.Shader.StageInput] input: Vertex, push: Push)->Varyings
            {
                let shift = cast(f32, Shader.vertexIndex() + Shader.instanceIndex())
                return {
                    position: [input.position + push.matrix[0].xyz, 1],
                    ray: input.position * shift,
                    shade: input.weights[push.count & 1],
                    edge: input.weights[1],
                    kind: input.kind}
            }

            #[Swag.Shader.Fragment]
            func paint(input: Varyings, push: Push)->F32x4
            {
                let light = input.kind == Shader.primitiveIndex() and Shader.isFrontFacing() ? input.shade : input.edge
                return [input.ray * light, Shader.fragmentPosition().z * push.scale]
            }

            struct Painted { color: F32x4, #[Swag.Shader.Depth] depth: f32 }

            #[Swag.Shader.Fragment, Swag.Shader.EarlyDepthTest]
            func paintDepth(input: Varyings)->Painted => {color: [input.ray, 1], depth: input.shade}
        """)
    Swag.require(report.shaders.count == 3)
    for ref shader in report.shaders
    {
        Swag.require(shader.statistics.wordAccesses == 0 and shader.statistics.splitVectors == 0)
    }

    // The three fields of the vertex and its two numbers, then what the next stage gets. The gap at the end of the
    // structure is not written.
    let vertex = ref report.shaders[0]
    Swag.require(report.countDecorated(.Invariant) == 1 and
                 report.countDecorated(.NoPerspective) == 0 and
                 report.countDecorated(.Flat) == 0 and
                 report.count(.Store) == 5)
    Swag.require(Slice.equals(numbersOf(vertex, .Location).toSlice(), [0_u32, 0, 1, 2, 3, 5, 7]))

    let fragment = ShaderReport{shaders: [report.shaders[1]]}
    Swag.require(fragment.countDecorated(.NoPerspective) == 1 and
                 fragment.countDecorated(.Sample) == 1 and
                 fragment.countDecorated(.Flat) == 2 and
                 fragment.countDecorated(.Invariant) == 0 and
                 fragment.count(.ExecutionMode) == 1)

    let depth = ShaderReport{shaders: [report.shaders[2]]}
    Swag.require(depth.count(.ExecutionMode) == 3 and depth.count(.Store) == 2)
}

// A vertex that draws a square gives its side to the device, without a location.
#test
{
    let report = shaders("""
            struct Square
            {
                #[Swag.Shader.Position]
                position: F32x4
                #[Swag.Shader.PointSize]
                side:     f32
                kind:     u32
            }

            #[Swag.Shader.Vertex]
            func square()->Square => {[0, 0, 0, 1], 8, Shader.vertexIndex()}
        """)
    Swag.require(report.shaders.count == 1 and report.count(.Store) == 3)
    Swag.require(Slice.equals(numbersOf(ref report.shaders[0], .Location).toSlice(), [0_u32]))
    Swag.require(numbersOf(ref report.shaders[0], .BuiltIn).contains(1))     // `PointSize` in SPIR-V
}

// A sum of floats adds what is not a product first, so that each product goes with a sum. A strict one keeps its order.
#test
{
    const Text =
        """
            #[%Swag.Shader.Compute]
            func gather(push: Push)
            {
                let i      = Shader.globalInvocationId().x
                let source = Shader.buffer!{Item}(0, 2, push.source)
                let a      = source[i]
                let b      = source[i + 1]
                let sum    = a.position * b.size + b.color * a.size - a.color
                let shift  = b.size - (a.size * b.position.x + a.position.x * b.color.y)
                Shader.buffer!{F32x4}(0, 2, push.target)[i] = [sum, shift]
            }
        """
    let free = shaders(Format.toString(Text, "").toString())
    Swag.require(free.count(.ExtInst) == 1 and free.count(.FAdd) == 0 and free.count(.FSub) == 3)

    let strict = shaders(Format.toString(Text, "Swag.StrictFloat, ").toString())
    Swag.require(strict.count(.ExtInst) == 0 and strict.count(.FAdd) == 2 and strict.count(.FSub) == 2)
}

// Every fragment of a square comes to what they compute together, and to nothing else once some of them are gone.
#test
{
    let report = shaders("""
            struct Varyings { uv: #simd [2] f32, low: f32 }

            #[Swag.Shader.Fragment]
            func paint(#[Swag.Shader.StageInput] input: Varyings, push: Push)->F32x4
            {
                let change = Shader.dFdx(input.uv) + Shader.dFdy(input.uv)
                let size   = Shader.fwidth(input.low)
                let color  = Shader.sample(Shader.texture2D(0, 0, push.source), Shader.sampler(0, 1, push.count), input.uv)
                if input.low < 0
                {
                    Shader.discardFragment()
                }

                if color.w > 0.5
                {
                    return color * size
                }

                if color.x == 0
                {
                    Shader.demoteFragment()
                }

                return [change.x, change.y, 0, 1]
            }
        """)
    for op in [SpvOp.DPdx, .DPdy, .Fwidth, .ImageSampleImplicitLod, .TerminateInvocation, .DemoteToHelper]
    {
        Swag.require(report.count(op) == 1)
    }

    let test = report.placesOf(.BranchConditional)[0]
    for op in [SpvOp.DPdx, .DPdy, .Fwidth, .ImageSampleImplicitLod]
    {
        Swag.require(report.placesOf(op)[0] < test)
    }
}

// What a parameter chooses for a pipeline is made of specialization constants, one for each 32 bits, and no memory.
#test
{
    let report = shaders("""
            struct Key { flags: u32, scale: f32, mode: u8, isFast: bool, table: [4] f32, tint: F32x3 }

            #[Swag.Shader.Compute(64)]
            func choose(push: Push, #[Swag.Shader.Specialize] key: Key)
            {
                let i      = Shader.globalInvocationId().x
                let source = Shader.readBuffer!{f32}(0, 2, push.source)
                var value  = source[i] * key.scale
                if key.flags & 1 != 0
                {
                    value += key.tint.y
                }

                if key.isFast and key.mode == 3
                {
                    value *= 2
                }

                Shader.buffer!{f32}(0, 2, push.target)[i] = value
            }
        """)
    let shader = ref report.shaders[0]
    Swag.require(shader.constantSize == #sizeof(#type [4] #simd [4] f32) + 4 * #sizeof(u32))
    Swag.require(shader.specializationSize >= 8 * #sizeof(u32))

    // Only what the shader reads is there.
    let places = numbersOf(shader, .SpecId)
    Swag.require(places.count == 4 and report.count(.SpecConstant) == 4)
    Swag.require(places[0] == 0 and places[1] == 1 and places[2] == 2)
    Swag.require(report.count(.SpecConstantComposite) == 0)
}

// An element of a specialization can be found while the shader runs.
#test
{
    let report = shaders("""
            struct Key { table: [6] u32 }

            #[Swag.Shader.Compute(64)]
            func choose(push: Push, #[Swag.Shader.Specialize] key: Key)
            {
                let i = Shader.globalInvocationId().x
                Shader.buffer!{u32}(0, 2, push.target)[i] = key.table[i % 6]
            }
        """)
    Swag.require(report.count(.SpecConstant) == 6)
    Swag.require(report.count(.SpecConstantComposite) == 1)
}

// A level that a shader adds goes with the reading, unless it adds nothing.
#test
{
    let report  = shaders("""
            struct Varyings { uv: #simd [2] f32 }

            #[Swag.Shader.Fragment]
            func paint(#[Swag.Shader.StageInput] input: Varyings, push: Push)->F32x4
            {
                let texture = Shader.texture2D(0, 0, push.source)
                let sampler = Shader.sampler(0, 1, push.count)
                return Shader.sample(texture, sampler, input.uv) + Shader.sample(texture, sampler, input.uv, push.scale)
            }
        """)
    let lengths = report.lengthsOf(.ImageSampleImplicitLod)
    Swag.require(lengths.count == 2)
    Swag.require(lengths[0] == 5 and lengths[1] == 7)
}

// A shader follows a ray with the operations of the device, in a variable that nothing else touches.
#test
{
    let report = shaders("""
            struct RayPush { scene: u64, target, mask: u32, origin: F32x3, reach: f32, direction: F32x3 }

            #[Swag.Shader.Compute(8, y: 8)]
            func trace(push: RayPush)
            {
                let target = Shader.buffer!{F32x4}(0, 2, push.target)
                var query: Shader.RayQuery
                Shader.startRay(ref query, push.scene, .FirstHit | .SkipBack, push.mask, push.origin, 0, push.direction, push.reach)
                while Shader.nextCandidate(ref query)
                {
                    if Shader.hitKind(ref query, .Candidate) == .Box
                    {
                        Shader.acceptBox(ref query, 2)
                    }
                    else if Shader.hitCustomIndex(ref query, .Candidate) + Shader.hitInstance(ref query, .Candidate) > 4
                    {
                        Shader.stopRay(ref query)
                        break
                    }
                    else if Shader.isHitFrontFacing(ref query, .Candidate) and Shader.hitDistance(ref query, .Candidate) > 1
                    {
                        Shader.acceptCandidate(ref query)
                    }
                }

                if Shader.hitKind(ref query, .Committed) == .Triangle
                {
                    let weights = Shader.hitWeights(ref query, .Committed)
                    let place   = Shader.hitObjectOrigin(ref query, .Committed) + Shader.hitObjectDirection(ref query, .Committed)
                    let index   = Shader.hitPrimitive(ref query, .Committed) + Shader.hitGeometry(ref query, .Committed)
                    target[index] = [weights.x, weights.y, place.x, cast(f32, Shader.hitTableOffset(ref query, .Committed))]
                }
            }
        """)
    Swag.require(report.shaders[0].statistics.wordAccesses == 0)
    for op in [
        SpvOp.RayInitialize,
        .RayProceed,
        .RayTerminate,
        .RayGenerateIntersection,
        .RayConfirmIntersection,
        .RayHitDistance,
        .RayHitWeights]
    {
        Swag.require(report.count(op) == 1)
    }

    Swag.require(report.count(.RayHitType) == 2)
}

// The lanes of a vector that serve long after another one are read again there, unless little is read in between.
#test
{
    var loads: [2] u32
    for reads, i in [2, 6]
    {
        let text = Format.toString("""
                #[Swag.Shader.Compute(64)]
                func place(push: Push)
                {
                    let i      = Shader.globalInvocationId().x
                    let rows   = Shader.readBuffer!{F32x4}(0, 2, push.source)
                    let values = Shader.readBuffer!{f32}(0, 2, push.count)
                    let row    = rows[i]
                    var at     = cast(u32, row.w)
                    if push.scale > 0
                    {
                        for _ in % { at = cast(u32, values[at]) }
                    }

                    if at != 0
                    {
                        let point: F32x3 = [cast(f32, at), values[at], 1]
                        Shader.buffer!{f32}(0, 2, push.target)[i] = Swag.vecDot(row.xyz, point)
                    }
                }
            """, reads)
        loads[i] = shaders(text.toString()).count(.Load)
    }

    Swag.require(loads[1] == loads[0] + 4 + 1)
}

// A task tells how many meshes to run and what they get, and a mesh gives its vertices, its triangles and what they have.
#test
{
    let report = shaders("""
            struct Payload { rows: [8] F32x4 }
            struct Vertex { #[Swag.Shader.Position] place: F32x4, color: F32x3, layer: u32 }
            struct Primitive { #[Swag.Shader.PrimitiveIndex] number: u32, tint: F32x4 }
            struct Fragment
            {
                #[Swag.Shader.Position] place: F32x4
                color: F32x3
                layer: u32
                #[Swag.Shader.PerPrimitive] tint: F32x4
            }

            #[Swag.Shader.Task(8)]
            func launch(push: Push, payload: *Payload)
            {
                let lane = Shader.localInvocationIndex()
                payload.rows[lane] = Shader.readBuffer!{F32x4}(0, 2, push.source)[lane]
                Shader.emitMeshTasks([push.count, 1, 1])
            }

            #[Swag.Shader.Mesh(4)]
            func build(push: Push, payload: *const Payload, vertices: *[12] Vertex, triangles: *[4] U32x3, primitives: *[4] Primitive)
            {
                let lane = Shader.localInvocationIndex()
                let row  = payload.rows[Shader.workgroupId().x]
                Shader.setMeshOutputs(12, 4)
                for corner in 3_u32
                {
                    let vertex = ref (deref vertices)[lane * 3 + corner]
                    vertex.place = row * cast(f32, corner)
                    vertex.color = row.xyz
                    vertex.layer = push.count
                }

                (deref triangles)[lane] = [lane * 3, lane * 3 + 1, lane * 3 + 2]
                let primitive = ref (deref primitives)[lane]
                primitive.number = lane
                primitive.tint   = row
            }

            #[Swag.Shader.Fragment]
            func paint(#[Swag.Shader.StageInput] input: Fragment)->F32x4
            {
                let color: F32x4 = [input.color, cast(f32, input.layer + Shader.primitiveIndex())]
                return color * input.tint
            }
        """)
    Swag.require(report.shaders.count == 3)
    Swag.require(report.count(.EmitMeshTasks) == 1 and
                 report.count(.Return) == 0 and
                 report.count(.Unreachable) == 0)
    let mesh = ShaderReport{shaders: [report.shaders[1]]}
    Swag.require(mesh.count(.SetMeshOutputs) == 1)
    for ref shader in report.shaders
    {
        Swag.require(shader.statistics.wordAccesses == 0)
    }

    // Both stages know each value by the same number: those of a triangle follow those of a vertex.
    Swag.require(Slice.equals(numbersOf(ref report.shaders[1], .Location).toSlice(), [0_u32, 1, 2]))
    Swag.require(Slice.equals(numbersOf(ref report.shaders[2], .Location).toSlice(), [0_u32, 0, 1, 2]))
}

// The programs that the design measures compile, with every address followed.
#test
{
    let lights     = #include("../../../../../../docs/design/shaders/measures/lights.swg")
    let cull       = #include("../../../../../../docs/design/shaders/measures/cull.swg")
    let taa        = #include("../../../../../../docs/design/shaders/measures/taa.swg")
    let clustercut = #include("../../../../../../docs/design/shaders/measures/clustercut.swg")
    let forward    = #include("../../../../../../docs/design/shaders/measures/forward.swg")
    let grid       = #include("../../../../../../docs/design/shaders/measures/grid.swg")
    let tonemap    = #include("../../../../../../docs/design/shaders/measures/tonemap.swg")
    let material   = #include("../../../../../../docs/design/shaders/measures/material.swg")
    let textures   = #include("../../../../../../docs/design/shaders/measures/textures.swg")
    let rays       = #include("../../../../../../docs/design/shaders/measures/rays.swg")
    let meshlets   = #include("../../../../../../docs/design/shaders/measures/meshlets.swg")
    for text in [
        cast(string, lights),
        cast(string, cull),
        cast(string, taa),
        cast(string, clustercut),
        cast(string, forward),
        cast(string, grid),
        cast(string, tonemap),
        cast(string, material),
        cast(string, textures),
        cast(string, rays),
        cast(string, meshlets)]
    {
        let report = compileShaders(text)
        for ref shader in report.shaders
        {
            Swag.require(shader.statistics.wordAccesses == 0)
        }
    }
}

// A `tls` variable is one of each invocation, which is only in memory when an index known at run time reaches it.
#test
{
    let report = shaders("""
            struct State { seed: u32 = 7, total: f32 }
            tls var G_State: State
            tls var G_Table: [4] u32 = [3, 5, 7, 9]

            func next()->u32
            {
                G_State.seed  ^= G_State.seed << 3
                G_State.total += 1
                return G_State.seed
            }

            #[Swag.Shader.Compute]
            func values(push: Push)
            {
                G_State.seed ^= Shader.globalInvocationId().x
                let sum = next() ^ next()
                Shader.buffer!{u32}(0, 2, push.target)[sum & 1] = cast(u32, G_State.total) + G_Table[2]
            }

            #[Swag.Shader.Compute]
            func table(push: Push)
            {
                let index = Shader.globalInvocationId().x
                G_Table[index & 3] += next()
                Shader.buffer!{u32}(0, 2, push.target)[index] = G_Table[push.count & 3]
            }
        """)
    let values = ShaderReport{shaders: [report.shaders[0]]}
    let table  = ShaderReport{shaders: [report.shaders[1]]}

    // The variables of the module are the invocation, the push constants and the buffer.
    Swag.require(values.count(.Variable) == 3 and values.count(.FAdd) == 0)
    Swag.require(table.count(.Variable) == 4)
}

// What a device cannot do is told, with its name.
#test
{
    for it in [
        ("#[Swag.Shader.Compute] func f()->u32 { return 1 }", "a shader cannot have a compute entry point that returns a value"),
        ("#[Swag.Shader.Compute] func f(x: u32) { discard x }", "a shader cannot have a parameter that is not a structure in its entry point"),
        ("struct P { x: u32 }\n#[Swag.Shader.Compute] func f(a, b: P) { discard a\n    discard b }", "a shader cannot have two parameters for its push constants"),
        ("struct P { x: u32 }\n#[Swag.Shader.Compute] func f(#[Swag.Shader.Specialize] a: P, #[Swag.Shader.Specialize] b: P) { discard a\n    discard b }", "a shader cannot have two parameters for its specialization"),
        ("struct P { x: *u32 }\n#[Swag.Shader.Compute] func f(#[Swag.Shader.Specialize] a: P) { discard a }", "a shader cannot have a specialization with something else than numbers, vectors, arrays and structures"),
        ("struct P { x: u32 }\n#[Swag.Shader.Compute] func f(#[Swag.Shader.StageInput] a: P) { discard a }", "a shader cannot have what a previous stage gives, since nothing comes before a compute entry point"),
        ("struct P { x: u32 }\n#[Swag.Shader.Vertex] func f()->P => {1}", "a shader cannot have a vertex entry point that gives no position"),
        ("#[Swag.Shader.Vertex] func f() {}", "a shader cannot have a vertex entry point that gives no position"),
        ("struct P { #[Swag.Shader.Position] x: u32 }\n#[Swag.Shader.Vertex] func f()->P => {1}", "a shader cannot have a position that is not a vector of four floats"),
        ("struct P { #[Swag.Shader.Position] x: #simd [4] f32, #[Swag.Shader.PointSize] side: u32 }\n#[Swag.Shader.Vertex] func f()->P => {[0, 0, 0, 1], 8}", "a shader cannot have a point size that is not a float that a vertex entry point gives"),
        ("#[Swag.Shader.Task] func f()->u32 { return 1 }", "a shader cannot have a task or a mesh entry point that returns a value"),
        ("#[Swag.Shader.Task] func f(x: *const u32) { discard x }", "a shader cannot have a pointer to a constant in a task entry point"),
        ("#[Swag.Shader.Mesh] func f(x: *u32) { discard x }", "a shader cannot have a pointer to something else than an array in what a mesh entry point gives"),
        ("#[Swag.Shader.Mesh] func f(x: *[4] #simd [3] u32) { discard x }", "a shader cannot have a mesh entry point without a parameter for its vertices and one for its triangles"),
        ("#[Swag.Shader.Mesh] func f(x: *[4] #simd [2] u32) { discard x }", "a shader cannot have triangles that are not vectors of three integers"),
        ("#[Swag.Shader.Mesh] func f(x, y: *[4] #simd [3] u32) { discard x\n    discard y }", "a shader cannot have two parameters for the same thing that a stage gives to the next one"),
        ("struct V { #[Swag.Shader.Position] p: #simd [4] f32 }\nstruct P { x: f32 }\n#[Swag.Shader.Mesh] func f(v: *[4] V, t: *[2] #simd [3] u32, p: *[4] P) { discard v\n    discard t\n    discard p }", "a shader cannot have two arrays of different lengths for the triangles of a mesh"),
        ("struct P { x: f64 }\n#[Swag.Shader.Fragment] func f(#[Swag.Shader.StageInput] a: P) { discard a }", "a shader cannot have a field that goes from a stage to another one and is not a number of 32 bits, a vector or an array of them")]
    {
        let report = lowerShaderText(it.item0)
        Swag.require(report.message == it.item1, report.message.toString())
    }

    for it in [
        ("Shader.store(Shader.image2D(0, 3, 0, push.count == 0 ? Swag.Shader.ImageFormat.R32F : .Rgba8), [1, 2], [1, 2, 3, 4])", "a shader cannot have an image whose format is not a constant"),
        ("Shader.store(Shader.image2DArray(0, 3, 0, push.count == 0 ? Swag.Shader.ImageFormat.R32F : .Rgba8), [1, 2, 0], [1, 2, 3, 4])", "a shader cannot have an image whose format is not a constant"),
        ("Shader.buffer!{F32x4}(0, 2, 0)[0] = Shader.gather(Shader.texture2D(0, 0, 0), Shader.sampler(0, 1, 0), [0, 0], push.count)", "a channel that is not a constant"),
        ("Shader.memoryBarrier(cast(Swag.Shader.MemoryKind, push.count))", "a barrier whose memories are not a constant"),
        ("var x = 1_u32\nShader.atomicAdd(ref x, push.count)", "an atomic on something else than a buffer or a 'groupshared' variable"),
        ("var ray: Shader.RayQuery\nShader.startRay(ref ray, 0, .None, 1, [0, 0, 0], 0, [0, 0, 1], push.scale)\nShader.buffer!{f32}(0, 2, 0)[0] = Shader.hitDistance(ref ray, push.count == 0 ? Swag.Shader.RayHit.Candidate : .Committed)", "a hit that is not a constant"),
        ("var rays: [2] Shader.RayQuery\nShader.startRay(ref rays[push.count], 0, .None, 1, [0, 0, 0], 0, [0, 0, 1], push.scale)", "a ray that is not in a variable of its own"),
        ("discard push\nShader.discardFragment()", "a function of 'Swag.Shader' that its stage does not have"),
        ("Shader.buffer!{f32}(0, 2, 0)[0] = Shader.dFdx(push.scale)", "a function of 'Swag.Shader' that its stage does not have"),
        ("Local = \"a\"", "a shader cannot have a 'tls' variable with something else than numbers, vectors, arrays and structures")]
    {
        let text   = Format.toString("%\ntls var Local: string = \"b\"\n#[Swag.Shader.Compute] func f(push: Push) { % }", Header, it.item0)
        let report = lowerShaderText(text.toString())
        let told   = report.shaders.isEmpty() ? report.message.toString() : report.shaders[0].failure.toString()
        Swag.require(told == it.item1, told)
    }

    let endless = lowerShaderText("#[Swag.Shader.Task] func f() {}")
    Swag.require(endless.shaders[0].failure == "a task that can end without 'Swag.Shader.emitMeshTasks'")

    let report = lowerShaderText("""
            struct Push { depth, target: u32 }
            func climb(depth: u32)->u32 => depth == 0 ? 1_u32 : climb(depth - 1) * depth + climb(depth / 2)
            #[Swag.Shader.Compute]
            func f(push: Push) { Swag.Shader.buffer!{u32}(0, 2, push.target)[0] = climb(push.depth) }
        """)
    Swag.require(report.shaders[0].failure == "a call to a function that is not known when it is compiled, or that calls itself")
}

// A loop that a turn can leave is not copied when its turns make much code, since most of them may never run.
#test
{
    let report = shaders("""
            #[Swag.Shader.Compute]
            func find(push: Push)
            {
                let key    = Shader.globalInvocationId().x
                let source = Shader.coherentBuffer!{u32}(0, 2, push.source)
                var place  = 0_u32
                for i in 16_u32
                {
                    let at    = (key * #wrap 7919 + #wrap i) & 1023
                    let state = Shader.atomicAdd(ref source[at], 0)
                    let mixed = (state ^ (state >> 7) ^ (state >> 13)) * #wrap 73856093
                    let other = (mixed ^ (mixed >> 5) ^ (mixed >> 11)) * #wrap 19349663
                    if other == key or state == 0 or (other ^ mixed) % 77 == key % 77
                    {
                        place = at + 1
                        break
                    }
                }

                Shader.buffer!{u32}(0, 2, push.target)[key] = place
            }
        """)
    Swag.require(report.count(.LoopMerge) == 1 and report.count(.AtomicIAdd) == 1)
}

// What gives the same result at each turn leaves a short loop, but not a long one, where it would hold a register for the time
// of many operations. What gives the address of a load leaves both.
#test
{
    const Start =
        """
            #[Swag.Shader.Compute]
            func follow(push: Push)
            {
                let source = Shader.buffer!{f32}(0, 2, push.source)
                let id     = Shader.globalInvocationId()
                let width  = cast(f32, id.x) + push.scale
                var sum    = id.y
                var total  = 0.0
                var i      = 0_u32
                for
                {
                    total += source[(id.z ^ id.x) & 15]
                    total += Swag.sqrt(width) * cast(f32, sum & 7)
        """
    const Turn = "\nsum = (sum ^ (sum >> 3)) * #wrap 73856093 + #wrap i\n"
    const End  =
        """
                    i += 1
                    if i >= push.count
                    {
                        break
                    }
                }

                Shader.buffer!{f32}(0, 2, push.target)[id.x] = total
            }
        """
    for turns in [1_u32, 200]
    {
        var text = String.from(Start)
        for _ in turns
        {
            text += Turn
        }

        text += End
        let report = shaders(text.toString())
        let loop   = report.placesOf(.LoopMerge)
        let roots  = report.placesOf(.ExtInst)     // The root comes before the other ones.
        let xors   = report.placesOf(.BitwiseXor)
        Swag.require(loop.count == 1)
        Swag.require((roots[0] < loop[0]) == (turns == 1))
        Swag.require(xors[0] < loop[0])
    }
}

// A helper that splats a dynamic scalar used to store its input in one slot
// and read four undefined lanes from another. Each construct must instead
// reference the very same value four times, for integers and floats alike.
#test
{
    let report = shaders("""
            alias U32x4 = #simd [4] u32
            func spread(value: u32)->U32x4 => Swag.vecSplat(value)
            #[Swag.Shader.Compute]
            func packed(push: Push)
            {
                let i = Shader.globalInvocationId().x
                Shader.buffer!{U32x4}(0, 2, push.target)[i] = spread(push.count) ^ Swag.vecSplat(4_u32)
                Shader.buffer!{F32x4}(0, 2, push.target)[i + 1] = Swag.vecSplat(push.scale)
            }
        """)
    Swag.require(report.count(.Store) == 2 and report.count(.CompositeConstruct) == 2)
    let words = report.shaders[0].words.toSlice()
    var at    = 5_u64
    while at < words.count
    {
        let size = words[at] >> 16
        if words[at] & 0xFFFF == cast(u32, SpvOp.CompositeConstruct)
        {
            Swag.require(size == 7)
            for lane in 1_u64 until 4
            {
                Swag.require(words[at + 3 + lane] == words[at + 3])
            }
        }

        at += size
    }
}
