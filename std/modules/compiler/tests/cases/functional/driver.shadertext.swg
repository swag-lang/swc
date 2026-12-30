#global private

using Core

private const Common = """
    struct Push { count, target: u32 }
    enum Pass { Lit, Shadow }
    func write(push: Push, value: u32) { Swag.Shader.buffer!{u32}(0, 2, push.target)[Swag.Shader.globalInvocationId().x] = value }
"""

private const Trace = """
    #[Swag.Shader.Compute(8)]
    func trace!{Key: u64, Kind: Pass}(push: Push)
    {
        const Factor = cast(u32, Key >> 40)
        if Key & 1 != 0 { write(push, 3) }
        else { write(push, Kind == .Shadow ? 5_u32 : Factor * push.count) }
    }

    #[Swag.Shader.Compute]
    func fill(push: Push) { write(push, 7) }

    #[Swag.Shader.Compute]
    func climbAll(push: Push) { write(push, climb(push.count)) }

    func climb(depth: u32)->u32 => depth == 0 ? 1_u32 : climb(depth - 1) * depth + climb(depth / 2)
"""

// A program compiles the shaders of a text for the arguments that it has, on several threads at once.
#test
{
    var text: Driver.ShaderText
    text.load([{"common.swg", Common}, {"trace.swg", Trace}])
    var kept: Array!{SpirvShader}
    kept.resize(12)
    Driver.forEachIndex(kept.count, 4, func|ref text, ref kept|(i: u64)
    {
        let key: [1] u64 = [((i + 1) << 40) | (i & 1)]
        kept[i] = i % 3 == 0 ? text.compile("fill") : text.compile("trace", [key[0], i % 3 - 1])
    })

    for ref shader, i in kept
    {
        Swag.require(shader.failure.isEmpty() and shader.words[0] == 0x0723_0203 and shader.constantSize == 8, shader.failure.toString())
        Swag.require(Utf8.startsWith(cast([..] const u8, shader.name.toString()), i % 3 == 0 ? "fill" : "trace!{"))
    }

    Swag.require(text.compile("fill", entryPoint: "main").name == "main")

    // What a branch does not need for some arguments is not in the module.
    Swag.require(kept[1].words.count < kept[4].words.count)
}

// What is wrong comes back as text, with its place.
#test
{
    var text: Driver.ShaderText
    text.load([{"common.swg", Common}, {"trace.swg", Trace}])
    Swag.require(text.compile("nothing").failure == "no function 'nothing' has a shader stage attribute\n")
    let climbs = text.compile("climbAll").failure
    Swag.require(Utf8.startsWith(cast([..] const u8, climbs.toString()), "trace.swg:13:") and Utf8.contains(climbs, "a shader cannot have "), climbs.toString())
    let counts = text.compile("trace", [1]).failure
    Swag.require(counts == "trace.swg:2:10: a shader cannot have another number of generic arguments than its parameters\n", counts.toString())

    text.load([{"a.swg", "#[Swag.Shader.Compute]\nfunc f() { let x: u32 = \"no\" }\n"}])
    let types = text.compile("f").failure
    Swag.require(Utf8.startsWith(cast([..] const u8, types.toString()), "a.swg:2:"), types.toString())

    text.load([{"a.swg", "func f( {\n"}])
    let syntax = text.compile("f").failure
    Swag.require(Utf8.startsWith(cast([..] const u8, syntax.toString()), "a.swg:1:"), syntax.toString())
}

// Shaders that need every part of the compiler: constants that run code, sources left out, choices, vectors and mistakes.
private const Many = """
    alias F32x3 = #simd [3] f32
    alias F32x4 = #simd [4] f32
    struct Light { place, color: F32x4 }

    func tableOf(scale: u32)->[64] u32
    {
        var result: #returntype
        for i in 64_u32 { result[i] = i * i * scale % 251 }
        return result
    }

    const Table = #run tableOf(7)
    groupshared var g_Sums: [32] u32

    #[Swag.Shader.Compute(32)]
    func light!{Count: u32, IsSoft: bool}(push: Push)
    {
        let index = Swag.Shader.globalInvocationId().x
        let list  = Swag.Shader.readBuffer!{Light}(0, 2, push.target + 1)
        var sum: F32x3
        for i in Count
        {
            let light = list[index + i]
            let size  = Swag.vecLength(light.place.xyz)
            if IsSoft and size < 0.1 { continue }
            sum += light.color.xyz * (1 / (size * size + 1)) * cast(f32, Table[(index + i) & 63])
        }

        g_Sums[Swag.Shader.localInvocationIndex()] = cast(u32, sum.x + sum.y)
        Swag.Shader.workgroupBarrier()
        write(push, g_Sums[0] + cast(u32, sum.z))
    }

    #[Swag.Shader.Compute]
    func wrongType(push: Push) { let value: u32 = "text"
        write(push, value) }
"""

private const Skipped = "#global if #os == Swag.TargetOs.Windows and #os == Swag.TargetOs.Linux\nfunc write(push: Push, value: u32) {}\n"

private func compileMany(text: *const Driver.ShaderText, index: u64, workers: u32)->SpirvShader
{
    switch index % 6
    {
    case 0:  return text.compile("fill", workers: workers)
    case 1:  return text.compile("climbAll", workers: workers)
    case 2:  return text.compile("wrongType", workers: workers)
    case 3:  return text.compile("trace", [index << 40, index & 1], workers)
    default: return text.compile("light", [index % 9 + 1, index & 1], workers)
    }
}

private func requireSame(made, expected: *const SpirvShader)
{
    Swag.require(made.failure == expected.failure.toString() and made.name == expected.name.toString(), made.failure.toString())
    Swag.require(made.words.count == expected.words.count)
    for word, i in made.words
    {
        Swag.require(word == expected.words[i])
    }
}

// A shader is the same, word for word, whatever other threads compile: from the same text, from another one, or with the
// same mistakes.
#test
{
    const Kinds   = 36_u64
    const Threads = 8_u32
    const Rounds  = 10_u64
    var pieces: [4] Driver.ShaderPiece = [{"common.swg", Common}, {"trace.swg", Trace}, {"many.swg", Many}, {"skipped.swg", Skipped}]
    var alone:  Driver.ShaderText
    alone.load(pieces)
    var expected: Array!{SpirvShader}
    for i in Kinds
    {
        expected.add(compileMany(ref alone, i, 1))
        let isWrong = i % 6 == 1 or i % 6 == 2
        Swag.require(expected.back().failure.isEmpty() != isWrong, expected.back().failure.toString())
    }

    var shared: Driver.ShaderText
    shared.load(pieces)
    Driver.forEachIndex(Kinds * Rounds, Threads, func|ref shared, ref expected, ref pieces|(i: u64)
    {
        let index = i % Kinds
        if i % 5 == 0
        {
            var own: Driver.ShaderText
            own.load(pieces)
            requireSame(compileMany(ref own, index, 1), ref expected[index])
        }
        else
        {
            requireSame(compileMany(ref shared, index, i % 7 == 0 ? 3_u32 : 1), ref expected[index])
        }
    })
}

// What a shader computes when it is compiled gives what a processor computes, with vectors of any size. Only what the
// shader itself runs must be vectors of a device.
private const Constants = """
    alias F32x2 = #simd [2] f32
    alias F32x3 = #simd [3] f32
    alias F32x4 = #simd [4] f32
    alias U32x4 = #simd [4] u32
    alias U8x16 = #simd [16] u8
    func maths(a: f32)->f32
    {
        var v: F32x4 = [a, 2, 3, 4]
        for _ in 3 { v = v * 0.5 + 1 }
        return v.x + Swag.vecDot(v, v.wzyx) + Swag.sin(a) + Swag.max(a, v.y) + Swag.pow(a, 2.5) + Swag.atan2(a, 2)
    }
    func lanes(a: f32)->f32
    {
        var v: F32x3 = [a, a * 2, a * 3]
        let n = Swag.vecNormalized(v)
        let c = Swag.vecCross(v, [1, 0, 2])
        v.y = 7
        v = v.yxz
        let m = v > c
        let s = Swag.vecSelect(m, v, c)
        let w: F32x4 = [s.xy, n.xz]
        return Swag.vecLength(w) + (Swag.vecAny(m) ? 100.0 : 0) + (Swag.vecAll(m) ? 1000.0 : 0) + cast(f32, Swag.vecMask(m)) + Swag.vecReduceMax(w)
    }
    func ints(a: u32)->u32
    {
        var v: U32x4 = [a, a * 3, 9, 200]
        v = (v << 3) ^ (v >> 1)
        v = Swag.max(v, [70, 70, 70, 70])
        let f = cast(F32x4, v)
        return Swag.vecReduceXor(v) + Swag.min(a, 3) + cast(u32, f.w) + Swag.rol(a, 3)
    }
    func bytes(text: string)->u32
    {
        var v: U8x16
        for i in 16 { v[i] = text[i] }
        return Swag.vecMask(v == Swag.vecSplat(cast(u8, 'a')))
    }

    const Packed = #run Swag.Shader.packHalf2x16([1.5, -2]) == 0xC000_3E00 and Swag.Shader.packUnorm4x8([0, 1, 0.5, 2]) == 0xFF80_FF00

    #[Swag.Shader.Compute]
    func constants(push: Push)
    {
        #assert(#run maths(1.5) == 25.552923)
        #assert(#run lanes(1.5) == 119.208626)
        #assert(#run ints(5) == 3232)
        #assert(#run bytes("abcaefghijklmnopq") == 9)
        #assert(Packed)
        write(push, #run ints(5))
    }

    #[Swag.Shader.Compute]
    func runsBytes(push: Push) { write(push, bytes("abcaefghijklmnopq")) }
"""

#test
{
    let pieces: [2] Driver.ShaderPiece = [{"common.swg", Common}, {"constants.swg", Constants}]
    var text:   Driver.ShaderText
    text.load(pieces)
    let made = text.compile("constants")
    Swag.require(made.failure.isEmpty(), made.failure.toString())
    Swag.require(Utf8.contains(text.compile("runsBytes").failure, "'#simd [16] u8' in a shader"))
}

private const Divisions = """
    struct Push { value: #simd [4] f32, target: u32 }
    #[Swag.Shader.Compute]
    func free(push: Push) { Swag.Shader.buffer!{#simd [4] f32}(0, 2, push.target)[0] = push.value / 63 + 5 / (push.value.x * 7) + push.value.y / 3 }

    #[Swag.Shader.Compute, Swag.StrictFloat]
    func strict(push: Push) { Swag.Shader.buffer!{#simd [4] f32}(0, 2, push.target)[0] = push.value / 63 + 5 / (push.value.x * 7) + push.value.y / 3 }
"""

// Returns how many instructions of a module have the operation `opcode`.
private func countOf(shader: SpirvShader, opcode: u32)->u32
{
    const HeaderSize = 5_u64
    var result: u32
    var at = HeaderSize
    while at < shader.words.count
    {
        result += shader.words[at] & 0xFFFF == opcode ? 1 : 0
        at     += shader.words[at] >> 16
    }

    return result
}

// A device multiplies instead of dividing by a constant, unless the shader asks for the rounding of each operation.
#test
{
    const FDiv = 136_u32
    var text: Driver.ShaderText
    text.load([{"divisions.swg", Divisions}])
    let free   = text.compile("free")
    let strict = text.compile("strict")
    Swag.require(free.failure.isEmpty() and strict.failure.isEmpty(), free.failure.toString())
    Swag.require(countOf(free, FDiv) == 1)
    Swag.require(countOf(strict, FDiv) == 3)
}

private const Variants = """
    struct Push { value: #simd [4] f32, target: u32 }
    struct Traits { bits: u32 }
    impl Traits { mtd const has(bit: u32)->bool => .bits & bit != 0 }

    #[Swag.Shader.Compute]
    func variant!{Bits: u32}(push: Push)
    {
        let traits = Traits{Bits}
        var result = push.value
        if traits.has(1) { result *= 3 }
        if traits.has(2) { result += push.value.y }
        Swag.Shader.buffer!{#simd [4] f32}(0, 2, push.target)[0] = result
    }
"""

// A variant holds nothing of what its key leaves out.
#test
{
    const Branch = 250_u32
    const FMul   = 133_u32
    const FAdd   = 129_u32
    var text: Driver.ShaderText
    text.load([{"variants.swg", Variants}])
    for key in 1_u64 to 2
    {
        let made = text.compile("variant", [key])
        Swag.require(made.failure.isEmpty(), made.failure.toString())
        Swag.require(countOf(made, Branch) == 0)
        Swag.require(countOf(made, FMul) == (key == 1 ? 1 : 0))
        Swag.require(countOf(made, FAdd) == (key == 2 ? 1 : 0))
    }
}

// The words of the reference shaders for each version of the code of shaders, the last one at the end.
//
// A change that fails this test gives other words to the shaders of the programs, whose caches would keep the old ones.
// Raise `Driver.ShaderVersion`, then add the entry that the message gives.
private const Versions: [2] ShaderWords = [{2, 14432053884712658998}, {3, 10255665617343890928}]

private struct ShaderWords
{
    version: u32
    hash:    u64     // Of the words of the shaders
}

// Stages of Prism, in texts that are kept as they were: they do not follow its sources, so that only the compiler changes
// their words. Their arguments choose variants that use every feature between them.
#test
{
    struct Stage
    {
        name:      string
        arguments: [2] u64
    }

    const Shadow: [..] const u8 = #include("../../fixtures/shaders/traceshadow.txt")
    const Opaque: [..] const u8 = #include("../../fixtures/shaders/shadeopaque.txt")
    const Stages: [8] Stage     = [
        {"traceShadow", [5, 0]},
        {"traceShadow", [4, 0]},
        {"shadeOpaque", [427884548, 1089]},
        {"shadeOpaque", [17592186044416, 2129]},
        {"shadeOpaque", [577023736616583168, 65]},
        {"shadeOpaque", [578167248036823055, 1345]},
        {"shadeBlended", [8598323200, 7234]},
        {"captureSurface", [1153484463150202880, 7368]}]

    var texts: [2] Driver.ShaderText
    for bytes, i in [Shadow, Opaque]
    {
        var source = String.from(cast(string, bytes))
        source.replace("\r\n", "\n")
        var pieces: Array!{Driver.ShaderPiece}
        for part in Tokenize.split(source, "//@file ") where part.count != 0
        {
            let lineEnd = Utf8.indexOf(part, "\n")
            pieces.add({part[until lineEnd], part[lineEnd + 1 until part.count]})
        }

        texts[i].load(pieces.toSlice())
    }

    var hashes: [Stages.count] u64
    Driver.forEachIndex(Stages.count, 4, func|ref texts, ref hashes|(i: u64)
    {
        let stage  = Stages[i]
        let shader = i < 2 ? texts[0].compile(stage.name, stage.arguments[until 1]) : texts[1].compile(stage.name, stage.arguments)
        Swag.require(shader.failure.isEmpty(), shader.failure.toString())
        hashes[i] = Hash.xxHash64(Slice.asBytes(shader.words.toSlice()))
    })

    let hash = Hash.xxHash64(Slice.asBytes!{u64}(hashes))
    let last = Versions[Versions.count - 1]
    Swag.require(
        last.version == Driver.ShaderVersion and last.hash == hash,
        Format.toString("the words of the shaders are not those of the version %: raise 'ShaderVersion' of 'driver/shadertext.swg', and add '{%, %}' to 'Versions'", last.version, last.version + 1, hash))
}

// A program that compiles shaders holds the runtime packed, and opens the same files.
#test
{
    let plain  = Semantic.plainRuntime()
    let packed = Semantic.packedRuntime()
    Swag.require(packed.count == plain.count)
    for i in plain.count
    {
        Swag.require(packed[i].count != 0 and packed[i] == plain[i])
    }
}

// A shader that needs the runtime is refused in the same words as any other one.
#test
{
    var text: Driver.ShaderText
    text.load([{"a.swg", """
#[Swag.Shader.Compute]
func f() { Swag.getContext().flags = .Zero }
"""}])
    let failure = text.compile("f").failure
    Swag.require(Utf8.startsWith(cast([..] const u8, failure.toString()), "a.swg:"), failure.toString())
}
